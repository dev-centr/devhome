module modules.system_overview.windows_path_setup;

import std.algorithm : canFind;
import std.array : split;
import std.datetime.systime : Clock;
import std.file : exists, mkdirRecurse, readText, write;
import std.format : format;
import std.json : JSONType, JSONValue, parseJSON;
import std.path : buildPath, dirName;
import std.process : Config, environment, execute;
import std.string : strip;

/// Resumable machine-setup state for the Windows Explorer PATH Fix step.
enum WindowsPathSetupStepState : string
{
    healthyNotNeeded = "healthy_not_needed",
    notStarted = "not_started",
    elevationDeferred = "elevation_deferred",
    installedInactive = "installed_inactive",
    active = "active",
}

/// Breaking Windows PATH edge-case alert surfaced in DevCentr System Overview.
struct WindowsPathWarning
{
    string code;
    string severity; // "critical", "warning", "info"
    string title;
    string detail;
    string action;
}

/// Persisted + live-probed state for resumable DevCentr initial machine setup.
struct WindowsPathSetupStatus
{
    WindowsPathSetupStepState state = WindowsPathSetupStepState.healthyNotNeeded;
    string badgeLabel = "Healthy";
    size_t machineLength = 0;
    size_t userLength = 0;
    size_t combinedLength = 0;
    size_t droppedUserEntries = 0;
    bool cliInstalled = false;
    bool hookActive = false;
    bool logonTaskInstalled = false;
    string compatVerdict = "unknown";   /// "compatible", "untested_build", "incompatible", "unknown"
    string compatSummary;
    int retryCount = 0;
    string lastAttemptIso;
    string lastError;
    WindowsPathWarning[] warnings;
    // Fields added by explorer-path-fix (pathman agent/shell-path-fix, 4f4dce2).
    bool hookDllPresent = false;
    uint explorerPid = 0;
    uint firstTrayPid = 0;
    string firstTrayProcess;
    bool alternativeShellTray = false;
    AlternativeShellStatus[] shells;
}

/// One running rustyfiles / Arke process from explorer-path-fix shells --json (read-only).
struct AlternativeShellStatus
{
    string target;
    uint pid;
    bool hookLoaded;
    long pathLength = -1;
    long registryPathLength;
    bool pathMatchesRegistry;
}

/// Prefer the explorer-path-fix build that reports the new shell fields when it is present,
/// otherwise the one on PATH. Only read-only commands are run.
private string explorerPathFixForStatus()
{
    string codeRoot = environment.get("CODE_ROOT", "Z:/code");
    string newer = buildPath(codeRoot, "github.com", "dev-centr", ".worktrees", "pathman-shell-path-fix",
        "explorer-fix", "bin", "explorer-path-fix.exe");
    if (exists(newer))
        return newer;
    return "explorer-path-fix";
}

private long jsonLong(JSONValue v)
{
    if (v.type == JSONType.integer)
        return v.integer;
    return -1;
}

/// Location of DevCentr's persisted resumable machine-setup state file.
string machineSetupStateFile()
{
    version (Windows)
    {
        string base = environment.get("LOCALAPPDATA", "");
        if (base.length == 0)
            base = environment.get("USERPROFILE", ".");
        return buildPath(base, "DevCentr", "machine-setup-state.json");
    }
    else
    {
        string home = environment.get("HOME", ".");
        return buildPath(home, ".local", "state", "devcentr", "machine-setup-state.json");
    }
}

/// Persist resumable attempt/deferral state so users can resume or retry after skipping UAC.
void savePathSetupCheckpoint(WindowsPathSetupStepState state, int retryCount, string lastError = "", string statePathOverride = "")
{
    string path = statePathOverride.length > 0 ? statePathOverride : machineSetupStateFile();
    mkdirRecurse(dirName(path));

    JSONValue root = JSONValue.emptyObject;
    if (exists(path))
    {
        try
        {
            auto parsed = parseJSON(readText(path));
            if (parsed.type == JSONType.object)
                root = parsed;
        }
        catch (Exception)
        {
        }
    }

    JSONValue step = JSONValue.emptyObject;
    step["state"] = cast(string) state;
    step["retryCount"] = retryCount;
    step["lastAttemptIso"] = Clock.currTime().toISOExtString();
    step["lastError"] = lastError;
    root["windowsExplorerPathFix"] = step;

    write(path, root.toPrettyString());
}

