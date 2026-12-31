/**
 * Separate Settings window for DevHome with:
 * - Left topic panel (7 categorized topics)
 * - Global search filter pinned in the left panel (cross-topic results + match counts)
 * - Per-subpage search filter inside every topic sub-page
 * - Standardized 3-card Updates & Diagnostics + declarative feed & probe diagnostics
 *
 * Uses a distinct Win32 window class (`DevCentrVibratoSettingsWindow`) with
 * `postQuitOnDestroy = false` so closing Settings never terminates Vibrato, and
 * isolates scroll/layout state via per-host `KitState`.
 */
module ui.settings_window;

import app_essentials : AppEssentials, UpdatesDiagnosticsSnapshot;
import configui.dui.form : buildConfigForm, ConfigFormOptions;
import configui.dui.registry : CustomWidgetRegistry;
import devcentr.ui : ThemeSelectorCard, ThemeSelectorOptions, ThemeSyncClient;
import dui;
import dui.controls.icon_picker : AppIconChoice, IconBrandPicker, IconBrandPickerOptions;
import dui.engine_defaults : defaultDuiEngineDefaultsPath;
import dui.icons_lucide;
import dui.layout.stack : SectionHeader;
import dui.render_settings : RenderingSettingsCard;
import dui.updates_diagnostics;
import dui.whats_new : toWhatsNewReleases, WhatsNewActions, WhatsNewCards;
import dui.window.detachable;
import modules.infra.changelog_data;
import modules.router.router_config;
import modules.uniconfig.launch : openUniConfigHome, openWithUniConfig;
import modules.storage.volume : formatBytes, StorageThresholds;
import uniconfig.core;
import std.algorithm : canFind, min;
import std.conv : to;
import std.format : format;
import std.string : split, strip, toLower;
import ui.context;
import ui.icons;
import ui.kit;

version (Windows)
    import ui.host.win32;

/// Topics listed in the Settings window's left navigation panel.
enum SettingsTopic : size_t
{
    workspace = 0,
    appearance = 1,
    rendering = 2,
    fonts = 3,
    terminal = 4,
    system = 5,
    updates = 6,
    whatsNew = 7,
}

enum size_t settingsTopicCount = cast(size_t) SettingsTopic.max + 1;

struct SettingsTopicMeta
{
    SettingsTopic topic;
    string label;
    string description;
    string searchPlaceholder;
}

static immutable SettingsTopicMeta[settingsTopicCount] settingsTopics = [
    SettingsTopicMeta(SettingsTopic.workspace, "Workspace",
        "Repository root directory and catalog source repositories.",
        "Find Workspace settings…"),
    SettingsTopicMeta(SettingsTopic.appearance, "Appearance",
        "Color theme, UI zoom scaling, scrollbar behavior, and layout inspector.",
        "Find Appearance settings…"),
    SettingsTopicMeta(SettingsTopic.rendering, "Rendering",
        "Font smoothing and 2D vector anti-aliasing policies with live preview.",
        "Find Rendering settings…"),
    SettingsTopicMeta(SettingsTopic.fonts, "Fonts",
        "Terminal and code monospace typeface, installation status, and Font Browser.",
        "Find Fonts settings…"),
    SettingsTopicMeta(SettingsTopic.terminal, "Terminal",
        "Preferred repository shell and environment-refresh execution behavior.",
        "Find Terminal settings…"),
    SettingsTopicMeta(SettingsTopic.system, "System Integration",
        "File manager context menu entries and per-user desktop installation.",
        "Find System Integration settings…"),
    SettingsTopicMeta(SettingsTopic.updates, "Updates & Diagnostics",
        "Application version, update feeds, probe logs, debug bundle, and log files.",
        "Find Updates & Diagnostics settings…"),
    SettingsTopicMeta(SettingsTopic.whatsNew, "What's new",
        "Recent highlights and release notes for DevHome.",
        "Find release highlights…"),
];

const(IconGlyph)* settingsTopicIcon(SettingsTopic topic) @trusted
{
    final switch (topic)
    {
    case SettingsTopic.workspace:
        return lucideFolder();
    case SettingsTopic.appearance:
        return lucidePalette();
    case SettingsTopic.rendering:
        return lucideCpu();
    case SettingsTopic.fonts:
        return lucideType();
    case SettingsTopic.terminal:
        return lucideTerminal();
    case SettingsTopic.system:
        return lucideShield();
    case SettingsTopic.updates:
        return lucideWrench();
    case SettingsTopic.whatsNew:
        return lucideSparkles();
    }
}

/// One searchable settings entry (card) inside a topic sub-page.
struct SettingsItem
{
    string id;
    SettingsTopic topic;
    string title;
    string description;
    string keywords;
    Widget delegate() @trusted build;
}

/// Metadata-only catalog entry used for search matching, counts, and unit tests.
struct SettingsEntryMeta
{
    string id;
    SettingsTopic topic;
    string title;
    string description;
    string keywords;
}

static immutable SettingsEntryMeta[] settingsCatalogMeta = [
    SettingsEntryMeta("workspace.code_root", SettingsTopic.workspace,
        "Workspace & Code Root",
        "Root directory scanned for Git repositories, org rules, and project templates.",
        "code root path folder directory git repo repos workspace scan browse"),
    SettingsEntryMeta("workspace.sources", SettingsTopic.workspace,
        "Catalog & Advisor Sources",
        "Git repository URLs for Stack Advisor and CLI equivalence rule definitions.",
        "stack advisor cli tools catalog definitions git repo url immutable source"),
    SettingsEntryMeta("workspace.storage", SettingsTopic.workspace,
        "Storage Monitoring & Thresholds",
        "Drive capacity warning limits and time + size thresholds for stale build caches and package stores.",
        "storage disk space drive full cleanup target node_modules pnpm store threshold stale age size cache warn critical"),
    SettingsEntryMeta("appearance.theme", SettingsTopic.appearance,
        "Theme & Scaling",
        "Switch System, Light, or Dark theme, adjust UI zoom, and toggle layout inspector.",
        "theme dark light system zoom scale scaling dpi inspector f12"),
    SettingsEntryMeta("appearance.scrollbars", SettingsTopic.appearance,
        "Scrollbar Interaction",
        "Choose safe-inset proximity expand scrollbars or macOS auto-hide overlay.",
        "scrollbar scroll overlay macos proximity ui sans font"),
    SettingsEntryMeta("appearance.icons", SettingsTopic.appearance,
        "App Icon",
        "Switch DevHome's live icon across the titlebar, taskbar, Alt+Tab, and Windows shortcuts without restarting.",
        "icon brand logo favicon archive history teal green indigo gable devhome vibrato live taskbar shortcut"),
    SettingsEntryMeta("settings.rendering", SettingsTopic.rendering,
        "2D & Font Rendering",
        "Configure ClearType subpixel font smoothing and linear-light vector anti-aliasing.",
        "rendering font smoothing cleartype subpixel grayscale aliased vector aa vello gpu cpu"),
    SettingsEntryMeta("appearance.fonts", SettingsTopic.fonts,
        "Code & Terminal Fonts",
        "Select primary monospace typeface, install via Scriptbook, or open Font Comparison Lab.",
        "font fonts monospace cascadia jetbrains fira iosevka monaspace ligatures scriptbook lab"),
    SettingsEntryMeta("terminal.shell", SettingsTopic.terminal,
        "Repository Terminal",
        "Choose preferred shell (auto selects Nushell) and env-refresh auto-run behavior.",
        "terminal shell nushell powershell cmd bash zsh fish env refresh autorun"),
    SettingsEntryMeta("system.file_manager", SettingsTopic.system,
        "File Manager Integration",
        "Add or remove DevHome folder context-menu entries in Explorer.",
        "explorer file manager context menu shell integration windows install remove"),
    SettingsEntryMeta("system.install", SettingsTopic.system,
        "Desktop Installation",
        "Install DevHome for the current user under %LOCALAPPDATA%\\Programs\\DevCentr.",
        "install desktop shortcut start menu localappdata per-user portable direct"),
    SettingsEntryMeta("system.app_router", SettingsTopic.system,
        "App Router",
        "Configure the UAC-style ecosystem app chooser overlay (monitor and icon size).",
        "app router overlay primary screen icon size ecosystem jump list devrouter"),
    SettingsEntryMeta("settings.updates", SettingsTopic.updates,
        "Version & Updates",
        "Current build version, install channel badge, auto-check toggle, and update actions.",
        "update updates version upgrade release channel winget direct auto check install restart"),
    SettingsEntryMeta("settings.debug", SettingsTopic.updates,
        "Debug Information",
        "OS, toolkit, channel/policy, daemon health, copy redacted report, and export debug dump.",
        "debug info diagnostics dump redact copy clipboard os arch daemon toolkit"),
    SettingsEntryMeta("settings.logs", SettingsTopic.updates,
        "Application Logs",
        "Active log file path, open logs folder, report issue, and verbose debug logging toggle.",
        "log logs folder file verbose debug logging report issue feedback"),
    SettingsEntryMeta("updates.feeds", SettingsTopic.updates,
        "Update Feed Configuration & Probe Log",
        "Declarative update-config.kdl source, feed URLs, override status, and HTTP probe results.",
        "feed mirror url update-config.kdl installer.kdl probe http override stale diagnostics"),
    SettingsEntryMeta("updates.whats_new", SettingsTopic.whatsNew,
        "What's new",
        "Release highlights, setting shortcuts, and auto-show preference.",
        "whats new changelog release notes highlights update version"),
];

/// Case-insensitive multi-token AND match across title, description, keywords, and topic label.
bool matchesSettingsQuery(in SettingsEntryMeta meta, string query) @safe pure
{
    auto q = query.strip.toLower;
    if (!q.length)
        return true;
    auto haystack = (meta.title ~ " " ~ meta.description ~ " " ~ meta.keywords ~ " "
        ~ settingsTopics[cast(size_t) meta.topic].label ~ " " ~ meta.id).toLower;
    foreach (tok; q.split(" "))
    {
        auto t = tok.strip;
        if (!t.length)
            continue;
        if (!haystack.canFind(t))
            return false;
    }
    return true;
}

/// Map a deep-link setting ID to the topic sub-page that hosts it.
SettingsTopic topicForSettingId(string settingId) @safe pure nothrow
{
    switch (settingId)
    {
    case "workspace.code_root":
    case "workspace.sources":
    case "workspace.storage":
        return SettingsTopic.workspace;
    case "appearance.theme":
    case "appearance.scrollbars":
    case "appearance.icons":
        return SettingsTopic.appearance;
    case "settings.rendering":
        return SettingsTopic.rendering;
    case "appearance.fonts":
        return SettingsTopic.fonts;
    case "terminal.shell":
        return SettingsTopic.terminal;
    case "system.file_manager":
    case "system.install":
    case "system.app_router":
        return SettingsTopic.system;
    case "updates.vibrato":
    case "settings.updates":
    case "settings.debug":
    case "settings.logs":
    case "updates.feeds":
        return SettingsTopic.updates;
    case "updates.whats_new":
        return SettingsTopic.whatsNew;
    default:
        return SettingsTopic.workspace;
    }
}

