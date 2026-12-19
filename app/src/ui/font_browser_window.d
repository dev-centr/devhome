/**
 * Separate Font Browser & Comparison window for DevCentr Vibrato.
 *
 * Uses a distinct Win32 window class (`DevCentrVibratoFontBrowserWindow`) with
 * `postQuitOnDestroy = false` so closing it never terminates Vibrato, isolates
 * scroll/layout state via its own `KitState`, and stays synced to main window
 * theme, zoom, render policy, and active `selectedRepoPath`.
 */
module ui.font_browser_window;

import dui;
import dui.icons_lucide;
import modules.appearance.font_preview : FontPreviewPanel;
import std.path : baseName;
import ui.context;
import ui.icons;
import ui.kit;

version (Windows)
    import ui.host.win32;

struct FontBrowserBindings
{
    string dataRoot;
    bool delegate() @trusted getIsDark;
    void delegate(bool dark) @trusted onToggleTheme;
    float delegate() @trusted getUserZoom;
    RenderPolicy delegate() @trusted getRenderPolicy;
    string delegate() @trusted getSelectedProjectPath;
    void delegate(string face) @trusted onUiFontChanged;
}

class FontBrowserWindowController
{
    DuiApp app;
    FontBrowserBindings bindings;
    FontPreviewPanel panel;
    string lastBuildError;
    bool testForceRimlessChrome;

    version (Windows)
        Win32Host host;