/// Load persisted checkpoint if present.
private void loadPathSetupCheckpoint(ref WindowsPathSetupStatus st, string statePathOverride = "")
{
    string path = statePathOverride.length > 0 ? statePathOverride : machineSetupStateFile();
    if (!exists(path))
        return;
    try
    {
        auto root = parseJSON(readText(path));
        if ("windowsExplorerPathFix" !in root)
            return;
        auto step = root["windowsExplorerPathFix"];
        if ("retryCount" in step && step["retryCount"].type == JSONType.integer)
            st.retryCount = cast(int) step["retryCount"].integer;
        if ("lastAttemptIso" in step && step["lastAttemptIso"].type == JSONType.string)
            st.lastAttemptIso = step["lastAttemptIso"].str;
        if ("lastError" in step && step["lastError"].type == JSONType.string)
            st.lastError = step["lastError"].str;
        if ("state" in step && step["state"].type == JSONType.string)
        {
            if (step["state"].str == cast(string) WindowsPathSetupStepState.elevationDeferred)
                st.state = WindowsPathSetupStepState.elevationDeferred;
        }
    }
    catch (Exception)
    {
    }
}

/// Probe live Windows PATH health & `explorer-path-fix status --json` (non-blocking, zero elevation).
WindowsPathSetupStatus probeWindowsPathSetup(string statePathOverride = "")
{
    WindowsPathSetupStatus st;
    loadPathSetupCheckpoint(st, statePathOverride);

    version (Windows)
    {
        // 1. Prefer standalone `explorer-path-fix status --json` if installed on PATH
        bool parsedFromCli = false;
        try
        {
            const exe = explorerPathFixForStatus();
            auto r = execute([exe, "status", "--json"], null, Config.suppressConsole);
            if (r.status == 0 && r.output.strip.length > 0)
            {
                auto j = parseJSON(r.output);
                st.cliInstalled = true;
                st.machineLength = cast(size_t) j["machineLength"].integer;
                st.userLength = cast(size_t) j["userLength"].integer;
                st.combinedLength = cast(size_t) j["combinedRegistryLength"].integer;
                st.droppedUserEntries = cast(size_t) j["droppedUserEntries"].integer;
                st.hookActive = j["hookActive"].type == JSONType.true_;
                st.logonTaskInstalled = j["logonTaskInstalled"].type == JSONType.true_;
                if ("hookDllPresent" in j)
                    st.hookDllPresent = j["hookDllPresent"].type == JSONType.true_;
                if ("explorerPid" in j)
                    st.explorerPid = cast(uint) jsonLong(j["explorerPid"]);
                if ("firstTrayPid" in j)
                    st.firstTrayPid = cast(uint) jsonLong(j["firstTrayPid"]);
                if ("firstTrayProcess" in j && j["firstTrayProcess"].type == JSONType.string)
                    st.firstTrayProcess = j["firstTrayProcess"].str;
                if ("alternativeShellTray" in j)
                    st.alternativeShellTray = j["alternativeShellTray"].type == JSONType.true_;
                try
                {
                    auto rs = execute([exe, "shells", "--json"], null, Config.suppressConsole);
                    if (rs.status == 0 && rs.output.strip.length > 0 && rs.output.strip[0] == '{')
                    {
                        auto sj = parseJSON(rs.output);
                        if ("processes" in sj && sj["processes"].type == JSONType.array)
                            foreach (pj; sj["processes"].array)
                            {
                                AlternativeShellStatus a;
                                if ("target" in pj) a.target = pj["target"].str;
                                if ("pid" in pj) a.pid = cast(uint) jsonLong(pj["pid"]);
                                if ("hookLoaded" in pj) a.hookLoaded = pj["hookLoaded"].type == JSONType.true_;
                                if ("pathLength" in pj) a.pathLength = jsonLong(pj["pathLength"]);
                                if ("registryPathLength" in pj) a.registryPathLength = jsonLong(pj["registryPathLength"]);
                                if ("pathMatchesRegistry" in pj) a.pathMatchesRegistry = pj["pathMatchesRegistry"].type == JSONType.true_;
                                st.shells ~= a;
                            }
                    }
                }
                catch (Exception)
                {
                }
                if ("compatibility" in j && j["compatibility"].type == JSONType.object)
                {
                    auto c = j["compatibility"];
                    if ("verdict" in c && c["verdict"].type == JSONType.string)
                        st.compatVerdict = c["verdict"].str;
                    if ("summary" in c && c["summary"].type == JSONType.string)
                        st.compatSummary = c["summary"].str;
                }

                if ("warnings" in j && j["warnings"].type == JSONType.array)
                {
                    foreach (w; j["warnings"].array)
                    {
                        st.warnings ~= WindowsPathWarning(
                            w["code"].str,
                            w["severity"].str,
                            w["title"].str,
                            w["detail"].str,
                            w["action"].str
                        );
                    }
                }
                parsedFromCli = true;
            }
        }
        catch (Exception)
        {
        }

        // 2. Direct lightweight Registry fallback when standalone CLI is not installed yet
        if (!parsedFromCli)
        {
            auto reg = readWindowsRegistryPathLengths();
            st.machineLength = reg[0];
            st.userLength = reg[1];
            st.combinedLength = (reg[0] > 0 && reg[1] > 0) ? reg[0] + 1 + reg[1] : reg[0] + reg[1];
            st.droppedUserEntries = reg[2];
            st.warnings = evaluateFallbackWarnings(st.machineLength, st.userLength, st.combinedLength, st.droppedUserEntries);
        }

        // 3. Derive unified resumable setup state + status badge label
        if (st.hookActive)
        {
            st.state = WindowsPathSetupStepState.active;
            st.badgeLabel = "Protected (Explorer PATH Fix active)";
        }
        else if (st.logonTaskInstalled)
        {
            st.state = WindowsPathSetupStepState.installedInactive;
            st.badgeLabel = "Installed (Apply or Sign Out/In to Activate)";
        }
        else if (st.state == WindowsPathSetupStepState.elevationDeferred)
        {
            st.badgeLabel = format("Elevation Deferred (Retry %d) — Resume Setup", st.retryCount);
        }
        else if (st.combinedLength > 4094 || st.droppedUserEntries > 0)
        {
            st.state = WindowsPathSetupStepState.notStarted;
            st.badgeLabel = "Action Required: User PATH Truncated";
        }
        else if (st.combinedLength >= 3500)
        {
            st.state = WindowsPathSetupStepState.notStarted;
            st.badgeLabel = format("Warning: %d / 4,094 chars — Setup Recommended", st.combinedLength);
        }
        else
        {
            st.state = WindowsPathSetupStepState.healthyNotNeeded;
            st.badgeLabel = format("Healthy (%d / 4,094 chars)", st.combinedLength);
        }
    }
    else
    {
        st.state = WindowsPathSetupStepState.healthyNotNeeded;
        st.badgeLabel = "Not Applicable (Non-Windows)";
    }

    return st;
}