/// Filter metadata entries matching both global and optional per-subpage query.
const(SettingsEntryMeta)[] filterSettingsMeta(string globalQuery, bool allTopics, SettingsTopic activeTopic,
    string subpageQuery) @safe pure
{
    const(SettingsEntryMeta)[] outList;
    foreach (ref m; settingsCatalogMeta)
    {
        if (!allTopics && m.topic != activeTopic)
            continue;
        if (!matchesSettingsQuery(m, globalQuery))
            continue;
        if (!matchesSettingsQuery(m, subpageQuery))
            continue;
        outList ~= m;
    }
    return outList;
}

/// Delegates wired by `DevCenterApp` into the separate Settings window.
struct SettingsWindowBindings
{
    AppEssentials delegate() @trusted getEssentials;
    ThemeSyncClient delegate() @trusted getThemeSync;
    bool delegate() @trusted getIsDark;
    string delegate() @trusted getThemePref;
    float delegate() @trusted getUserZoom;
    string delegate() @trusted getCodeRoot;
    string delegate() @trusted getUiFontFamily;
    string delegate() @trusted getCodeFontFace;
    string delegate() @trusted getTerminalShell;
    string delegate() @trusted getScrollbarStyle;
    bool delegate() @trusted getCodeFontLigatures;
    bool delegate() @trusted getEnvRefreshAutoRun;
    bool delegate() @trusted getAutoCheckUpdates;
    bool delegate() @trusted getShowWhatsNewAfterUpdate;
    bool delegate() @trusted getVerboseLogs;
    string delegate() @trusted getSettingsFilePath;
    string delegate() @trusted getFeedbackText;
    bool delegate() @trusted getFontsChecked;
    bool delegate(string face) @trusted getFontInstalled;
    bool delegate() @trusted getScriptbookAvailable;
    string delegate() @trusted getFontInstallHint;
    bool delegate() @trusted getFontInstalling;
    string delegate() @trusted getExplorerStatus;
    bool delegate() @trusted getInstalled;
    string delegate() @trusted getAdvisorRepoUrl;
    string delegate() @trusted getCliToolsRepoUrl;
    bool delegate() @trusted getCliToolsPreferImmutable;
    RenderPolicy delegate() @trusted getRenderPolicy;
    StorageThresholds delegate() @trusted getStorageThresholds;
    string delegate() @trusted getAppIconId;
    bool delegate() @trusted getAppIconApplying;
    string delegate() @trusted getAppIconPendingId;
    string delegate() @trusted getAppIconStatusKind;
    string delegate() @trusted getAppIconStatusTitle;
    string delegate() @trusted getAppIconStatusMessage;
    string delegate() @trusted getAppIconIcoPath;

    void delegate(string path) @trusted onApplyCodeRoot;
    void delegate() @trusted onResetCodeRoot;
    void delegate(string pref) @trusted onSetThemePref;
    void delegate(float z) @trusted onSetZoom;
    void delegate(string style) @trusted onSetScrollbarStyle;
    void delegate(RenderPolicy rp) @trusted onSetRenderPolicy;
    void delegate(string face) @trusted onSaveCodeFont;
    void delegate(bool on) @trusted onToggleLigatures;
    void delegate(string face) @trusted onInstallFont;
    void delegate() @trusted onOpenFontLab;
    void delegate() @trusted onOpenAppearanceModal;
    void delegate() @trusted onOpenAdvisorSources;
    void delegate(bool on) @trusted onTogglePreferImmutable;
    void delegate(string shell) @trusted onSaveTerminalShell;
    void delegate(bool on) @trusted onToggleEnvRefreshAutoRun;
    void delegate() @trusted onInstallExplorerMenu;
    void delegate() @trusted onRemoveExplorerMenu;
    void delegate() @trusted onInstallSelf;
    void delegate() @trusted onCheckForUpdates;
    void delegate() @trusted onInstallUpdate;
    void delegate() @trusted onOpenReleaseNotes;
    void delegate() @trusted onCopyDebugInfo;
    void delegate() @trusted onExportDebugDump;
    void delegate() @trusted onOpenLogFile;
    void delegate() @trusted onOpenLogsFolder;
    void delegate() @trusted onSendFeedback;
    void delegate(bool on) @trusted onToggleAutoCheck;
    void delegate(bool on) @trusted onToggleShowWhatsNew;
    void delegate(bool on) @trusted onToggleVerboseLogs;
    void delegate() @trusted onProbeSettings;
    void delegate() @trusted onToggleInspector;
    void delegate(string url) @trusted onOpenUrl;
    void delegate() @trusted onShowWhatsNew;
    void delegate(string path) @trusted onOpenPath;
    void delegate(StorageThresholds t) @trusted onSaveStorageThresholds;
    void delegate() @trusted onOpenStoragePage;
    void delegate(string iconId) @trusted onSelectAppIcon;
    void delegate() @trusted onDockRequested;
    void delegate() @trusted onDetachRequested;
    void delegate() @trusted onRequestHostRebuild;
}

/// Separate searchable Settings window (supports both native Win32Host and headless tests).
final class SettingsWindowController
{
    DuiApp app;
    version (Windows)
        Win32Host host;

    SettingsWindowBindings bindings;
    SettingsTopic activeTopic = SettingsTopic.workspace;
    bool showAllSearchResults;
    DeepLinkController deepLink;

    State!string globalSearch;
    State!string[settingsTopicCount] subpageSearch;
    State!string codeRootField;
    State!size_t fontIndex;
    State!size_t shellIndex;
    State!bool shellOpen;
    State!bool autoCheckState;
    State!bool verboseLogsState;

    string lastBuildError;
    bool testForceRimlessChrome;
    WarmWindowState warmState = WarmWindowState.cold;
    bool hideOnClose = true;
    bool isDetached = false;
    void* _cachedOwnerHwnd = null;

    private string _prevGlobalQuery;
    private size_t _appliedFontIndex;
    private size_t _appliedShellIndex;
    private string _lastFeedbackSeen;

    private static immutable string[] fontFaces = [
        "Cascadia Mono", "JetBrains Mono", "Fira Code", "Iosevka", "Monaspace Neon",
    ];
    private static immutable string[] fontLabels = [
        "Cascadia Mono (recommended default)", "JetBrains Mono", "Fira Code", "Iosevka", "GitHub Monaspace (Neon)",
    ];
    private static immutable string[] shellItems = ["auto", "nushell", "plush", "powershell", "cmd", "bash", "zsh", "fish", "sh"];

    this(SettingsWindowBindings bindings) @trusted
    {
        this.bindings = bindings;
        app.bind(globalSearch);
        foreach (i; 0 .. settingsTopicCount)
            app.bind(subpageSearch[i]);
        app.bind(codeRootField);
        app.bind(fontIndex);
        app.bind(shellIndex);
        app.bind(shellOpen);
        app.bind(autoCheckState);
        app.bind(verboseLogsState);
        syncFromBindings();
        app.init((ref UiBuilder ui) @trusted => buildRoot(ui));
    }

    void syncFromBindings() @trusted
    {
        if (bindings.getCodeRoot !is null)
            codeRootField = bindings.getCodeRoot();
        if (bindings.getCodeFontFace !is null)
        {
            auto face = bindings.getCodeFontFace();
            size_t fi = 0;
            foreach (i, f; fontFaces)
                if (f == face)
                    fi = i;
            fontIndex = fi;
            _appliedFontIndex = fi;
        }
        if (bindings.getTerminalShell !is null)
        {
            auto sh = bindings.getTerminalShell();
            size_t si = 0;
            foreach (i, s; shellItems)
                if (s == sh)
                    si = i;
            shellIndex = si;
            _appliedShellIndex = si;
        }
        if (bindings.getAutoCheckUpdates !is null)
            autoCheckState = bindings.getAutoCheckUpdates();
        if (bindings.getVerboseLogs !is null)
            verboseLogsState = bindings.getVerboseLogs();
        if (bindings.getIsDark !is null)
            app.theme.reset(bindings.getIsDark() ? ThemeMode.dark : ThemeMode.light);
        if (bindings.getRenderPolicy !is null)
            app.dew.renderPolicy = bindings.getRenderPolicy();
        if (bindings.getUserZoom !is null)
            app.dew.setUserZoom(bindings.getUserZoom());
    }

    void syncAppearanceFromApp() @trusted
    {
        syncFromBindings();
        requestRebuild();
    }

    void syncTheme(bool dark, bool animate = true) @trusted
    {
        if (animate)
            app.theme.setMode(dark ? ThemeMode.dark : ThemeMode.light, 150f);
        else
            app.theme.reset(dark ? ThemeMode.dark : ThemeMode.light);
        version (Windows)
            if (host !is null && host.hwnd !is null)
                host.themeChanged(dark);
        requestRebuild();
    }

    void syncThemeTokens(ThemeTokens nextTokens, bool dark) @trusted
    {
        app.theme.setTokens(nextTokens, 0f);
        version (Windows)
            if (host !is null && host.hwnd !is null)
            {
                host.themeChanged(dark);
                host.syncWindowBackground(nextTokens.colors.windowBackground);
                host.invalidate();
            }
        requestRebuild();
    }

    void syncZoom(float z) @trusted
    {
        app.dew.setUserZoom(z);
        version (Windows)
        {
            if (host !is null && host.hwnd !is null)
            {
                host.setUiZoom(z);
                host.invalidate();
            }
        }
        requestRebuild();
    }

    private bool _inRequestRebuild = false;

    void requestRebuild() @trusted nothrow
    {
        if (_inRequestRebuild)
            return;
        _inRequestRebuild = true;
        scope (exit) _inRequestRebuild = false;
        try
        {
            app.requestRebuild();
            version (Windows)
                if (host !is null && host.hwnd !is null)
                    host.invalidate();
            if (bindings.onRequestHostRebuild !is null)
                bindings.onRequestHostRebuild();
        }
        catch (Exception)
        {
        }
    }

    bool isOpen() const @trusted @nogc nothrow
    {
        version (Windows)
            return host !is null && host.hwnd !is null;
        else
            return false;
    }

    void close() @trusted
    {
        version (Windows)
        {
            import core.sys.windows.windows : ShowWindow, SW_HIDE;
            if (host !is null && host.hwnd !is null)
            {
                if (hideOnClose)
                {
                    ShowWindow(host.hwnd, SW_HIDE);
                    warmState = WarmWindowState.warmHidden;
                    return;
                }
                host.closeWindow();
            }
        }
    }

