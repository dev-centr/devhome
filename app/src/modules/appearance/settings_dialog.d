module modules.appearance.settings_dialog;

import dui;
import ui.kit;
import ui.context;
import ui.modal;
import modules.appearance.font_install;
import modules.appearance.fonts;
import modules.appearance.settings;
import std.process : Pid, wait;

private immutable string[] fontFaces = [
    CODE_FONT_CASCADIA_MONO, CODE_FONT_JETBRAINS_MONO, CODE_FONT_FIRA_CODE, CODE_FONT_IOSEVKA, CODE_FONT_MONASPACE,
];
private immutable string[] fontLabels = [
    "Cascadia Mono (recommended default)", "JetBrains Mono", "Fira Code", "Iosevka", "GitHub Monaspace (Neon)",
];
private immutable string[] shellItems = ["auto", "nushell", "powershell", "cmd", "bash", "zsh", "fish", "sh"];

/// Appearance preferences: code / terminal monospace font, env-refresh, shell, file-manager menu.
private final class AppearanceModal : Modal
{
    string dataRoot;
    void delegate(AppearanceSettings) onSave;
    AppearanceSettings current;
    State!size_t fontIndex;
    State!size_t shellIndex;
    State!bool shellOpen;
    bool ligatures;
    bool autoRun;
    State!string preview;
    // Slow probes (subprocesses) run in the background.
    bool installedChecked;
    bool[string] faceInstalled;
    string installHint = "Checking scriptbook…";
    bool scriptbook;
    string explorerStatus = "Status: checking…";
    bool installing;

    this(string dataRoot, void delegate(AppearanceSettings) onSave)
    {
        super("Appearance");
        this.dataRoot = dataRoot;
        this.onSave = onSave;
        current = loadAppearanceSettings(dataRoot);
        auto face = normalizeCodeFontFace(current.codeFontFace);
        size_t fi;
        foreach (i, f; fontFaces)
            if (f == face)
                fi = i;
        fontIndex = fi;
        auto shellPref = normalizeTerminalShell(current.terminalShell);
        size_t si;
        foreach (i, s; shellItems)
            if (s == shellPref)
                si = i;
        shellIndex = si;
        ligatures = current.codeFontLigatures;
        autoRun = current.envRefreshAutoRun;
        preview = defaultFontPreviewText();
        probe();
    }

    string face()
    {
        return fontFaces[fontIndex.value < fontFaces.length ? fontIndex.value : 0];
    }

    void probe()
    {
        bool[string] inst;
        bool sb;
        string hint, status;
        const f = face();
        const root = dataRoot;
        runAsync("appearance-probe", () {
            foreach (x; fontFaces)
                inst[x] = isCodeFontInstalled(x);
            sb = scriptbookOnPath();
            hint = fontInstallAvailabilityHint(f, root);
            import modules.shell_integration.explorer_menu : explorerMenuStatusText;

            status = explorerMenuStatusText();
        }, (string err) {
            faceInstalled = inst;
            installedChecked = true;
            scriptbook = sb;
            installHint = hint;
            explorerStatus = status;
        });
    }

    override Widget[] actions() @trusted
    {
        return [PrimaryBtn("Save", () @trusted { save(); })];
    }

    override Widget build() @trusted
    {
        const f = face();
        Widget[] k = [
            Muted("Code and terminal font. Cascadia Mono is the default (no ligatures — better for tables and grids). Fira Code and Monaspace are ligature-capable cuts."),
            Label("Monospace font", LabelStyle.headline),
            RadioGroup(cast(const(char)[][]) fontLabels, fontIndex),
        ];
        if (!installedChecked)
            k ~= Muted("Checking installed fonts…");
        else if (faceInstalled.get(f, false))
            k ~= Alert(f ~ " is installed", "Terminal blocks and code previews use it when the renderer supports font faces.", AlertVariant.success);
        else
            k ~= Alert(f ~ " is not installed", "Use Install or run the Scriptbook playbook.", AlertVariant.warning);
        k ~= Label("Preview", LabelStyle.headline);
        k ~= MultiField(&preview, 140);
        k ~= Toggle("Show ligature demo line in preview", ligatures, (bool on) @trusted { ligatures = on; uiRebuild(); });
        if (ligatures)
        {
            k ~= CodeBlock(FONT_PREVIEW_LIGATURES);
            k ~= Muted("The DevCentr Home renderer does not enable OpenType ligatures — characters render separately. Terminal and editor ligatures follow OS/editor settings.");
        }
        k ~= Row(Btn(installing ? "Installing…" : "Install selected font", () @trusted { installFont(); },
            ButtonVariant.secondary, installing || !scriptbook || installHint.length > 0));
        if (installHint.length)
            k ~= Muted(installHint);
        k ~= Separator();
        k ~= Label("Repository terminal", LabelStyle.headline);
        k ~= Muted("Shell preference (auto prefers Nushell when nu is on PATH).");
        k ~= ComboBox(cast(const(char)[][]) shellItems, shellIndex, shellOpen, "Shell");
        k ~= Toggle("Env refresh: inject and run (skip Enter)", autoRun, (bool on) @trusted { autoRun = on; uiRebuild(); });
        k ~= Muted("When unchecked, Refresh fills the command preview so you can learn the shell-specific recipe. Prefer FreeCLI env-refresh when installed.");
        k ~= Separator();
        k ~= Label("File manager menu", LabelStyle.headline);
        k ~= Muted("DevCentr Home on folders: New File…, New Project…, New Installer…, New Installer CI pipeline…, Install in-place PATH, Open. Win11 prefers the modern menu; classic or Linux adapters when needed.");
        k ~= Label(explorerStatus, LabelStyle.tertiary);
        k ~= Actions(Act("Install file-manager menu", () @trusted { explorerAction(true); }),
            Act("Remove", () @trusted { explorerAction(false); }));
        k ~= Row(PrimaryBtn("Save", () @trusted { save(); }), Btn("Cancel", () @trusted { closeModal(this); }));
        return LongCol(k, 10);
    }

    private void explorerAction(bool install)
    {
        import modules.shell_integration.explorer_menu : installExplorerMenu, uninstallExplorerMenu;

        string msg;
        explorerStatus = install ? "Installing…" : "Removing…";
        runAsync("explorer-menu", () { msg = install ? installExplorerMenu() : uninstallExplorerMenu(); }, (string err) {
            uiMessage("File-manager integration", err.length ? err : msg);
            probe();
        });
    }

    private void installFont()
    {
        auto result = launchFontInstall(face(), dataRoot);
        uiMessage(result.ok ? "Font install" : "Install unavailable", result.message);
        if (result.ok && result.pid !is Pid.init)
        {
            installing = true;
            auto pid = result.pid;
            runAsync("font-install-wait", () { wait(pid); }, (string err) {
                installing = false;
                refreshCodeFontCache();
                probe();
            });
        }
        else
            probe();
    }

    private void save()
    {
        AppearanceSettings s = loadAppearanceSettings(dataRoot);
        s.codeFontFace = face();
        s.codeFontLigatures = ligatures;
        s.envRefreshAutoRun = autoRun;
        s.terminalShell = shellIndex.value < shellItems.length ? shellItems[shellIndex.value] : "auto";
        saveAppearanceSettings(dataRoot, s);
        closeModal(this);
        if (onSave !is null)
            onSave(s);
    }
}

/// Appearance preferences: code / terminal monospace font and env-refresh behavior.
void showAppearanceSettingsDialog(string dataRoot, void delegate(AppearanceSettings s) onSave = null)
{
    pushModal(new AppearanceModal(dataRoot, onSave));
}