/// Attempt resumable setup step (installs via WinGet if missing, registers logon task, applies hook).
/// Records `elevation_deferred` cleanly if UAC or task registration fails so user can retry anytime.
WindowsPathSetupStatus runOrRetryWindowsPathSetup(bool machineElevated = false, string statePathOverride = "")
{
    auto st = probeWindowsPathSetup(statePathOverride);
    version (Windows)
    {
        int nextRetry = st.retryCount + 1;
        try
        {
            if (!st.cliInstalled)
            {
                auto wg = execute([
                    "winget", "install", "--id", "DevCentr.ExplorerPathFix",
                    "--exact", "--accept-package-agreements", "--accept-source-agreements"
                ], null, Config.suppressConsole);
                if (wg.status != 0)
                {
                    savePathSetupCheckpoint(
                        WindowsPathSetupStepState.elevationDeferred,
                        nextRetry,
                        "WinGet install deferred or unavailable: " ~ wg.output.strip(),
                        statePathOverride
                    );
                    return probeWindowsPathSetup(statePathOverride);
                }
            }

            string[] installArgs = machineElevated
                ? ["explorer-path-fix", "install", "--machine", "--apply"]
                : ["explorer-path-fix", "install", "--apply"];
            auto res = execute(installArgs, null, Config.suppressConsole);
            if (res.status != 0)
            {
                savePathSetupCheckpoint(
                    WindowsPathSetupStepState.elevationDeferred,
                    nextRetry,
                    "Registration failed or elevation declined: " ~ res.output.strip(),
                    statePathOverride
                );
            }
            else
            {
                savePathSetupCheckpoint(WindowsPathSetupStepState.active, nextRetry, "", statePathOverride);
            }
        }
        catch (Exception e)
        {
            savePathSetupCheckpoint(WindowsPathSetupStepState.elevationDeferred, nextRetry, e.msg, statePathOverride);
        }
    }
    return probeWindowsPathSetup(statePathOverride);
}