    void prewarm(void* ownerHwnd = null) @trusted
    {
        version (Windows)
        {
            import core.sys.windows.windows : HWND;
            if (host !is null && host.hwnd !is null)
                return;
            syncFromBindings();
            warmState = WarmWindowState.warming;
            ensureNativeHost(cast(HWND) ownerHwnd, false, null);
        }
    }

    void dispose() @trusted
    {
        hideOnClose = false;
        close();
        warmState = WarmWindowState.cold;
    }

    void selectTopic(SettingsTopic topic) @trusted
    {
        activeTopic = topic;
        showAllSearchResults = false;
        resetScroll("settings-content");
        requestRebuild();
    }

    void open(string deepLinkId = null, void* ownerHwnd = null, bool createNative = true) @trusted
    {
        syncFromBindings();
        if (bindings.onProbeSettings !is null && createNative)
            bindings.onProbeSettings();

        if (deepLinkId.length)
        {
            globalSearch = "";
            auto topic = topicForSettingId(deepLinkId);
            subpageSearch[cast(size_t) topic] = "";
            activeTopic = topic;
            showAllSearchResults = false;
            deepLink.jumpTo(deepLinkId, () @trusted {
                resetScroll("settings-content");
            });
        }

        if (!createNative)
            return;

        version (Windows)
        {
            import core.sys.windows.windows : HWND;

            if (host !is null && host.hwnd !is null)
            {
                warmState = WarmWindowState.visible;
                host.restoreAndFocus();
                if (deepLinkId.length)
                    host.startAnimTimer();
                requestRebuild();
                return;
            }
            ensureNativeHost(cast(HWND) ownerHwnd, true, deepLinkId);
        }
    }

    /// Advance transient extra animations (deep-link pulse) without rebuilding while idle.
    bool tickExtraAnimations(float dtMs) @trusted
    {
        const wasDl = deepLink.animating();
        const keep = wasDl && deepLink.tick(dtMs);
        if (wasDl && !keep)
            app.requestRebuild();
        return keep;
    }

    version (Windows)
    private void ensureNativeHost(void* ownerHwnd, bool showNow, string deepLinkId) @trusted
    {
        import core.sys.windows.windows : HWND, ShowWindow, SW_HIDE;
        host = new Win32Host(&app);
        host.postQuitOnDestroy = false;
        host.minLogicalWidth = 760;
        host.minLogicalHeight = 520;
        host.onClosed = () @trusted {
            host = null;
            warmState = WarmWindowState.cold;
        };
        host.onAnimTick = (float dtMs) @trusted {
            return tickExtraAnimations(dtMs);
        };
        host.onPostLayout = () @trusted {
            if (!deepLink.pendingScroll)
                return false;
            deepLink.pendingScroll = false;
            const svId = scrollAreaNodeId("settings-content");
            float sy = scrollOffset("settings-content");
            if (svId.valid && resolveDeepLinkScroll(app.dew.ui.store, svId, deepLink.targetId, sy))
            {
                setScrollOffset("settings-content", sy);
                return true;
            }
            return false;
        };
        host.onKeyPre = (KeyEvent ev) @trusted {
            return handleKey(ev, true);
        };
        // Fast GDI backend (allowGpu = false) avoids cold Vello/wgpu spin-up so Settings opens in <10ms.
        _cachedOwnerHwnd = ownerHwnd;
        if (host.create("DevHome — Settings", 1040, 720, WindowChromeMode.rimless,
                "DevCentrVibratoSettingsWindow", cast(HWND) ownerHwnd, false))
        {
            if (bindings.getAppIconIcoPath !is null)
            {
                import dui.window.icon_apply : applyWindowIconFromIco;
                const activeIco = bindings.getAppIconIcoPath();
                if (activeIco.length)
                    applyWindowIconFromIco(host.hwnd, activeIco);
            }
            if (bindings.getIsDark !is null)
                host.themeChanged(bindings.getIsDark());
            if (showNow)
            {
                warmState = WarmWindowState.visible;
                host.show();
                if (deepLinkId.length)
                    host.startAnimTimer();
            }
            else
            {
                ShowWindow(host.hwnd, SW_HIDE);
                warmState = WarmWindowState.warmHidden;
            }
        }
        else
        {
            host = null;
            warmState = WarmWindowState.cold;
        }
    }

    /// Handle Settings hotkeys (`Ctrl+F` global search, `Ctrl+Shift+F` in-page search, `Escape`).
    bool handleKey(KeyEvent ev, bool closeOnEscape = false, DuiApp* targetApp = null) @trusted
    {
        if (ev.phase != KeyPhase.Down)
            return false;
        if (ev.key == "Escape")
        {
            if (subpageSearch[cast(size_t) activeTopic].value.length)
            {
                subpageSearch[cast(size_t) activeTopic] = "";
                requestRebuild();
                return true;
            }
            if (globalSearch.value.length)
            {
                globalSearch = "";
                showAllSearchResults = false;
                requestRebuild();
                return true;
            }
            if (closeOnEscape)
            {
                close();
                return true;
            }
            return false;
        }
        if (ev.ctrl && !ev.alt && (ev.key == "F" || ev.key == "f"))
        {
            focusByKey(ev.shift ? "settings:subpage-search" : "settings:global-search", targetApp);
            return true;
        }
        return false;
    }

    private void focusByKey(string key, DuiApp* targetApp = null) @trusted
    {
        import dui.text_edit : TextEditState;

        DuiApp* dst = targetApp !is null ? targetApp : &app;
        foreach (i, ref n; dst.dew.ui.store.nodes)
        {
            if (n.focusKey == key)
            {
                const id = NodeId(cast(uint) i);
                dst.dew.focus(id, true);
                const h = dst.paintHints.lookup(id);
                if (h.editStatePtr != 0)
                {
                    if (auto es = cast(TextEditState) cast(void*) h.editStatePtr)
                        es.touchBlink();
                }
                if (dst is &app)
                    requestRebuild();
                else
                    dst.requestRebuild();
                return;
            }
        }
    }

    /// Build just the Settings nested body (left category panel + right pane) for docking under a Breadcrumb.
    Widget buildEmbeddedContent(float availW) @trusted
    {
        enum float topicPanelW = 248f;
        const rightW = availW - topicPanelW - 1f - 2f * pagePaddingPx;
        beginKitBuild(app.theme.current, rightW > 200f ? rightW : 200f);
        syncTransientState();
        const gq = globalSearch.value.strip;
        size_t[settingsTopicCount] topicCounts;
        size_t totalGlobalMatches = 0;
        computeMatchCounts(gq, topicCounts, totalGlobalMatches);
        auto leftPanel = buildTopicPanel(topicPanelW, gq, topicCounts, totalGlobalMatches);
        auto rightPane = buildRightPane(gq, topicCounts, totalGlobalMatches);
        return HStack(leftPanel, Separator(true), rightPane)
            .flexGrow(1).clipContent(true).alignItems(AlignItems.Stretch).width(Length.percent(100));
    }

    private void syncTransientState() @trusted
    {
        if (bindings.getEssentials !is null)
        {
            auto ess = bindings.getEssentials();
            if (ess !is null)
            {
                auto snap = ess.snapshot();
                if (snap.autoCheckEnabled != autoCheckState.value && bindings.onToggleAutoCheck !is null)
                    bindings.onToggleAutoCheck(autoCheckState.value);
                if (snap.verboseLogging != verboseLogsState.value && bindings.onToggleVerboseLogs !is null)
                    bindings.onToggleVerboseLogs(verboseLogsState.value);
            }
        }
        if (fontIndex.value != _appliedFontIndex)
        {
            _appliedFontIndex = fontIndex.value;
            const face = fontFaces[fontIndex.value < fontFaces.length ? fontIndex.value : 0];
            if (bindings.onSaveCodeFont !is null)
                bindings.onSaveCodeFont(face);
        }
        if (shellIndex.value != _appliedShellIndex)
        {
            _appliedShellIndex = shellIndex.value;
            const picked = shellIndex.value < shellItems.length ? shellItems[shellIndex.value] : "auto";
            if (bindings.onSaveTerminalShell !is null)
                bindings.onSaveTerminalShell(picked);
        }
    }

    private void computeMatchCounts(string gq, out size_t[settingsTopicCount] topicCounts, out size_t totalGlobalMatches) @trusted
    {
        if (gq != _prevGlobalQuery)
        {
            if (gq.length && !_prevGlobalQuery.length)
                showAllSearchResults = true;
            else if (!gq.length)
                showAllSearchResults = false;
            _prevGlobalQuery = gq;
        }
        foreach (ref m; settingsCatalogMeta)
        {
            if (matchesSettingsQuery(m, gq))
            {
                topicCounts[cast(size_t) m.topic]++;
                totalGlobalMatches++;
            }
        }
        if (gq.length && !showAllSearchResults && topicCounts[cast(size_t) activeTopic] == 0)
            showAllSearchResults = true;
    }

    void openUniConfigForApp() @trusted
    {
        const sp = bindings.getSettingsFilePath !is null ? bindings.getSettingsFilePath() : "";
        if (!(sp.length && openWithUniConfig(sp)))
            openUniConfigHome();
    }

    Widget buildRoot(ref UiBuilder ui) @trusted
    {
        try
        {
            auto w = buildRootUnsafe();
            lastBuildError = null;
            return w;
        }
        catch (Throwable e)
        {
            lastBuildError = e.msg;
            beginKitBuild(app.theme.current, 600f);
            return VStack(
                Label("Settings hit an error while drawing.", LabelStyle.title2),
                Muted(e.msg)
            ).padding(20).spacing(10).width(Length.percent(100)).height(Length.percent(100));
        }
    }

    private Widget buildRootUnsafe() @trusted
    {
        const vw = uiViewportWidth();
        enum float topicPanelW = 264f;
        const rightW = vw - topicPanelW - 1f - 2f * pagePaddingPx;
        beginKitBuild(app.theme.current, rightW > 200f ? rightW : 200f);

        syncTransientState();
        const gq = globalSearch.value.strip;
        size_t[settingsTopicCount] topicCounts;
        size_t totalGlobalMatches = 0;
        computeMatchCounts(gq, topicCounts, totalGlobalMatches);

        auto leftPanel = buildTopicPanel(topicPanelW, gq, topicCounts, totalGlobalMatches);
        auto rightPane = buildRightPane(gq, topicCounts, totalGlobalMatches);

        auto body = HStack(leftPanel, Separator(true), rightPane)
            .flexGrow(1).clipContent(true).alignItems(AlignItems.Stretch).width(Length.percent(100));

        return VStack(buildTitleBar(), Separator(), body)
            .width(Length.percent(100)).height(Length.percent(100)).alignItems(AlignItems.Stretch);
    }