    this(FontBrowserBindings bindings) @trusted
    {
        this.bindings = bindings;
        panel = new FontPreviewPanel(bindings.dataRoot);
        panel.getSelectedProjectPath = bindings.getSelectedProjectPath;
        panel.onUiFontChanged = bindings.onUiFontChanged;

        app.bind(panel.sampleText);
        app.bind(panel.previewSize);
        if (bindings.getIsDark !is null)
            app.theme.reset(bindings.getIsDark() ? ThemeMode.dark : ThemeMode.light);
        if (bindings.getRenderPolicy !is null)
            app.dew.renderPolicy = bindings.getRenderPolicy();
        if (bindings.getUserZoom !is null)
            app.dew.setUserZoom(bindings.getUserZoom());
        app.init((ref UiBuilder ui) @trusted => buildRoot(ui));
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

    void syncZoom(float zoom) @trusted
    {
        app.dew.setUserZoom(zoom);
        requestRebuild();
    }

    void syncRenderPolicy(RenderPolicy p) @trusted
    {
        app.dew.renderPolicy = p;
        requestRebuild();
    }

    void syncSelectedProject() @trusted
    {
        requestRebuild();
    }

    void requestRebuild() @trusted nothrow
    {
        try
        {
            app.requestRebuild();
            version (Windows)
                if (host !is null && host.hwnd !is null)
                    host.invalidate();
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
            if (host !is null && host.hwnd !is null)
                host.closeWindow();
        }
    }

    void open(void* ownerHwnd = null, bool createNative = true) @trusted
    {
        if (bindings.getIsDark !is null)
            app.theme.reset(bindings.getIsDark() ? ThemeMode.dark : ThemeMode.light);
        if (bindings.getRenderPolicy !is null)
            app.dew.renderPolicy = bindings.getRenderPolicy();
        if (bindings.getUserZoom !is null)
            app.dew.setUserZoom(bindings.getUserZoom());
        if (!createNative)
            return;

        version (Windows)
        {
            import core.sys.windows.windows : HWND;

            if (host !is null && host.hwnd !is null)
            {
                host.restoreAndFocus();
                requestRebuild();
                return;
            }
            host = new Win32Host(&app);
            host.postQuitOnDestroy = false;
            host.minLogicalWidth = 820;
            host.minLogicalHeight = 560;
            host.onClosed = () @trusted {
                host = null;
            };
            host.onKeyPre = (KeyEvent ev) @trusted {
                if (ev.phase == KeyPhase.Down && ev.key == "Escape")
                {
                    if (panel.guideFontFace.length)
                    {
                        panel.guideFontFace = "";
                        panel.guideProjectPath = "";
                        requestRebuild();
                        return true;
                    }
                    close();
                    return true;
                }
                return false;
            };
            if (host.create("DevCentr Vibrato — Font Browser", 1040, 760, WindowChromeMode.rimless,
                    "DevCentrVibratoFontBrowserWindow", cast(HWND) ownerHwnd, true))
            {
                if (bindings.getIsDark !is null)
                    host.themeChanged(bindings.getIsDark());
                host.show();
            }
            else
            {
                host = null;
            }
        }
    }

    Widget buildRoot(ref UiBuilder ui) @trusted
    {
        try
        {
            const vw = uiViewportWidth();
            beginKitBuild(app.theme.current, vw > 200f ? (vw - 2f * pagePaddingPx) : 200f);
            auto body = ScrollArea_("font-browser",
                VStack(panel.build()).padding(pagePaddingPx).spacing(12)
                    .width(Length.percent(100)).alignItems(AlignItems.Stretch),
                true);
            lastBuildError = null;
            return VStack(buildTitleBar(), Separator(), body)
                .width(Length.percent(100)).height(Length.percent(100)).alignItems(AlignItems.Stretch);
        }
        catch (Throwable e)
        {
            lastBuildError = e.msg;
            beginKitBuild(app.theme.current, 600f);
            return VStack(
                Label("Font Browser hit an error while drawing.", LabelStyle.title2),
                Muted(e.msg)
            ).padding(20).spacing(10).width(Length.percent(100)).height(Length.percent(100));
        }
    }

    private Widget buildTitleBar() @trusted
    {
        const proj = panel.activeProjectPath();
        Widget[] leftKids = [
            VectorIcon(lucideType(), 16),
            Label("Font Browser", LabelStyle.title3),
            Badge("DevCentr Vibrato", BadgeVariant.outline),
        ];
        if (proj.length)
            leftKids ~= Badge("Project: " ~ baseName(proj), BadgeVariant.accent);

        Widget[] rightKids = [
            themedIconButton((bindings.getIsDark !is null && bindings.getIsDark()) ? ChromeIcon.sun : ChromeIcon.moon, () @trusted {
                if (bindings.onToggleTheme !is null && bindings.getIsDark !is null)
                    bindings.onToggleTheme(!bindings.getIsDark());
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
        return WindowTitleBar(mode, leftKids, rightKids, winActs, topBarHeightPx);
    }
}

unittest
{
    import std.format : format;
    import ui.host.headless : HeadlessHost;

    string activeProj;
    FontBrowserBindings b;
    b.dataRoot = ".";
    b.getIsDark = () @trusted => false;
    b.getUserZoom = () @trusted => 1.0f;
    b.getSelectedProjectPath = () @trusted => activeProj;

    auto h = new HeadlessHost();
    h.width = 1040;
    h.height = 760;
    auto prevH = swapUiHost(h);
    scope (exit)
        setUiHost(prevH);
    setTextMeasure(&defaultTextMeasure);

    auto ctrl = new FontBrowserWindowController(b);
    ctrl.testForceRimlessChrome = true;
    ctrl.app.dew.resize(1040, 760);

    // 1. No project selected -> Install to Project disabled
    ctrl.app.rebuild();
    fixIntrinsicSizes(ctrl.app.dew.ui.store, ctrl.app.dew.root);
    layoutTree(ctrl.app.dew.ui.store, ctrl.app.dew.root, 1040, 760);
    ctrl.app.frame(0);
    assert(ctrl.lastBuildError.length == 0);
    bool sawDisabledInstall;
    foreach (i, ref n; ctrl.app.dew.ui.store.nodes)
    {
        if (n.kind == NodeKind.Button && n.text == "Install to Project")
        {
            const hint = ctrl.app.paintHints.lookup(NodeId(cast(uint) i));
            if (hint.disabled)
                sawDisabledInstall = true;
        }
    }
    assert(sawDisabledInstall);

    // 2. Project selected -> Install to Project enabled + guide renders cleanly
    activeProj = `Z:\code\github.com\dev-centr\vibrato`;
    ctrl.panel.guideFontFace = "JetBrains Mono";
    ctrl.panel.guideProjectPath = activeProj;
    ctrl.app.rebuild();
    fixIntrinsicSizes(ctrl.app.dew.ui.store, ctrl.app.dew.root);
    layoutTree(ctrl.app.dew.ui.store, ctrl.app.dew.root, 1040, 760);
    ctrl.app.frame(0);
    assert(ctrl.lastBuildError.length == 0);
    bool sawEnabledInstall;
    foreach (i, ref n; ctrl.app.dew.ui.store.nodes)
    {
        if (n.kind == NodeKind.Button && n.text == "Install to Project")
        {
            const hint = ctrl.app.paintHints.lookup(NodeId(cast(uint) i));
            if (!hint.disabled)
                sawEnabledInstall = true;
        }
    }
    assert(sawEnabledInstall);
    auto issues = auditLayout(ctrl.app.dew.ui.store, ctrl.app.dew.root, ctrl.app.dew.list);
    foreach (ref iss; issues)
    {
        assert(iss.kind != LayoutIssueKind.childOverflowParent,
            format("FontBrowser childOverflowParent: %s (%s)", iss.text, iss.detail));
        assert(iss.kind != LayoutIssueKind.textOverflowBottom,
            format("FontBrowser textOverflowBottom: %s (%s)", iss.text, iss.detail));
    }
}
