module modules.repo_tools.repo_terminal_widget;

import dui;
import ui.kit;
import ui.context;
import modules.appearance.settings : AppearanceSettings, appearanceDataRoot, loadAppearanceSettings,
    saveAppearanceSettings;
import modules.infra.logging : logInfo, logError;
import modules.repo_tools.env_refresh;
import modules.repo_tools.registry;
import std.conv : to;
import std.datetime : Clock;
import std.process : pipeProcess, Redirect, Config, wait, spawnProcess;
import std.string : strip;
import core.sync.mutex : Mutex;
import core.thread : Thread;
import vt.color : Color, ColorKind;
import vt.emulator : Emulator;

version (Windows)
{
    import core.sys.windows.windows;
    import pty : ConPty, PtyOpenOptions, PtySize;
    import pty.windows_conpty : HPCON, PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE;

    private alias LPPROC_THREAD_ATTRIBUTE_LIST = void*;
    private enum DWORD EXTENDED_STARTUPINFO_PRESENT = 0x00080000;

    private struct STARTUPINFOEXW
    {
        STARTUPINFOW StartupInfo;
        LPPROC_THREAD_ATTRIBUTE_LIST lpAttributeList;
    }

    private extern (Windows) nothrow @nogc
    {
        BOOL InitializeProcThreadAttributeList(LPPROC_THREAD_ATTRIBUTE_LIST lpAttributeList,
            DWORD dwAttributeCount, DWORD dwFlags, PSIZE_T lpSize);
        BOOL UpdateProcThreadAttribute(LPPROC_THREAD_ATTRIBUTE_LIST lpAttributeList,
            DWORD dwFlags, DWORD_PTR Attribute, PVOID lpValue, SIZE_T cbSize,
            PVOID lpPreviousValue, PSIZE_T lpReturnSize);
        VOID DeleteProcThreadAttributeList(LPPROC_THREAD_ATTRIBUTE_LIST lpAttributeList);
    }
}

private class TerminalCommandState
{
    private Mutex _mutex;
    private string _output;
    private bool _completed;
    private int _exitCode = int.min;
    private size_t _version;

    this()
    {
        _mutex = new Mutex();
    }

    void appendLine(string line)
    {
        synchronized (_mutex)
        {
            _output ~= line ~ "\n";
            _version++;
        }
    }

    void markComplete(int exitCode)
    {
        synchronized (_mutex)
        {
            _completed = true;
            _exitCode = exitCode;
            _version++;
        }
    }

    void snapshot(out string output, out bool completed, out int exitCode, out size_t changeVersion)
    {
        synchronized (_mutex)
        {
            output = _output.dup;
            completed = _completed;
            exitCode = _exitCode;
            changeVersion = _version;
        }
    }
}

private final class CommandEntry
{
    TerminalCommandState state;
    string command;
    string output;
    size_t lastVersion;
    bool completed;
    int exitCode = int.min;
}

/// Integrated repo terminal: command blocks with captured output, env-drift light,
/// env refresh helper, and an external terminal launcher.
final class RepoTerminalWidget
{
    private string repoRoot;
    private RepoToolsRegistry repoTools;
    private CommandEntry[] entries;
    private State!string input;
    private string status;
    private EnvRefreshPlan plan;
    private bool planReady;
    private bool hostAvailable;
    private bool envDrift;
    private string baseline;
    private bool fingerprintBusy;
    private int ticks;
    private bool autoRun;
    private bool virtualMode;
    private Mutex vtMutex;
    private Emulator vtEmu;
    private size_t vtVersion;
    private size_t vtRenderedVersion;
    private bool vtRunning;
    private string vtStatus;
    private State!string vtInput;
    version (Windows)
    {
        private ConPty vtPty;
        private HANDLE vtProcHandle = null;
    }

    this(string repoRoot, RepoToolsRegistry repoTools)
    {
        this.repoRoot = repoRoot;
        this.repoTools = repoTools;
        vtMutex = new Mutex();
        vtEmu = new Emulator(96, 24, 500);
        autoRun = uiSettings().envRefreshAutoRun;
        registerSelf();
        refreshPlan();
        checkEnvDrift();
    }