    private Widget buildTitleBar() @trusted
    {
        Widget[] leftKids = [
            VectorIcon(lucideSettings(), 16),
            Label("Settings", LabelStyle.title3).margin(0),
            Badge("DevHome", BadgeVariant.outline),
        ];
        Widget[] rightKids = [
            IconLabelButton(uniConfigIconPtr(), "Open in UniConfig", () @trusted {
                openUniConfigForApp();
            }, ButtonVariant.bordered).margin(0),
            StyledButton("Dock", ButtonVariant.bordered, () @trusted {
                toggleDetach();
            }).margin(0),
            themedIconButton((bindings.getIsDark !is null && bindings.getIsDark()) ? ChromeIcon.sun : ChromeIcon.moon, () @trusted {
                if (bindings.onSetThemePref !is null && bindings.getIsDark !is null)
                    bindings.onSetThemePref(bindings.getIsDark() ? "light" : "dark");
            }),
        ];

        WindowChromeMode mode = WindowChromeMode.native_;
        WindowControlActions winActs;
        if (testForceRimlessChrome)
        {
            mode = WindowChromeMode.rimless;
        }
        else
        {
            version (Windows)
            {
                if (host !is null)
                {
                    mode = host.chromeMode;
                    winActs = WindowControlActions(
                        () @trusted { uiMinimizeWindow(); },
                        () @trusted { uiToggleMaximizeWindow(); requestRebuild(); },
                        () @trusted { uiCloseWindow(); },
                        uiIsWindowMaximized()
                    );
                }
            }
        }
        return buildDevHomeTitleBar(mode, leftKids, rightKids, winActs, topBarHeightPx);
    }

    private ClickHandler makeTopicClick(SettingsTopic t) @trusted
    {
        return () @trusted { selectTopic(t); };
    }

    private Widget topicRow(const(IconGlyph)* icon, string label, bool selected, ClickHandler onClick,
        string focusKeyStr, size_t count = 0, bool showCount = false) @trusted
    {
        Widget[] kids = [
            VectorIcon(icon, 15),
            Label(label, LabelStyle.secondary).flexGrow(1),
        ];
        if (showCount)
            kids ~= Badge(to!string(count), selected ? BadgeVariant.accent : BadgeVariant.outline);
        auto row = HStack(kids).spacing(8).paddingXY(10, 7).alignItems(AlignItems.Center)
            .width(Length.percent(100)).focusable().focusKey(focusKeyStr).cursor(CursorShape.Pointer).onClick(onClick);
        return hintSurface(row, selected ? SurfaceRole.listRowSelected : SurfaceRole.listRow, false, 6);
    }

    private Widget buildTopicPanel(float w, string gq, const size_t[settingsTopicCount] topicCounts,
        size_t totalMatches) @trusted
    {
        Widget searchBox = SearchField_(&globalSearch, "Find all settings…")
            .focusKey("settings:global-search").width(Length.percent(100));

        Widget[] searchKids = [searchBox];
        if (gq.length)
        {
            searchKids ~= HStack(
                Label(to!string(totalMatches) ~ " match(es)", LabelStyle.caption).flexGrow(1),
                Btn("Clear", () @trusted {
                    globalSearch = "";
                    showAllSearchResults = false;
                }, ButtonVariant.plain)
            ).spacing(6).alignItems(AlignItems.Center).width(Length.percent(100));
        }

        Widget[] navRows;
        if (gq.length)
        {
            navRows ~= topicRow(lucideSearch(), "All Results", showAllSearchResults, () @trusted {
                showAllSearchResults = true;
                resetScroll("settings-content");
                requestRebuild();
            }, "settings:topic:all", totalMatches, true);
            navRows ~= Separator();
        }

        foreach (i, ref meta; settingsTopics)
        {
            if (gq.length && topicCounts[i] == 0)
                continue;
            const selected = !showAllSearchResults && activeTopic == meta.topic;
            navRows ~= topicRow(settingsTopicIcon(meta.topic), meta.label, selected,
                makeTopicClick(meta.topic), "settings:topic:" ~ to!string(i),
                topicCounts[i], gq.length > 0);
        }

        if (gq.length && totalMatches == 0)
            navRows ~= Muted("No topics match \"" ~ gq ~ "\".", w - 24f);

        return hintSurface(
            VStack(
                VStack(searchKids).spacing(6).width(Length.percent(100)).alignItems(AlignItems.Stretch),
                Separator(),
                ScrollArea_("settings-topics", VStack(navRows).spacing(3).alignItems(AlignItems.Stretch)
                    .width(Length.percent(100)), false),
                Label("Ctrl+F global · Ctrl+Shift+F page", LabelStyle.caption).margin(0)
            ).spacing(8).padding(12).width(w).height(Length.percent(100)).clipContent(true).alignItems(AlignItems.Stretch),
            SurfaceRole.sidebar
        );
    }

    private ClickHandler makeSelectTopicClick(SettingsTopic t) @trusted
    {
        return () @trusted { selectTopic(t); };
    }

    private ClickHandler makeOpenSettingClick(string id) @trusted
    {
        return () @trusted { open(id, null, false); };
    }

    private ClickHandler makeOpenUrlClick(string url) @trusted
    {
        return () @trusted {
            if (bindings.onOpenUrl !is null)
                bindings.onOpenUrl(url);
        };
    }

    private Widget buildRightPane(string gq, const size_t[settingsTopicCount] topicCounts,
        size_t totalGlobalMatches) @trusted
    {
        const bool allMode = gq.length > 0 && showAllSearchResults;
        const size_t tIdx = cast(size_t) activeTopic;
        const string sq = subpageSearch[tIdx].value.strip;

        string title = allMode ? "All Matching Settings" : settingsTopics[tIdx].label;
        string desc = allMode
            ? ("Showing settings across all topics matching \"" ~ gq ~ "\".")
            : settingsTopics[tIdx].description;
        string placeholder = allMode ? "Find matching settings…" : settingsTopics[tIdx].searchPlaceholder;

        auto filtered = filterSettingsMeta(gq, allMode, activeTopic, sq);
        size_t poolCount = 0;
        foreach (ref m; settingsCatalogMeta)
            if (allMode || m.topic == activeTopic)
                poolCount++;

        Widget[] filterRowKids = [
            VStack(SearchField_(&subpageSearch[tIdx], placeholder).focusKey("settings:subpage-search"))
                .flexGrow(1).alignItems(AlignItems.Stretch),
        ];
        if (sq.length)
            filterRowKids ~= Btn("Clear", () @trusted { subpageSearch[tIdx] = ""; }, ButtonVariant.bordered);
        filterRowKids ~= Label(format("Showing %d of %d", filtered.length, poolCount), LabelStyle.caption);

        Widget[] titleRowKids = [Label(title, LabelStyle.title1).margin(0)];
        if (allMode || contentWidth() >= 520f)
        {
            titleRowKids ~= Spacer();
            titleRowKids ~= allMode
                ? Badge(to!string(totalGlobalMatches) ~ " total", BadgeVariant.accent)
                : Badge(settingsTopics[tIdx].label, BadgeVariant.outline);
        }
        auto header = VStack(
            HStack(titleRowKids).spacing(8).width(Length.percent(100)).alignItems(AlignItems.Center),
            Muted(desc, contentWidth()),
            HStack(filterRowKids).spacing(8).width(Length.percent(100)).alignItems(AlignItems.Center),
        ).spacing(6).padding(pagePaddingPx).width(Length.percent(100)).alignItems(AlignItems.Stretch);

        Widget[] cards;
        foreach (ref meta; filtered)
        {
            auto card = buildEntryWidget(meta.id);
            if (allMode)
            {
                cards ~= VStack(
                    HStack(
                        Badge(settingsTopics[cast(size_t) meta.topic].label, BadgeVariant.secondary),
                        Spacer(),
                        Btn("Open in " ~ settingsTopics[cast(size_t) meta.topic].label,
                            makeSelectTopicClick(meta.topic), ButtonVariant.plain)
                    ).spacing(8).width(Length.percent(100)).alignItems(AlignItems.Center),
                    card
                ).spacing(4).width(Length.percent(100)).alignItems(AlignItems.Stretch);
            }
            else
            {
                cards ~= card;
            }
        }

        if (!cards.length)
        {
            cards ~= Card(
                Label("No matching settings", LabelStyle.title3),
                Muted("Try a different search term or clear the active filter(s).", contentWidth() - 48f),
                Row(Btn("Clear filters", () @trusted {
                    globalSearch = "";
                    subpageSearch[tIdx] = "";
                    showAllSearchResults = false;
                }, ButtonVariant.secondary))
            );
        }

        auto scrollBody = ScrollArea_("settings-content",
            VStack(cards).padding(pagePaddingPx).spacing(12)
                .width(Length.percent(100)).alignItems(AlignItems.Stretch),
            true);

        return VStack(header, Separator(), scrollBody)
            .spacing(0).flexGrow(1).height(Length.percent(100)).clipContent(true).alignItems(AlignItems.Stretch);
    }

    void toggleDetach() @trusted
    {
        isDetached = !isDetached;
        if (!isDetached)
        {
            // Dock back inside main window
            close();
            if (bindings.onDockRequested !is null)
                bindings.onDockRequested();
        }
        else
        {
            // Pop out to detached top-level Win32 window (same process!)
            if (bindings.onDetachRequested !is null)
                bindings.onDetachRequested();
            else
                open(null, _cachedOwnerHwnd, true);
        }
        requestRebuild();
    }