/// Pure edge-case evaluator used when `explorer-path-fix` is not yet installed.
WindowsPathWarning[] evaluateFallbackWarnings(size_t machineLen, size_t userLen, size_t combinedLen, size_t droppedUser) pure @safe
{
    WindowsPathWarning[] w;
    if (combinedLen > 30_000)
    {
        w ~= WindowsPathWarning(
            "APPROACHING_32767_WIN32_LIMIT", "critical",
            format("Combined PATH (%d chars) is near Win32's 32,767-char ceiling", combinedLen),
            "Even Explorer PATH Fix cannot exceed Win32's hard 32,767-char variable cap.",
            "Adopt FreeCLI CLI Shims (`ibex shim`) and prune stale PATH directories."
        );
    }
    if (combinedLen > 4094 || droppedUser > 0)
    {
        w ~= WindowsPathWarning(
            "OVER_4094_UNPROTECTED", "critical",
            format("Windows Explorer PATH truncation detected (%d chars; %d User entries dropped)", combinedLen, droppedUser),
            "shell32!BuildEnvironmentPath silently drops User PATH at 4,095 characters.",
            "Click 'Install / Retry Explorer PATH Fix' or run the PlayTime playbook `install-explorer-path-fix.cmk`."
        );
    }
    else if (combinedLen >= 3500)
    {
        w ~= WindowsPathWarning(
            "APPROACHING_4094", "warning",
            format("Combined PATH (%d / 4,094 chars) is approaching the Windows Explorer cliff", combinedLen),
            format("Only %d chars remain before User PATH vanishes for newly launched apps.", 4094 - combinedLen),
            "Install `DevCentr.ExplorerPathFix` proactively or migrate CLIs to `~/.local/bin` shims."
        );
    }
    if (combinedLen > 2047 || userLen > 2047)
    {
        w ~= WindowsPathWarning(
            "LEGACY_2047_UI_RISK", "info",
            "PATH exceeds legacy 2,047-char Windows UI/setx limit",
            "Avoid editing PATH with `setx` (1,024-char truncation) or System Properties.",
            "Use `pathman` or FreeCLI CLI Shims (`ibex shim`)."
        );
    }
    return w;
}

version (Windows)
{
    import std.windows.registry : Registry, Key, REGSAM;

    private size_t[3] readWindowsRegistryPathLengths()
    {
        string m = readRegPath(true);
        string u = readRegPath(false);
        string p = environment.get("PATH", "");

        bool[string] procSet;
        foreach (seg; p.split(";"))
        {
            string s = norm(seg);
            if (s.length) procSet[s] = true;
        }
        size_t dropped = 0;
        foreach (seg; u.split(";"))
        {
            string s = norm(seg);
            if (s.length && s !in procSet) dropped++;
        }
        return [m.length, u.length, dropped];
    }

    private string readRegPath(bool machine)
    {
        try
        {
            Key k = machine
                ? Registry.localMachine.getKey(`SYSTEM\CurrentControlSet\Control\Session Manager\Environment`, REGSAM.KEY_READ)
                : Registry.currentUser.getKey(`Environment`, REGSAM.KEY_READ);
            return k.getValue("Path").value_SZ();
        }
        catch (Exception)
        {
            return "";
        }
    }

    private string norm(string s) pure nothrow @safe
    {
        string t = s.strip();
        while (t.length > 0 && t[$ - 1] == '\\') t = t[0 .. $ - 1];
        char[] outBuf = new char[t.length];
        foreach (i, char c; t) outBuf[i] = (c >= 'A' && c <= 'Z') ? cast(char)(c + 32) : c;
        return outBuf.idup;
    }
}

unittest
{
    auto w = evaluateFallbackWarnings(1302, 3738, 5041, 40);
    assert(w.length == 2);
    assert(w[0].code == "OVER_4094_UNPROTECTED");
}