    private AppearanceSettings uiSettings()
    {
        return loadAppearanceSettings(appearanceDataRoot());
    }

    private void registerSelf()
    {
        ToolInstance inst;
        inst.id = "integrated-terminal-" ~ repoRoot;
        inst.repoRoot = repoRoot;
        inst.kind = ToolKind.builtinModule;
        inst.label = "Integrated Terminal";
        inst.icon = "terminal";
        inst.pid = 0;
        inst.executable = "";
        inst.startedAt = Clock.currTime;
        inst.lastSeenAliveAt = Clock.currTime;
        repoTools.registerOrUpdateInstance(inst);
    }

    /// Resolve the env-refresh plan (probes PATH) in the background.
    private void refreshPlan()
    {
        const pref = uiSettings().terminalShell;
        EnvRefreshPlan p;
        bool host;
        runAsync("env-refresh-plan", () {
            p = planEnvRefresh(pref);
            host = shellHostOnPath();
        }, (string err) {
            plan = p;
            hostAvailable = host;
            planReady = true;
        });
    }

    private void checkEnvDrift()
    {
        if (fingerprintBusy)
            return;
        fingerprintBusy = true;
        string fp;
        runAsync("env-fingerprint", () { fp = osEnvFingerprint(); }, (string err) {
            fingerprintBusy = false;
            if (err.length)
                return;
            if (baseline.length == 0)
            {
                baseline = fp;
                return;
            }
            const drifted = fp != baseline;
            if (drifted != envDrift)
            {
                envDrift = drifted;
                if (drifted)
                    refreshPlan();
            }
        });
    }

    /// Called by the host every ~500 ms. Returns true when the UI should rebuild.
    bool tick()
    {
        ticks++;
        if (ticks % 6 == 0) // ~3 s, like the old timer
            checkEnvDrift();
        bool changed;
        foreach (e; entries)
        {
            string output;
            bool completed;
            int exitCode;
            size_t v;
            e.state.snapshot(output, completed, exitCode, v);
            if (v != e.lastVersion)
            {
                e.lastVersion = v;
                e.output = output;
                e.completed = completed;
                e.exitCode = exitCode;
                changed = true;
            }
        }
        if (vtMutex !is null)
        {
            synchronized (vtMutex)
            {
                if (vtVersion != vtRenderedVersion)
                {
                    vtRenderedVersion = vtVersion;
                    changed = true;
                }
            }
        }
        if (changed)
            uiRebuild();
        return changed;
    }