    private Widget buildEntryWidget(string id) @trusted
    {
        const w = contentWidth() - 48f;
        switch (id)
        {
        case "workspace.code_root":
            return settingAnchor(deepLink, "workspace.code_root", Card(
                SectionHeader("Workspace & Code Root"),
                Muted("Root directory scanned for Git repositories, org rules, and project templates.", w),
                Field(&codeRootField, "e.g. Z:\\code", () @trusted {
                    if (bindings.onApplyCodeRoot !is null)
                        bindings.onApplyCodeRoot(codeRootField.value);
                }),
                Actions(
                    Act("Browse…", () @trusted {
                        auto cur = bindings.getCodeRoot !is null ? bindings.getCodeRoot() : codeRootField.value;
                        auto picked = uiBrowseFolder("Select Code Root Directory", cur);
                        if (picked.length && bindings.onApplyCodeRoot !is null)
                            bindings.onApplyCodeRoot(picked);
                    }, ButtonVariant.secondary),
                    Act("Apply & Rescan", () @trusted {
                        if (bindings.onApplyCodeRoot !is null)
                            bindings.onApplyCodeRoot(codeRootField.value);
                    }, ButtonVariant.accent),
                    Act("Open Folder", () @trusted {
                        if (bindings.onOpenPath !is null && bindings.getCodeRoot !is null)
                            bindings.onOpenPath(bindings.getCodeRoot());
                    }),
                    Act("Reset Default", () @trusted {
                        if (bindings.onResetCodeRoot !is null)
                            bindings.onResetCodeRoot();
                    })
                )
            ));

        case "workspace.sources":
            {
                auto advUrl = bindings.getAdvisorRepoUrl !is null ? bindings.getAdvisorRepoUrl() : "";
                auto cliUrl = bindings.getCliToolsRepoUrl !is null ? bindings.getCliToolsRepoUrl() : "";
                auto prefImm = bindings.getCliToolsPreferImmutable !is null ? bindings.getCliToolsPreferImmutable() : true;
                return settingAnchor(deepLink, "workspace.sources", Card(
                    SectionHeader("Catalog & Advisor Sources"),
                    Muted("Remote Git definition sources used by Stack Advisor and CLI equivalence rules.", w),
                    KeyValue("Stack Advisor repo", advUrl.length ? advUrl : "(default)"),
                    KeyValue("CLI Tools catalog repo", cliUrl.length ? cliUrl : "(default)"),
                    Toggle("Prefer immutable/user-scoped CLI installs", prefImm, (bool on) @trusted {
                        if (bindings.onTogglePreferImmutable !is null)
                            bindings.onTogglePreferImmutable(on);
                    }),
                    Row(Btn("Edit Stack Advisor Source…", () @trusted {
                        if (bindings.onOpenAdvisorSources !is null)
                            bindings.onOpenAdvisorSources();
                    }))
                ));
            }

        case "workspace.storage":
            {
                auto st = bindings.getStorageThresholds !is null ? bindings.getStorageThresholds() : StorageThresholds.init;
                static immutable uint[] driveWarnOpts = [75, 80, 85, 90];
                static immutable const(char)[][] driveWarnLabels = ["75%", "80%", "85%", "90%"];
                static immutable uint[] driveCritOpts = [90, 95, 98];
                static immutable const(char)[][] driveCritLabels = ["90%", "95%", "98%"];
                static immutable ulong[] sizeOpts = [512, 1024, 2048, 5120, 10240];
                static immutable const(char)[][] sizeLabels = ["512 MiB", "1 GiB", "2 GiB", "5 GiB", "10 GiB"];
                static immutable uint[] ageOpts = [7, 14, 30, 60, 90];
                static immutable const(char)[][] ageLabels = ["7d", "14d", "30d", "60d", "90d"];

                size_t warnSel = 2;
                foreach (i, v; driveWarnOpts) if (st.driveWarnPercent == v) warnSel = i;
                size_t critSel = 1;
                foreach (i, v; driveCritOpts) if (st.driveCriticalPercent == v) critSel = i;
                size_t sizeSel = 2;
                foreach (i, v; sizeOpts) if (st.artifactWarnSizeMb == v) sizeSel = i;
                size_t ageSel = 1;
                foreach (i, v; ageOpts) if (st.staleWarnDays == v) ageSel = i;

                void saveNext(StorageThresholds next) @trusted
                {
                    if (next.driveCriticalPercent <= next.driveWarnPercent)
                        next.driveCriticalPercent = next.driveWarnPercent + 5 <= 99 ? next.driveWarnPercent + 5 : 99;
                    if (bindings.onSaveStorageThresholds !is null)
                        bindings.onSaveStorageThresholds(next);
                }

                return settingAnchor(deepLink, "workspace.storage", Card(
                    SectionHeader("Storage Monitoring & Thresholds"),
                    Muted("Warn when workspace drive fills up or when an unshared build/dependency cache exceeds BOTH size and idle-age thresholds.", w),
                    Toggle("Enable storage & cache threshold warnings", st.warningsEnabled, (bool on) @trusted {
                        auto next = st;
                        next.warningsEnabled = on;
                        saveNext(next);
                    }),
                    Label(format("Drive warning threshold: %u%%", st.driveWarnPercent), LabelStyle.headline),
                    Chips(cast(const(char)[][]) driveWarnLabels, warnSel, (size_t idx) @trusted {
                        auto next = st;
                        next.driveWarnPercent = driveWarnOpts[idx];
                        saveNext(next);
                    }, w),
                    Label(format("Drive critical threshold: %u%%", st.driveCriticalPercent), LabelStyle.headline),
                    Chips(cast(const(char)[][]) driveCritLabels, critSel, (size_t idx) @trusted {
                        auto next = st;
                        next.driveCriticalPercent = driveCritOpts[idx];
                        saveNext(next);
                    }, w),
                    Label(format("Artifact size threshold: %s", formatBytes(st.artifactWarnSizeMb * 1024UL * 1024UL)), LabelStyle.headline),
                    Chips(cast(const(char)[][]) sizeLabels, sizeSel, (size_t idx) @trusted {
                        auto next = st;
                        next.artifactWarnSizeMb = sizeOpts[idx];
                        saveNext(next);
                    }, w),
                    Label(format("Stale age threshold: %u days idle", st.staleWarnDays), LabelStyle.headline),
                    Chips(cast(const(char)[][]) ageLabels, ageSel, (size_t idx) @trusted {
                        auto next = st;
                        next.staleWarnDays = ageOpts[idx];
                        saveNext(next);
                    }, w),
                    Actions(
                        Act("Open Storage Monitor", () @trusted {
                            if (bindings.onOpenStoragePage !is null)
                                bindings.onOpenStoragePage();
                        }, ButtonVariant.accent)
                    )
                ));
            }

        case "appearance.theme":
            {
                const z = bindings.getUserZoom !is null ? bindings.getUserZoom() : 1.0f;
                Widget themeWidget;
                if (bindings.getThemeSync !is null)
                {
                    auto ts = bindings.getThemeSync();
                    ThemeSelectorOptions sopts;
                    sopts.showFullPaletteByDefault = true;
                    sopts.maxWidth = w;
                    themeWidget = ThemeSelectorCard(ts, sopts, () @trusted { requestRebuild(); });
                }
                else
                {
                    static immutable const(char)[][] themeOptions = ["System", "Light", "Dark"];
                    const tp = bindings.getThemePref !is null ? bindings.getThemePref() : "system";
                    size_t sel = tp == "light" ? 1 : (tp == "dark" ? 2 : 0);
                    themeWidget = Chips(cast(const(char)[][]) themeOptions, sel, (size_t idx) @trusted {
                        if (bindings.onSetThemePref !is null)
                            bindings.onSetThemePref(idx == 0 ? "system" : (idx == 1 ? "light" : "dark"));
                    }, w);
                }
                return settingAnchor(deepLink, "appearance.theme", VStack(
                    themeWidget,
                    Card(
                        SectionHeader("Scaling & Layout Inspector"),
                        Muted("Adjust UI zoom (Ctrl++ / Ctrl+- / Ctrl+0) or press F12 to toggle the live layout inspector.", w),
                        Label(format("UI Zoom: %.0f%%", z * 100f), LabelStyle.headline),
                        ButtonWrap(
                            [
                                Btn("Zoom Out (−)", () @trusted {
                                    if (bindings.onSetZoom !is null) bindings.onSetZoom(z - 0.1f);
                                }),
                                Btn("Reset (100%)", () @trusted {
                                    if (bindings.onSetZoom !is null) bindings.onSetZoom(1.0f);
                                }),
                                Btn("Zoom In (+)", () @trusted {
                                    if (bindings.onSetZoom !is null) bindings.onSetZoom(z + 0.1f);
                                }),
                                Btn("Toggle Layout Inspector (F12)", () @trusted {
                                    if (bindings.onToggleInspector !is null) bindings.onToggleInspector();
                                }, ButtonVariant.bordered),
                            ],
                            ["Zoom Out (−)", "Reset (100%)", "Zoom In (+)", "Toggle Layout Inspector (F12)"],
                            w
                        )
                    )
                ).spacing(12).width(Length.percent(100)).alignItems(AlignItems.Stretch));
            }

        case "appearance.scrollbars":
            {
                const ss = bindings.getScrollbarStyle !is null ? bindings.getScrollbarStyle() : "proximity";
                const uiFont = bindings.getUiFontFamily !is null ? bindings.getUiFontFamily() : "Google Sans";
                return settingAnchor(deepLink, "appearance.scrollbars", Card(
                    SectionHeader("Scrollbar Interaction"),
                    Muted("Choose how vertical scrollbars expand and hide across scrollable surfaces.", w),
                    Chips(cast(const(char)[][]) ["Safe Inset + Proximity Expand", "macOS Auto-Hide Overlay"],
                        ss == "macos" ? 1 : 0, (size_t idx) @trusted {
                            if (bindings.onSetScrollbarStyle !is null)
                                bindings.onSetScrollbarStyle(idx == 1 ? "macos" : "proximity");
                        }, w),
                    Muted("UI Sans Font: " ~ uiFont ~ " (configurable in Font Comparison Lab).", w),
                    Actions(
                        Act("Edit Engine Defaults in UniConfig…", () @trusted {
                            const dp = defaultDuiEngineDefaultsPath();
                            if (!openWithUniConfig(dp))
                                openUniConfigHome();
                        }, ButtonVariant.bordered),
                        Act("Open UniConfig Home", () @trusted {
                            openUniConfigHome();
                        })
                    )
                ));
            }

        case "settings.rendering":
            return buildRenderingCard(w);

        case "appearance.icons":
            {
                const string activeIconId = bindings.getAppIconId !is null && bindings.getAppIconId().length
                    ? bindings.getAppIconId() : "current";
                const bool applying = bindings.getAppIconApplying !is null && bindings.getAppIconApplying();
                const string pendingId = bindings.getAppIconPendingId !is null ? bindings.getAppIconPendingId() : "";
                const string statusKind = bindings.getAppIconStatusKind !is null ? bindings.getAppIconStatusKind() : "";
                const string statusTitle = bindings.getAppIconStatusTitle !is null ? bindings.getAppIconStatusTitle() : "";
                const string statusMessage = bindings.getAppIconStatusMessage !is null ? bindings.getAppIconStatusMessage() : "";
                AppIconChoice[2] choices = [
                    AppIconChoice("current", "Orbital Core", "Teal & white DevHome mark.", "Default", devHomeBrandIconPtr(), "devhome.ico"),
                    AppIconChoice("legacy", "Classic Gable", "Original indigo & amber gable mark.", "Classic", &appIconDevHomeLegacy, "devhome-legacy.ico"),
                ];
                IconBrandPickerOptions opts;
                opts.busy = applying;
                opts.pendingId = pendingId;
                opts.maxWidth = w;
                opts.activeActionLabel = "Active Icon";
                opts.selectActionLabel = "Use This Icon";
                opts.applyingActionLabel = "Applying…";

                Widget[] cardKids = [
                    SectionHeader("App Icon",
                        Badge(applying ? "Applying…" : "Live · No Restart",
                            applying ? BadgeVariant.secondary : BadgeVariant.accent)),
                    Muted("Switch DevHome's icon immediately across the titlebar, live taskbar button, Alt+Tab, and Windows shortcuts without restarting the app.", w),
                    IconBrandPicker(choices[], activeIconId, (string nextId) @trusted {
                        if (bindings.onSelectAppIcon !is null)
                            bindings.onSelectAppIcon(nextId);
                        requestRebuild();
                    }, opts),
                ];
                if (applying)
                {
                    cardKids ~= IndeterminateBar(4f);
                    cardKids ~= Alert(
                        statusTitle.length ? statusTitle : "Applying icon…",
                        statusMessage.length ? statusMessage : "Updating live window icon and Windows shortcuts…",
                        AlertVariant.info);
                }
                else if (statusKind == "success")
                {
                    cardKids ~= Alert(statusTitle, statusMessage, AlertVariant.success);
                }
                else if (statusKind == "warning")
                {
                    cardKids ~= Alert(statusTitle, statusMessage, AlertVariant.warning);
                }
                else if (statusKind == "error")
                {
                    cardKids ~= Alert(statusTitle, statusMessage, AlertVariant.destructive);
                }
                cardKids ~= Label("Archived originals preserved under app/assets/icons/history/", LabelStyle.caption);
                return settingAnchor(deepLink, "appearance.icons", Card(cardKids));
            }

        case "appearance.fonts":
            {
                const selectedFace = fontFaces[fontIndex.value < fontFaces.length ? fontIndex.value : 0];
                const checked = bindings.getFontsChecked !is null && bindings.getFontsChecked();
                const isInst = bindings.getFontInstalled !is null && bindings.getFontInstalled(selectedFace);
                const installing = bindings.getFontInstalling !is null && bindings.getFontInstalling();
                const hasSb = bindings.getScriptbookAvailable !is null && bindings.getScriptbookAvailable();
                const hint = bindings.getFontInstallHint !is null ? bindings.getFontInstallHint() : "";
                const ligs = bindings.getCodeFontLigatures !is null && bindings.getCodeFontLigatures();
                Widget fontHeader = w >= 500f
                    ? SectionHeader("Code & Terminal Fonts", PrimaryBtn("Open Font Comparison Lab", () @trusted {
                        if (bindings.onOpenFontLab !is null) bindings.onOpenFontLab();
                    }))
                    : VStack(
                        SectionHeader("Code & Terminal Fonts"),
                        PrimaryBtn("Open Font Comparison Lab", () @trusted {
                            if (bindings.onOpenFontLab !is null) bindings.onOpenFontLab();
                        })
                    ).spacing(6).width(Length.percent(100)).alignItems(AlignItems.Start);
                return settingAnchor(deepLink, "appearance.fonts", Card(
                    fontHeader,
                    Muted("Select the primary monospace font used in DevHome terminals and code previews.", w),
                    RadioGroup(cast(const(char)[][]) fontLabels, fontIndex),
                    !checked
                        ? Muted("Checking installed fonts…", w)
                        : (isInst
                            ? Alert(selectedFace ~ " is installed", "Ready for code blocks and repository terminals.", AlertVariant.success)
                            : Alert(selectedFace ~ " is not installed", "Install with Scriptbook or compare faces in the Font Lab.", AlertVariant.warning)),
                    Toggle("Show ligature demo line", ligs, (bool on) @trusted {
                        if (bindings.onToggleLigatures !is null) bindings.onToggleLigatures(on);
                    }),
                    Actions(
                        Act(installing ? "Installing…" : "Install Selected Font", () @trusted {
                            if (bindings.onInstallFont !is null) bindings.onInstallFont(selectedFace);
                        }, ButtonVariant.secondary, installing || !hasSb || hint.length > 0),
                        Act("Full Appearance Modal…", () @trusted {
                            if (bindings.onOpenAppearanceModal !is null) bindings.onOpenAppearanceModal();
                        })
                    )
                ));
            }

        case "terminal.shell":
            {
                const autoRun = bindings.getEnvRefreshAutoRun !is null && bindings.getEnvRefreshAutoRun();
                return settingAnchor(deepLink, "terminal.shell", Card(
                    SectionHeader("Repository Terminal"),
                    Muted("Choose preferred shell (auto selects Nushell when nu is on PATH) and env-refresh behavior.", w),
                    ComboBox(cast(const(char)[][]) shellItems, shellIndex, shellOpen, "Shell"),
                    Toggle("Env refresh: inject and run (skip Enter)", autoRun, (bool on) @trusted {
                        if (bindings.onToggleEnvRefreshAutoRun !is null) bindings.onToggleEnvRefreshAutoRun(on);
                    })
                ));
            }

        case "system.file_manager":
            {
                const status = bindings.getExplorerStatus !is null ? bindings.getExplorerStatus() : "Status: unknown";
                return settingAnchor(deepLink, "system.file_manager", Card(
                    SectionHeader("File Manager Integration"),
                    Muted("Adds DevHome folder context-menu entries (New File, New Project, New Installer, Open).", w),
                    Label(status, LabelStyle.tertiary),
                    Actions(
                        Act("Install File-Manager Menu", () @trusted {
                            if (bindings.onInstallExplorerMenu !is null) bindings.onInstallExplorerMenu();
                        }),
                        Act("Remove Menu", () @trusted {
                            if (bindings.onRemoveExplorerMenu !is null) bindings.onRemoveExplorerMenu();
                        })
                    )
                ));
            }

        case "system.app_router":
            {
                auto rcfg = loadRouterSettings();
                const szLabel = rcfg.iconSize <= 56 ? "Compact (56 px)"
                    : (rcfg.iconSize >= 96 ? "Large (96 px)" : "Medium (72 px)");
                return settingAnchor(deepLink, "system.app_router", Card(
                    SectionHeader("App Router"),
                    Muted("Separate-process overlay for routing projects, folders, and files across installed DevCentr apps.", w),
                    Toggle("Show on primary screen", rcfg.showOnPrimary, (bool on) @trusted {
                        auto cur = loadRouterSettings();
                        cur.showOnPrimary = on;
                        saveRouterSettings(cur);
                    }),
                    Label("Icon size: " ~ szLabel, LabelStyle.tertiary),
                    Actions(
                        Act("S (56 px)", () @trusted {
                            auto cur = loadRouterSettings();
                            cur.iconSize = 56;
                            saveRouterSettings(cur);
                        }, rcfg.iconSize == 56 ? ButtonVariant.accent : ButtonVariant.bordered),
                        Act("M (72 px)", () @trusted {
                            auto cur = loadRouterSettings();
                            cur.iconSize = 72;
                            saveRouterSettings(cur);
                        }, rcfg.iconSize == 72 ? ButtonVariant.accent : ButtonVariant.bordered),
                        Act("L (96 px)", () @trusted {
                            auto cur = loadRouterSettings();
                            cur.iconSize = 96;
                            saveRouterSettings(cur);
                        }, rcfg.iconSize == 96 ? ButtonVariant.accent : ButtonVariant.bordered),
                        Act("Test App Router", () @trusted {
                            import std.file : exists, thisExePath;
                            import std.path : buildPath, dirName;
                            import std.process : Config, environment, spawnProcess;

                            string exe = "";
                            try
                            {
                                auto cand = buildPath(dirName(thisExePath()), "DevRouter.exe");
                                if (exists(cand)) exe = cand;
                            }
                            catch (Exception) {}
                            if (!exe.length)
                            {
                                version (Windows)
                                {
                                    auto lad = environment.get("LOCALAPPDATA", "");
                                    if (lad.length)
                                    {
                                        auto c2 = buildPath(lad, "Programs", "DevCentr", "DevRouter.exe");
                                        if (exists(c2)) exe = c2;
                                    }
                                }
                            }
                            if (exe.length)
                            {
                                import std.file : getcwd;
                                string sampleId = "";
                                try
                                    sampleId = getcwd();
                                catch (Exception) {}
                                try
                                    spawnProcess([exe, "--entity", "project", "--id", sampleId, "--source", "devhome"], null, Config.detached);
                                catch (Exception) {}
                            }
                        })
                    )
                ));
            }

        case "system.install":
            {
                const isInst = bindings.getInstalled !is null && bindings.getInstalled();
                return settingAnchor(deepLink, "system.install", Card(
                    SectionHeader("Desktop Installation",
                        isInst ? Badge("Installed", BadgeVariant.accent) : Badge("Portable / Dev", BadgeVariant.outline)),
                    Muted(isInst
                        ? "Running from the per-user installation under %LOCALAPPDATA%\\Programs\\DevCentr."
                        : "Running outside the per-user install folder. Install to receive direct in-app updates and a Start Menu shortcut.", w),
                    isInst
                        ? Muted("Use Updates & Diagnostics to check for and apply newer releases.", w)
                        : Row(PrimaryBtn("Install DevHome", () @trusted {
                            if (bindings.onInstallSelf !is null) bindings.onInstallSelf();
                        }))
                ));
            }

        case "settings.updates":
        case "settings.debug":
        case "settings.logs":
            return buildUpdatesCardById(id);

        case "updates.feeds":
            return buildUpdateFeedsDiagnosticsCard();

        case "updates.whats_new":
            return buildWhatsNewCard(w);

        default:
            return Card(Muted("Unknown setting: " ~ id));
        }
    }

    private UpdatesDiagnosticsModel makeUpdatesModel(out UpdatesDiagnosticsSnapshot snap) @trusted
    {
        if (bindings.getEssentials !is null)
        {
            auto ess = bindings.getEssentials();
            if (ess !is null)
                snap = ess.snapshot();
        }
        UpdatesDiagnosticsModel m;
        m.appName = snap.appName.length ? snap.appName : "DevHome";
        m.currentVersion = snap.currentVersion.length ? snap.currentVersion : "0.0.0";
        m.buildId = snap.buildId;
        m.installChannel = snap.installChannel;
        m.updatePolicy = snap.updatePolicy;
        m.updateStatus = snap.updateStatus;
        m.statusMessage = snap.statusMessage;
        m.latestVersion = snap.latestVersion;
        m.managedCommand = snap.managedCommand;
        m.releaseNotesUrl = snap.releaseNotesUrl;
        m.lastKnownGoodRepoUrl = snap.lastKnownGoodRepoUrl;
        m.cascadeTrace = snap.cascadeTrace;
        m.canApply = snap.canApply;
        m.busy = snap.busy;
        m.osVersion = snap.osVersion;
        m.toolkit = snap.toolkit;
        m.daemonStatus = snap.daemonStatus;
        m.configDir = snap.configDir;
        m.dataDir = snap.dataDir;
        m.executablePath = snap.executablePath;
        m.logFilePath = snap.logFilePath;
        m.logsDir = snap.logsDir;
        m.feedbackMessage = bindings.getFeedbackText !is null ? bindings.getFeedbackText() : "";
        return m;
    }