    private void startVirtualTerminal() @trusted
    {
        version (Windows)
        {
            if (vtRunning)
                return;
            try
            {
                import std.utf : toUTF16z;

                const shell = resolveTerminalShell(uiSettings().terminalShell);
                string cmdLine = "cmd.exe";
                if (shell == TerminalShell.plush && commandOnPath("plush"))
                    cmdLine = "plush.exe";
                else if (shell == TerminalShell.nushell && commandOnPath("nu"))
                    cmdLine = "nu.exe";
                else if (shell == TerminalShell.powershell)
                    cmdLine = commandOnPath("pwsh") ? "pwsh.exe -NoLogo" : "powershell.exe -NoLogo";

                PtyOpenOptions opts;
                opts.size = PtySize(96, 24);
                vtPty = ConPty.open(opts);

                SIZE_T attrSize = 0;
                InitializeProcThreadAttributeList(null, 1, 0, &attrSize);
                auto attrBuf = new ubyte[](attrSize);
                auto attrList = cast(LPPROC_THREAD_ATTRIBUTE_LIST) attrBuf.ptr;
                if (!InitializeProcThreadAttributeList(attrList, 1, 0, &attrSize))
                {
                    vtPty.close();
                    vtPty = null;
                    vtStatus = "Failed to initialize ConPTY attributes.";
                    return;
                }
                scope (exit)
                    DeleteProcThreadAttributeList(attrList);

                if (!UpdateProcThreadAttribute(
                        attrList,
                        0,
                        PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE,
                        vtPty.attributePseudoConsole(),
                        HPCON.sizeof,
                        null,
                        null))
                {
                    vtPty.close();
                    vtPty = null;
                    vtStatus = "Failed to attach ConPTY to child process.";
                    return;
                }

                STARTUPINFOEXW si;
                si.StartupInfo.cb = STARTUPINFOEXW.sizeof;
                si.lpAttributeList = attrList;
                PROCESS_INFORMATION pi;
                wchar[] cmdBuf;
                foreach (wchar ch; toUTF16z(cmdLine)[0 .. cmdLine.length + 1])
                    cmdBuf ~= ch;
                const cwdPtr = repoRoot.length ? toUTF16z(repoRoot) : null;

                if (!CreateProcessW(
                        null,
                        cmdBuf.ptr,
                        null,
                        null,
                        FALSE,
                        EXTENDED_STARTUPINFO_PRESENT,
                        null,
                        cwdPtr,
                        &si.StartupInfo,
                        &pi))
                {
                    vtPty.close();
                    vtPty = null;
                    vtStatus = "Failed to start shell: " ~ cmdLine;
                    return;
                }
                CloseHandle(pi.hThread);
                vtProcHandle = pi.hProcess;
                vtRunning = true;
                vtStatus = "Running " ~ cmdLine ~ " in " ~ repoRoot;

                auto hRead = vtPty.outputReadHandle();
                auto reader = new Thread(() @trusted {
                    ubyte[4096] buf;
                    DWORD got = 0;
                    while (true)
                    {
                        if (!ReadFile(hRead, buf.ptr, cast(DWORD) buf.length, &got, null) || got == 0)
                            break;
                        synchronized (vtMutex)
                        {
                            vtEmu.feed(buf[0 .. got]);
                            vtVersion++;
                        }
                    }
                    synchronized (vtMutex)
                    {
                        vtRunning = false;
                        vtStatus = "Session exited.";
                        vtVersion++;
                    }
                });
                reader.isDaemon = true;
                reader.start();
            }
            catch (Exception e)
            {
                vtStatus = "Virtual Terminal error: " ~ e.msg;
                logError(vtStatus);
            }
        }
        else
        {
            vtStatus = "Embedded ConPTY is Windows-only; use Detach to Window.";
        }
        uiRebuild();
    }

    private void stopVirtualTerminal() @trusted
    {
        version (Windows)
        {
            if (vtProcHandle !is null)
            {
                TerminateProcess(vtProcHandle, 0);
                CloseHandle(vtProcHandle);
                vtProcHandle = null;
            }
            if (vtPty !is null)
            {
                vtPty.close();
                vtPty = null;
            }
        }
        vtRunning = false;
        vtStatus = "Stopped.";
        uiRebuild();
    }

    private void sendVtLine() @trusted
    {
        const line = vtInput.value;
        vtInput = "";
        version (Windows)
        {
            if (vtPty !is null && vtRunning)
            {
                const payload = line ~ "\r\n";
                DWORD written = 0;
                WriteFile(vtPty.inputWriteHandle(), payload.ptr, cast(DWORD) payload.length, &written, null);
            }
        }
        uiRebuild();
    }

    private void onRefreshEnvClicked()
    {
        if (!planReady)
        {
            status = "Still resolving the env refresh recipe…";
            return;
        }
        input = plan.command;
        if (autoRun)
            runCurrentCommand();
        // After a refresh intent, re-baseline so the light returns to green.
        baseline = null;
        envDrift = false;
        checkEnvDrift();
    }

    private void runCurrentCommand()
    {
        string command = input.value.strip();
        if (command.length == 0)
            return;
        logInfo("Repo terminal run: " ~ command);
        auto entry = new CommandEntry();
        entry.state = new TerminalCommandState();
        entry.command = command;
        entries ~= entry;
        input = "";

        auto root = repoRoot;
        auto threadState = entry.state;
        auto shell = resolveTerminalShell(uiSettings().terminalShell);
        auto worker = new Thread({
            int exitCode = 1;
            try
            {
                auto args = shellInvokeArgs(shell, command);
                // stderr merged into stdout so a chatty stderr can never fill its pipe and block.
                auto pipes = pipeProcess(args, Redirect.stdin | Redirect.stdout | Redirect.stderrToStdout,
                    null, Config.suppressConsole, root);
                pipes.stdin.close();
                foreach (line; pipes.stdout.byLine())
                    threadState.appendLine(line.idup);
                exitCode = wait(pipes.pid);
            }
            catch (Exception e)
            {
                threadState.appendLine("Error: " ~ e.msg);
                logError("Repo terminal command failed to start: " ~ e.msg);
            }
            threadState.markComplete(exitCode);
        });
        worker.isDaemon = true;
        worker.start();
        resetScroll("terminal-blocks");
        setScrollOffset("terminal-blocks", 1e9);
    }