    /// Render the requested individual card from the standardized Updates & Diagnostics trio
    /// so per-subpage search filters can isolate Version & Updates, Debug Information, or Logs.
    private Widget buildUpdatesCardById(string cardId) @trusted
    {
        UpdatesDiagnosticsSnapshot snap;
        auto m = makeUpdatesModel(snap);

        auto cleanVer = (m.currentVersion.length && (m.currentVersion[0] == 'v' || m.currentVersion[0] == 'V'))
            ? m.currentVersion[1 .. $] : m.currentVersion;
        auto effBuild = m.buildId.length ? m.buildId : cleanVer;
        auto effChannel = m.installChannel.length ? m.installChannel : "direct";
        auto effPolicy = m.updatePolicy.length ? m.updatePolicy : "auto";

        if (cardId == "settings.updates")
        {
            const updW = contentWidth() - 48f;
            Widget[] badgeRow = [
                Badge("v" ~ cleanVer, BadgeVariant.accent),
                Badge("build " ~ effBuild, BadgeVariant.secondary),
                Badge(effChannel, BadgeVariant.outline),
            ];
            Widget updHeader = updW >= 500f
                ? SectionHeader("Version & Updates", HStack(badgeRow).spacing(6).alignItems(AlignItems.Center))
                : VStack(
                    SectionHeader("Version & Updates"),
                    HStack(badgeRow).spacing(6).alignItems(AlignItems.Center)
                ).spacing(6).width(Length.percent(100)).alignItems(AlignItems.Start);
            Widget[] kids = [
                updHeader,
                Label(m.statusMessage.length ? m.statusMessage : "Click Check for updates to query the release feed.",
                    LabelStyle.secondary).wrap(true).width(Length.percent(100)),
            ];
            if (m.managedCommand.length)
                kids ~= Label("Upgrade command: " ~ m.managedCommand, LabelStyle.caption);

            if (m.cascadeTrace.length)
            {
                string joined;
                foreach (i, step; m.cascadeTrace)
                    joined ~= (i ? " -> " : "") ~ step;
                kids ~= Label("Sources: " ~ joined, LabelStyle.caption).wrap(true).width(Length.percent(100));
            }
            if (m.updateStatus == "error" && m.lastKnownGoodRepoUrl.length)
            {
                kids ~= Alert("Autoupdate failed",
                    "Could not update automatically. Download manually from: " ~ m.lastKnownGoodRepoUrl,
                    AlertVariant.warning);
            }

            Widget[] btns = [
                StyledButton(m.busy ? "Checking…" : "Check for updates", ButtonVariant.accent, () @trusted {
                    if (bindings.onCheckForUpdates !is null) bindings.onCheckForUpdates();
                }, m.busy || bindings.onCheckForUpdates is null),
            ];
            const(char)[][] btnLabels = [m.busy ? "Checking…" : "Check for updates"];
            if (m.canApply && bindings.onInstallUpdate !is null)
            {
                const lbl = m.busy ? "Installing…" : "Install update & restart";
                btns ~= StyledButton(lbl,
                    ButtonVariant.secondary, () @trusted {
                        bindings.onInstallUpdate();
                    }, m.busy);
                btnLabels ~= lbl;
            }
            if (m.releaseNotesUrl.length && bindings.onOpenReleaseNotes !is null)
            {
                btns ~= StyledButton("View release", ButtonVariant.plain, () @trusted {
                    bindings.onOpenReleaseNotes();
                });
                btnLabels ~= "View release";
            }
            else if (m.updateStatus == "error" && m.lastKnownGoodRepoUrl.length && bindings.onOpenUrl !is null)
            {
                auto repoUrl = m.lastKnownGoodRepoUrl;
                btns ~= StyledButton("Open repository", ButtonVariant.bordered, () @trusted {
                    bindings.onOpenUrl(repoUrl);
                });
                btnLabels ~= "Open repository";
            }
            kids ~= ButtonWrap(btns, btnLabels, 0f);
            kids ~= SwitchControl(autoCheckState, "Check automatically on startup");
            return settingAnchor(deepLink, "settings.updates",
                settingAnchor(deepLink, "updates.vibrato", Card(kids)));
        }

        if (cardId == "settings.debug")
        {
            Widget[] kids = [
                SectionHeader("Debug Information"),
                kvRow("OS / Arch", m.osVersion),
                kvRow("Toolkit", m.toolkit.length ? m.toolkit : "dui / dew"),
                kvRow("Channel / Policy", effChannel ~ " / " ~ effPolicy),
                kvRow("Companion Daemon", m.daemonStatus.length ? m.daemonStatus : "standalone"),
                kvRow("Config Dir", m.configDir),
            ];
            if (m.executablePath.length)
                kids ~= kvRow("Executable", m.executablePath);
            Widget[] btns = [
                StyledButton("Copy debug info", ButtonVariant.secondary, () @trusted {
                    if (bindings.onCopyDebugInfo !is null) bindings.onCopyDebugInfo();
                }, bindings.onCopyDebugInfo is null),
            ];
            const(char)[][] btnLabels = ["Copy debug info"];
            if (bindings.onExportDebugDump !is null)
            {
                btns ~= StyledButton("Export debug dump…", ButtonVariant.bordered, () @trusted {
                    bindings.onExportDebugDump();
                });
                btnLabels ~= "Export debug dump…";
            }
            kids ~= ButtonWrap(btns, btnLabels, 0f);
            if (m.feedbackMessage.length)
                kids ~= Alert("Diagnostics", m.feedbackMessage, AlertVariant.info);
            return settingAnchor(deepLink, "settings.debug", Card(kids));
        }

        // settings.logs
        Widget[] kids = [
            SectionHeader("Application Logs"),
            kvRow("Active Log File", m.logFilePath),
            kvRow("Logs Folder", m.logsDir),
            ButtonWrap(
                [
                    StyledButton("Open log file", ButtonVariant.bordered, () @trusted {
                        if (bindings.onOpenLogFile !is null) bindings.onOpenLogFile();
                    }, bindings.onOpenLogFile is null),
                    StyledButton("Open logs folder", ButtonVariant.bordered, () @trusted {
                        if (bindings.onOpenLogsFolder !is null) bindings.onOpenLogsFolder();
                    }, bindings.onOpenLogsFolder is null),
                    StyledButton("Report issue…", ButtonVariant.plain, () @trusted {
                        if (bindings.onSendFeedback !is null) bindings.onSendFeedback();
                    }, bindings.onSendFeedback is null),
                ],
                ["Open log file", "Open logs folder", "Report issue…"],
                0f
            ),
            SwitchControl(verboseLogsState, "Debug logging (verbose)"),
        ];
        return settingAnchor(deepLink, "settings.logs", Card(kids));
    }

    private Widget buildRenderingCard(float w) @trusted
    {
        RenderPolicy current = bindings.getRenderPolicy !is null ? bindings.getRenderPolicy() : RenderPolicy.init;
        return RenderingSettingsCard(current, (RenderPolicy next) @trusted {
            app.dew.renderPolicy = next;
            if (bindings.onSetRenderPolicy !is null)
                bindings.onSetRenderPolicy(next);
            requestRebuild();
        }, &deepLink, "settings.rendering", w);
    }

    private Widget buildWhatsNewCard(float w) @trusted
    {
        const showAfter = bindings.getShowWhatsNewAfterUpdate is null || bindings.getShowWhatsNewAfterUpdate();
        WhatsNewActions acts;
        acts.onOpenUrl = (string url) @safe {
            if (bindings.onOpenUrl !is null)
                bindings.onOpenUrl(url);
        };
        acts.onOpenSetting = (string target) @safe { open(target, null, false); };
        Widget[] sections = [
            StyledButton("Open What's new window", ButtonVariant.bordered, () @trusted {
                if (bindings.onShowWhatsNew !is null)
                    bindings.onShowWhatsNew();
            }),
            WhatsNewCards("DevHome", toWhatsNewReleases(devHomeChangelogReleases), acts),
            Card(
                Toggle("Show What's new after an update", showAfter, (bool on) @trusted {
                    if (bindings.onToggleShowWhatsNew !is null)
                        bindings.onToggleShowWhatsNew(on);
                })
            ),
        ];
        return settingAnchor(deepLink, "updates.whats_new",
            VStack(sections).spacing(12).width(Length.percent(100)).alignItems(AlignItems.Stretch));
    }

    private Widget buildUpdateFeedsDiagnosticsCard() @trusted
    {
        UpdatesDiagnosticsSnapshot snap;
        if (bindings.getEssentials !is null)
        {
            auto ess = bindings.getEssentials();
            if (ess !is null)
                snap = ess.snapshot();
        }
        auto feedBadge = snap.feedOverrideUrl.length
            ? Badge("Override active", BadgeVariant.accent)
            : Badge("Declarative config", BadgeVariant.outline);
        Widget feedHeader = (contentWidth() - 48f) >= 540f
            ? SectionHeader("Update Feed Configuration & Probe Log", feedBadge)
            : VStack(
                SectionHeader("Update Feed Configuration & Probe Log"),
                feedBadge
            ).spacing(6).width(Length.percent(100)).alignItems(AlignItems.Start);
        Widget[] kids = [
            feedHeader,
            kvRow("Config Source", snap.updateConfigSource.length ? snap.updateConfigSource : "(embedded fallback)"),
        ];
        if (snap.feedOverrideUrl.length)
            kids ~= kvRow("Feed Override", snap.feedOverrideUrl);
        if (snap.lastCheckedAt.length)
            kids ~= kvRow("Last Checked", snap.lastCheckedAt);
        if (snap.configuredFeeds.length)
        {
            kids ~= Label("Configured Feed Order", LabelStyle.headline);
            string feedText;
            foreach (i, f; snap.configuredFeeds)
                feedText ~= (i ? "\n" : "") ~ to!string(i + 1) ~ ". " ~ f;
            kids ~= CodeBlock(feedText, 12);
        }
        if (snap.probeLogSummary.length)
        {
            kids ~= Label("Last Probe Attempts", LabelStyle.headline);
            string probeText;
            foreach (i, p; snap.probeLogSummary)
                probeText ~= (i ? "\n" : "") ~ p;
            kids ~= CodeBlock(probeText, 16);
        }
        else
        {
            kids ~= Muted("No feed probes recorded yet in this session.");
        }
        return settingAnchor(deepLink, "updates.feeds", Card(kids));
    }

    private static Widget kvRow(string key, string val) @trusted
    {
        if (contentWidth() < 460f)
        {
            return VStack(
                Label(key ~ ":", LabelStyle.headline),
                Label(val.length ? val : "—", LabelStyle.secondary).wrap(true).width(Length.percent(100))
            ).spacing(2).width(Length.percent(100)).alignItems(AlignItems.Stretch);
        }
        return HStack(
            Label(key ~ ":", LabelStyle.headline).width(145),
            Label(val.length ? val : "—", LabelStyle.secondary).wrap(true).flexGrow(1)
        ).spacing(8).width(Length.percent(100)).alignItems(AlignItems.Start);
    }
}