    private void openExternalTerminal()
    {
        auto args = externalTerminalArgs(repoRoot, uiSettings().terminalShell);
        try
        {
            spawnProcess(args, null, Config.suppressConsole | Config.detached);
            logInfo("Opened external terminal: " ~ args.to!string);
        }
        catch (Exception e)
        {
            logError("Open external terminal failed: " ~ e.msg);
            status = "Open external terminal failed: " ~ e.msg;
        }
    }

    private static string suffix(bool completed, int exitCode)
    {
        if (!completed)
            return "running";
        return exitCode == 0 ? "done" : "failed " ~ to!string(exitCode);
    }

    Widget build() @trusted
    {
        const mode = autoRun ? "inject+run" : "preview";
        Widget[] chrome = [
            Row(Badge(envDrift ? "● drift" : "● in sync", envDrift ? BadgeVariant.destructive : BadgeVariant.secondary),
                Label(envDrift ? "PATH / system env changed — refresh this session?" : "Env in sync with OS store snapshot")),
            Label(planReady ? "[" ~ plan.shellLabel ~ "] " ~ plan.command ~ "  (" ~ plan.sourceNote ~ ", " ~ mode ~ ")"
                : "Resolving env refresh recipe…", LabelStyle.caption).wrap(true),
            Row(Btn("Refresh Env", () @trusted { onRefreshEnvClicked(); }, envDrift ? ButtonVariant.accent : ButtonVariant.secondary),
                Toggle("Auto-run (no Enter)", autoRun, (bool on) @trusted {
                    autoRun = on;
                    auto s = uiSettings();
                    s.envRefreshAutoRun = on;
                    saveAppearanceSettings(appearanceDataRoot(), s);
                    uiRebuild();
                })),
        ];

        Widget[] blocks;
        foreach (i, e; entries)
        {
            const role = !e.completed ? SurfaceRole.alertInfo : e.exitCode == 0 ? SurfaceRole.muted : SurfaceRole.alertDestructive;
            blocks ~= hintSurface(VStack(
                Row(Label(e.command, LabelStyle.headline), Badge(suffix(e.completed, e.exitCode),
                    !e.completed ? BadgeVariant.accent : e.exitCode == 0 ? BadgeVariant.secondary : BadgeVariant.destructive)),
                CodeBlock(e.output.length ? e.output : (e.completed ? "(no output)" : "…"), 300))
                .spacing(6).padding(8).alignItems(AlignItems.Stretch), role, true, 6);
        }
        if (!blocks.length)
            blocks ~= Muted("Run a command in " ~ repoRoot ~ ". Output is captured here; history is kept across env refresh.");

        Widget[] index = [Label("Commands", LabelStyle.headline)];
        foreach (i, e; entries)
        {
            string label = e.command;
            if (label.length > 36)
                label = label[0 .. 33] ~ "...";
            index ~= Label(to!string(i + 1) ~ ". " ~ label, LabelStyle.caption);
        }

        auto toolbar = Row(Field(&input, "command…", () @trusted { runCurrentCommand(); }).flexGrow(1).width(0),
            PrimaryBtn("Run", () @trusted { runCurrentCommand(); }),
            Btn("Clear", () @trusted { input = ""; uiRebuild(); }, ButtonVariant.plain),
            Btn("Clear History", () @trusted { entries = null; uiRebuild(); }, ButtonVariant.plain, entries.length == 0),
            Btn("Open External Terminal", () @trusted { openExternalTerminal(); uiRebuild(); }))
            .width(Length.percent(100));

        auto blocksBox = ScrollBox("terminal-blocks", 360, LongCol(blocks, 6));
        Widget body_ = contentWidth() >= 820
            ? HStack(VStack(LongCol(index, 2)).width(200).alignItems(AlignItems.Stretch),
                VStack(blocksBox).flexGrow(1).alignItems(AlignItems.Stretch)).spacing(10).alignItems(AlignItems.Start)
                .width(Length.percent(100))
            : blocksBox;
        auto modeBar = HStack(
            StyledButton("Command Blocks", !virtualMode ? ButtonVariant.accent : ButtonVariant.bordered, () @trusted {
                virtualMode = false;
                uiRebuild();
            }),
            StyledButton("Virtual Terminal", virtualMode ? ButtonVariant.accent : ButtonVariant.bordered, () @trusted {
                virtualMode = true;
                uiRebuild();
            }),
            Spacer(),
            StyledButton("Detach to Window ↗", ButtonVariant.secondary, () @trusted {
                openExternalTerminal();
                uiRebuild();
            })
        ).spacing(8).width(Length.percent(100)).alignItems(AlignItems.Center);

        if (virtualMode)
        {
            Widget canvas = hintCustomPaint(
                Container().width(Length.percent(100)).height(360f),
                (ref DisplayList list, const ref ThemeTokens tokens, float x, float y, float bw, float bh) @trusted {
                    const ColorRgba bg = ColorRgba(0x0F, 0x14, 0x1B, 255);
                    const ColorRgba defaultFg = ColorRgba(0xE2, 0xE8, 0xF0, 255);
                    list.fillRect(x, y, bw, bh, bg);
                    enum float cellW = 7.6f;
                    enum float cellH = 15f;
                    synchronized (vtMutex)
                    {
                        if (vtEmu is null || vtEmu.screen is null)
                            return;
                        auto scr = vtEmu.screen;
                        const int maxRows = cast(int)(bh / cellH);
                        const int rowsToDraw = scr.rows < maxRows ? scr.rows : maxRows;
                        const int maxCols = cast(int)(bw / cellW);
                        const int colsToDraw = scr.cols < maxCols ? scr.cols : maxCols;
                        foreach (r; 0 .. rowsToDraw)
                        {
                            char[] rowBuf;
                            rowBuf.reserve(colsToDraw);
                            foreach (c; 0 .. colsToDraw)
                            {
                                const ch = scr.at(c, r).ch;
                                rowBuf ~= (ch >= 32 && ch < 127) ? cast(char) ch : ' ';
                            }
                            auto lineText = cast(string) rowBuf;
                            if (lineText.length)
                                list.textRun(x + 8f, y + 6f + r * cellH, 12f, false, lineText, defaultFg, "Cascadia Mono");
                        }
                        if (scr.cursorVisible && scr.cursorRow < rowsToDraw && scr.cursorCol < colsToDraw)
                        {
                            list.fillRect(x + 8f + scr.cursorCol * cellW, y + 6f + scr.cursorRow * cellH,
                                cellW, cellH - 2f, ColorRgba(0x2D, 0xD4, 0xBF, 170));
                        }
                    }
                }
            );
            auto vtToolbar = Row(
                Field(&vtInput, "Send input to shell…", () @trusted { sendVtLine(); }).flexGrow(1).width(0),
                PrimaryBtn("Send", () @trusted { sendVtLine(); }, !vtRunning),
                !vtRunning
                    ? PrimaryBtn("Start Virtual Terminal", () @trusted { startVirtualTerminal(); })
                    : Btn("Stop", () @trusted { stopVirtualTerminal(); }, ButtonVariant.bordered)
            ).width(Length.percent(100));
            return Col(
                modeBar,
                Card(canvas),
                vtToolbar,
                Label(vtStatus.length ? vtStatus : "Lazy ConPTY + VT100 session. Click Start Virtual Terminal to spawn a shell in " ~ repoRoot ~ ".", LabelStyle.caption)
            ).spacing(8);
        }

        Widget[] k = [modeBar, Card(Col(chrome).spacing(6)), body_, toolbar];
        k ~= Label("Session shell: " ~ (planReady ? plan.shellLabel : "…") ~ ". External: "
            ~ (hostAvailable ? "shell-host available" : "built-in external terminal")
            ~ (status.length ? ". " ~ status : ". History is kept across env refresh."), LabelStyle.caption);
        return Col(k).spacing(8);
    }
}