unittest
{
    // 1. Multi-token case-insensitive matching
    auto fontMeta = SettingsEntryMeta("appearance.fonts", SettingsTopic.fonts,
        "Code & Terminal Fonts", "Select monospace typeface.", "cascadia jetbrains ligatures");
    assert(matchesSettingsQuery(fontMeta, ""));
    assert(matchesSettingsQuery(fontMeta, "mono font"));
    assert(matchesSettingsQuery(fontMeta, "CASCADIA"));
    assert(!matchesSettingsQuery(fontMeta, "mono winget"));

    // 2. Deep-link routing
    assert(topicForSettingId("workspace.code_root") == SettingsTopic.workspace);
    assert(topicForSettingId("appearance.theme") == SettingsTopic.appearance);
    assert(topicForSettingId("settings.rendering") == SettingsTopic.rendering);
    assert(topicForSettingId("appearance.fonts") == SettingsTopic.fonts);
    assert(topicForSettingId("terminal.shell") == SettingsTopic.terminal);
    assert(topicForSettingId("system.file_manager") == SettingsTopic.system);
    assert(topicForSettingId("updates.vibrato") == SettingsTopic.updates);
    assert(topicForSettingId("settings.logs") == SettingsTopic.updates);
    assert(topicForSettingId("updates.whats_new") == SettingsTopic.whatsNew);

    // 3. Global search across topics & per-subpage filtering
    auto globalUpdate = filterSettingsMeta("update", true, SettingsTopic.workspace, "");
    assert(globalUpdate.length >= 2);
    auto subZoom = filterSettingsMeta("", false, SettingsTopic.appearance, "zoom");
    assert(subZoom.length == 1 && subZoom[0].id == "appearance.theme");
    auto subLog = filterSettingsMeta("", false, SettingsTopic.updates, "verbose");
    assert(subLog.length == 1 && subLog[0].id == "settings.logs");
    auto subShell = filterSettingsMeta("", false, SettingsTopic.terminal, "shell");
    assert(subShell.length == 1 && subShell[0].id == "terminal.shell");

    // 4. Interactive controller renders all topics & fires Check for updates button
    import ui.host.headless : HeadlessHost;
    bool checked;
    SettingsWindowBindings b;
    b.getCodeRoot = () @trusted => `Z:\code`;
    b.getThemePref = () @trusted => "system";
    b.getUserZoom = () @trusted => 1.0f;
    b.getScrollbarStyle = () @trusted => "proximity";
    b.getUiFontFamily = () @trusted => "Google Sans";
    b.onCheckForUpdates = () @trusted { checked = true; };

    auto h = new HeadlessHost();
    h.width = 1040;
    h.height = 720;
    auto prevH = swapUiHost(h);
    scope (exit)
        setUiHost(prevH);
    setTextMeasure(&defaultTextMeasure);

    auto ctrl = new SettingsWindowController(b);
    ctrl.testForceRimlessChrome = true;
    static immutable int[2][2] viewports = [[1040, 720], [760, 520]];
    foreach (vp; viewports)
    {
        h.width = vp[0];
        h.height = vp[1];
        ctrl.app.dew.resize(vp[0], vp[1]);
        foreach (t; 0 .. settingsTopicCount)
        {
            ctrl.selectTopic(cast(SettingsTopic) t);
            ctrl.app.rebuild();
            fixIntrinsicSizes(ctrl.app.dew.ui.store, ctrl.app.dew.root);
            layoutTree(ctrl.app.dew.ui.store, ctrl.app.dew.root, vp[0], vp[1]);
            ctrl.app.frame(0);
            assert(ctrl.lastBuildError.length == 0);
            auto issues = auditLayout(ctrl.app.dew.ui.store, ctrl.app.dew.root, ctrl.app.dew.list);
            foreach (ref iss; issues)
            {
                assert(iss.kind != LayoutIssueKind.childOverflowParent,
                    format("Topic %d @ %dx%d childOverflowParent: %s (%s)", t, vp[0], vp[1], iss.text, iss.detail));
                assert(iss.kind != LayoutIssueKind.textOverflowBottom,
                    format("Topic %d @ %dx%d textOverflowBottom: %s (%s)", t, vp[0], vp[1], iss.text, iss.detail));
            }
        }
    }
    h.width = 1040;
    h.height = 720;
    ctrl.app.dew.resize(1040, 720);

    // Verify Check for updates button invokes callback in Updates & Diagnostics topic
    ctrl.selectTopic(SettingsTopic.updates);
    ctrl.app.rebuild();
    fixIntrinsicSizes(ctrl.app.dew.ui.store, ctrl.app.dew.root);
    layoutTree(ctrl.app.dew.ui.store, ctrl.app.dew.root, 1040, 720);
    ctrl.app.frame(0);
    bool clicked;
    foreach (ref n; ctrl.app.dew.ui.store.nodes)
    {
        if (n.kind == NodeKind.Button && n.text == "Check for updates")
        {
            clicked = ctrl.app.tap(n.x + n.w * 0.5f, n.y + n.h * 0.5f);
            break;
        }
    }
    assert(clicked && checked);

    // Verify hovering unselected left-panel topic row paints hoverBackground distinct from sidebarBackground
    {
        import std.math : abs;
        foreach (mode; [ThemeMode.light, ThemeMode.dark])
        {
            ctrl.app.theme.reset(mode);
            ctrl.selectTopic(SettingsTopic.workspace);
            ctrl.app.rebuild();
            fixIntrinsicSizes(ctrl.app.dew.ui.store, ctrl.app.dew.root);
            layoutTree(ctrl.app.dew.ui.store, ctrl.app.dew.root, 1040, 720);
            ctrl.app.frame(0);
            const cols = ctrl.app.theme.current.colors;
            const int dr = cast(int) abs(cast(int) cols.hoverBackground.r - cast(int) cols.sidebarBackground.r);
            const int dg = cast(int) abs(cast(int) cols.hoverBackground.g - cast(int) cols.sidebarBackground.g);
            const int db = cast(int) abs(cast(int) cols.hoverBackground.b - cast(int) cols.sidebarBackground.b);
            assert(dr >= 10 || dg >= 10 || db >= 10);

            NodeId topicId;
            foreach (i, ref n; ctrl.app.dew.ui.store.nodes)
            {
                if (n.focusKey == "settings:topic:1")
                {
                    topicId = NodeId(cast(uint) i);
                    break;
                }
            }
            assert(topicId.valid, "Missing settings:topic:1");
            const tn = ctrl.app.dew.ui.store[topicId];
            assert(tn.cursor == CursorShape.Pointer);
            ctrl.app.pointer(mouseMove(tn.x + tn.w * 0.5f, tn.y + tn.h * 0.5f));
            ctrl.app.frame(0);
            assert(ctrl.app.hoveredNode == topicId);
            bool sawHover = false;
            foreach (ref cmd; ctrl.app.dew.list.cmds)
                if (cmd.op == DrawOp.FillRoundedRect && cmd.color == cols.hoverBackground
                    && abs(cmd.x - tn.x) < 1f && abs(cmd.y - tn.y) < 1f)
                    sawHover = true;
            assert(sawHover);
            ctrl.app.clearHover();
            ctrl.app.frame(0);
            bool sawAfterClear = false;
            foreach (ref cmd; ctrl.app.dew.list.cmds)
                if (cmd.op == DrawOp.FillRoundedRect && cmd.color == cols.hoverBackground
                    && abs(cmd.x - tn.x) < 1f && abs(cmd.y - tn.y) < 1f)
                    sawAfterClear = true;
            assert(!sawAfterClear);
        }
    }

    // Verify smooth wheel scroll on Settings -> Workspace is not cancelled by idle tickExtraAnimations,
    // while an active deep-link highlight DOES trigger a rebuild when it expires.
    {
        import std.math : fabs;

        ctrl.selectTopic(SettingsTopic.workspace);
        h.width = 1040;
        h.height = 560;
        ctrl.app.dew.resize(1040, 560);
        ctrl.app.rebuild();
        fixIntrinsicSizes(ctrl.app.dew.ui.store, ctrl.app.dew.root);
        layoutTree(ctrl.app.dew.ui.store, ctrl.app.dew.root, 1040, 560);
        clampScrollAreas(ctrl.app.dew.ui.store);
        ctrl.app.markLayoutValid();
        ctrl.app.frame(0);

        const wsSvId = scrollAreaNodeId("settings-content");
        assert(wsSvId.valid);
        const wsMax = maxScrollYFor(ctrl.app.dew.ui.store, wsSvId);
        assert(wsMax > 40f);
        const expected = wsMax < 108f ? wsMax : 108f;
        ctrl.app.scrollbars.smoothWheelEnabled = true;
        ctrl.app.scrollbars.wheelStepPx = 108f;
        ctrl.app.scrollbars.smoothWheelDurationMs = 100f;
        const wsSv = ctrl.app.dew.ui.store[wsSvId];
        assert(ctrl.app.wheel(wheelEvent(wsSv.x + wsSv.w * 0.5f, wsSv.y + wsSv.h * 0.5f, 0f, -1.0f)));
        foreach (_; 0 .. 10)
        {
            ctrl.app.scrollbars.tickSmoothScroll(ctrl.app.dew.ui.store, 16f);
            assert(!ctrl.tickExtraAnimations(16f));
            assert(!ctrl.app.needsRebuild);
        }
        assert(fabs(ctrl.app.dew.ui.store[wsSvId].scrollY - expected) <= 1.0f);

        // Active deep-link expires and triggers exactly one rebuild transition
        ctrl.deepLink.jumpTo("workspace.code_root", null, 50f);
        assert(ctrl.tickExtraAnimations(20f));
        assert(!ctrl.app.needsRebuild);
        assert(!ctrl.tickExtraAnimations(40f));
        assert(ctrl.app.needsRebuild);

        // Ctrl+F and Ctrl+Shift+F focus global and subpage search fields respectively
        ctrl.app.rebuild();
        fixIntrinsicSizes(ctrl.app.dew.ui.store, ctrl.app.dew.root);
        layoutTree(ctrl.app.dew.ui.store, ctrl.app.dew.root, 1040, 560);
        ctrl.app.frame(0);
        KeyEvent evGlobal;
        evGlobal.key = "F";
        evGlobal.phase = KeyPhase.Down;
        evGlobal.ctrl = true;
        assert(ctrl.handleKey(evGlobal, false));
        assert(ctrl.app.dew.focused.valid
            && ctrl.app.dew.ui.store[ctrl.app.dew.focused].focusKey == "settings:global-search");

        KeyEvent evSub;
        evSub.key = "F";
        evSub.phase = KeyPhase.Down;
        evSub.ctrl = true;
        evSub.shift = true;
        assert(ctrl.handleKey(evSub, false));
        assert(ctrl.app.dew.focused.valid
            && ctrl.app.dew.ui.store[ctrl.app.dew.focused].focusKey == "settings:subpage-search");
    }
}
