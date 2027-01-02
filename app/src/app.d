/**
 * DevCentr desktop shell (dui/dew).
 *
 * Startup is split so the window appears immediately: heavy work (definition
 * sync, tool probes, repo scans) runs on background threads after the window
 * is shown, and every failure is logged to ~/.dev-center/logs/dev-center.log.
 */
module app;

import deep_link_protocol : ensureDeepLinkProtocolRegistered;

import tgc.gcobj;
import app_essentials;
import dew.background : Background, BackgroundLayer;
import dui;
import devcentr.ui : AppThemeOverride, devCentrTealAccent, LaunchOverlayState, LaunchOverlayWidget, loadSplashManifestForExe,
    PreloadBroker, signalAppReadyFromArgs, ThemeSelectorCard, ThemeSelectorOptions,
    ThemeSyncClient, ThemeSyncMode, warmBinaryCacheAsync;
import dui.engine_defaults : defaultDuiEngineDefaultsPath, loadAndApplyDuiEngineDefaults;
import dui.display.placeholder;
import dui.layout.scroll : ScrollbarStyle;
import dui.updates_diagnostics;
import dui.whats_new : toWhatsNewReleases, WhatsNewActions;
import dui.window.whats_new_window : showWhatsNewWindow;
import modules.infra.changelog_data : devHomeChangelogReleases;
import uniconfig.core.app_registry : AppConfigEntry, registerAppConfig;
import uniconfig.core.watcher : ConfigFileWatcher;

import ui.context;
import ui.icons;
import ui.kit;
import ui.modal;
import ui.settings_window;

import modules.template_installer.installer;
import modules.template_installer.project_manager;
import modules.repo_tools.registry;
import modules.repo_tools.git_diff_stats;
import modules.repo_tools.repo_browser;
import modules.repo_tools.git_gui_dialog : showGitGuiSelectorDialog;
import modules.repo_tools.hallmark_toolbar : createRepoToolbar;
import modules.repo_tools.repo_terminal_widget : RepoTerminalWidget;
import modules.project_recognizer.recognizer;
import modules.project_recognizer.profiles_dir;
import modules.system_overview.tool_manager;
import modules.system_overview.widgets : ToolStatusDashboard;
import modules.workflow_templates_store.browser;
import modules.workflow_templates_store.store;
import modules.infra.discovery : discoverInfra, InfraDiscoveryMode, InfraDiscoverySummary;
import modules.infra.logging : initDevCenterLogging, logInfo, logWarning, logError, currentLogPath;
import modules.infra.ui : InfraDiscoveryPanel, openUrlInBrowser;
import modules.infra.self_update;
import modules.infra.os_open : launchDetached;
import modules.infra.projects_launch : launchProjectsApp;
import modules.infra.suite_launch;
import dui.icons_lucide : lucideDownload, lucideSettings;
import modules.infra.console_attach : attachParentConsoleIfAny;
import modules.infra.ui_probe : VibratoProbeBridge, VibratoProbeHost, uiRemoteControlEnabled, uiTestProbeEnabled;
import modules.toolchain_advisor.ui : ToolchainAdvisorPanel;
import modules.toolchain_advisor.cache : ToolchainAdvisorCache;
import modules.toolchain_advisor.settings : loadAdvisorSettings, saveAdvisorSettings;
import modules.toolchain_advisor.settings_dialog : showAdvisorSettingsDialog;
import modules.wsl_manager.ui : WslManagerPanel;
import modules.wsl_manager.guide_loader : loadDistroGuideFromKdl, bundledGuideKdlPath;
import modules.ecosystems.loader : loadEcosystemFromKdl, bundledLanguageKdlPath;
import modules.ecosystems.ui : EcosystemManagerPanel, controlPlaneAdvisory;
import modules.ecosystems.model : defaultTcpDocsUrl, EcosystemDefinition;
import modules.cli_tools.ui : CliToolsCatalogPanel;
import modules.cli_tools.cache : CliToolsCatalogCache;
import modules.cli_tools.settings : loadCliToolsSettings, CliToolsSettings;
import modules.cli_tools.catalog : loadCliToolsCatalogFromJson;
import modules.cli_tools.context : detectHostContext, contextLabel;
import modules.cli_tools.model : CliToolsCatalog;
import modules.helpers.panel : HelpersStatusPanel;
import modules.helpers.tripwire : warnIfDamagedHelperBlocksAction;
import modules.appearance.settings;
import modules.appearance.fonts;
import modules.appearance.font_install;
import modules.appearance.font_preview : FontPreviewPanel;
import modules.appearance.font_rpc_bridge : DetectedFontBlock, detectFontBlocksInRepo,
    FontRpcBridgeCallbacks, FontRpcBridgeServer;
import modules.uniconfig.launch : openUniConfigHome;
import ui.font_browser_window : FontBrowserBindings, FontBrowserWindowController;
import modules.scripting.lab : ScriptingLabPanel;
import modules.storage.model : formatBytes, StorageFinding, StorageSeverity, StorageThresholds, VolumeUsage;
import modules.storage.ui : StorageMonitorPanel;
import modules.storage.volume : probeVolumeUsage, storageSeverityBadge;
import modules.dependency_graph.view : DependencyStatusPanel;
import modules.infra.pkgpublish_notify : loadPkgPublishLiveStatus, pkgPublishBannerHeadline,
    PkgPublishLiveNotification, pkgPublishTileBadge, shouldShowPkgPublishBanner, triggerPkgPublishNextDetached;
import modules.cli.agent_cli : isVibratoCliCommand, runVibratoCli;
import modules.appearance.settings_dialog : showAppearanceSettingsDialog;
import modules.feedback.dialog : showFeedbackModal;
import modules.content_create.ui : showCreateContentMenu;
import modules.content_create.model : CreateContentOptions;
import modules.content_create.launch : LaunchArgs, parseLaunchArgs, runSpecializedMode, specializedModeTitle;
import modules.vcs.vcs_profiles : loadProfilesJson, getProviderForHost, hasOrgProfileSupport, orgProfilePublicUrl,
    orgProfileMemberUrl, orgProfilePublicRepoUrl, orgProfilePrivateRepoUrl, VCSProviderProfile;

import std.json : JSONValue;
import std.math : abs, cos, sin, PI;
import std.path;
import std.file;
import std.conv;
import std.format : format;
import std.process : environment, Pid, wait;
import std.algorithm : clamp, endsWith, canFind, min;
import std.array : empty, array;
import std.string : toLower, strip;

version (Windows)
    import ui.host.win32;

/// Nested top-level sidebar sections (calm 6-area model).
enum Page : size_t
{
    home,
    browse,
    tools,
    environments,
    storage,
    dependencies,
}

immutable string[] pageLabels = [
    "Home", "Project Browser", "Tools", "Environments", "Storage", "Dependencies",
];

/// Background job state for a lazily loaded page section.
enum Load : ubyte
{
    idle,
    loading,
    ready,
    failed,
}

enum NavNodeKind : ubyte
{
    page,
    repo,
    settings,
}

struct DevHomeNavNode
{
    NavNodeKind kind = NavNodeKind.page;
    Page page = Page.home;
    string payload; /// Full repository path when `kind == NavNodeKind.repo`.
}

class DevCenterApp
{
    DuiApp app;
    version (Windows) Win32Host host;
    bool standalone; /// specialized create modes: quit when the last modal closes

    TemplateInstaller installer;
    ProjectWorkspaceManager projectManager;
    ToolManager toolManager;
    ToolchainAdvisorCache toolchainCache;
    CliToolsCatalogCache cliToolsCache;
    CliToolsSettings cliToolsSettings;
    CliToolsCatalog cliToolsCatalog;
    string cliToolsFallbackJsonPath;
    string dataRootPath;
    string toolchainFallbackPath;
    RepoToolsRegistry repoTools;
    ArchitectureModel currentModel;
    string codeRoot;
    JSONValue vcsProfiles;

    string lastBuildError; /// message of the last failed root build (self-test)

    // Navigation / theme / deep-link
    size_t page = Page.home;
    bool sidebarCollapsed;
    size_t envTab;
    string[string] suiteExePaths;
    bool suiteProbedAsync;
    TreeNavigator!DevHomeNavNode nav;
    DeepLinkController deepLink;
    bool darkOverride;      /// user toggled away from the OS theme
    bool isDark;
    bool pendingWhatsNew;
    AppearanceSettings uiSettings;
    string themePref = "system";
    ThemeSyncClient themeSync;
    LaunchOverlayState launchOverlay;
    PreloadBroker preloadBroker;

    // Settings window state (same-process docked-under-breadcrumb or detached top-level window)
    SettingsWindowController settingsWin;
    bool settingsDocked = false;
    FontBrowserWindowController fontBrowserWin;
    bool settingsFontsChecked;
    bool[string] settingsFontInstalled;
    bool settingsScriptbook;
    string settingsInstallHint = "";
    string settingsExplorerStatus = "Status: checking…";
    bool settingsFontInstalling;
    string settingsFeedback;
    bool appIconApplying;
    string appIconPendingId;
    string appIconStatusKind;    /// "" | "working" | "success" | "warning" | "error"
    string appIconStatusTitle;
    string appIconStatusMessage;
    FontPreviewPanel fontPreviewPanel;
    ScriptingLabPanel scriptingLab;
    string _cachedCliContextId = "windows";
    bool _inNav;

    // Startup + update state (single source of truth: `essentials`)
    string startupError;
    Load toolsLoad, advisorLoad, reposLoad, workflowsLoad, infraLoad, projectLoad;
    string toolsError, advisorError, reposError, workflowsError, infraError;
    bool installed;
    AppEssentials essentials;
    bool updateBannerDismissed;
    float helpBtnX, helpBtnY, helpBtnW = 72f, helpBtnH = 28f;
    ContextMenuItem[] helpMenuCache;

    // Browse projects
    RepoNode[] allRepos;
    DiffStats[string] diffStats;
    State!string repoQuery;
    string selectedRepoPath;
    string selectedHost;
    string selectedOwner;
    size_t repoTab;
    RepoTerminalWidget terminal;
    string terminalRepo;

    // Pages
    ToolStatusDashboard toolDashboard;
    CliToolsCatalogPanel cliCatalogPanel;
    size_t toolsTab;
    ToolchainAdvisorPanel advisorPanel;
    WslManagerPanel wslPanel;
    EcosystemManagerPanel flutterPanel;
    EcosystemDefinition flutterDef;
    HelpersStatusPanel helpersPanel;
    size_t helpersAttention;
    StorageMonitorPanel storagePanel;
    size_t storageAttention;
    StorageSeverity storageWorstSeverity = StorageSeverity.ok;
    bool storageBannerDismissed;
    DependencyStatusPanel depsPanel;
    size_t depsAttention;
    string pendingDepsDeepLink;
    PkgPublishLiveNotification pkgPublishStatus;
    bool pkgPublishBannerDismissed;
    VolumeUsage startupVolume;
    WorkflowTemplateRef[] workflowTemplateList;
    size_t selectedWorkflow = size_t.max;
    InfraDiscoveryPanel infraPanel;
    string pendingOpenPath;
    bool pendingOpenHelpers;
    string pendingHelperId;
    VibratoProbeHost probeHost;
    ConfigFileWatcher configWatcher;
    FontRpcBridgeServer fontRpcServer;

    this()
    {
        dataRootPath = buildPath(getHomeDir(), ".dev-center");
        installer = new TemplateInstaller(buildPath(dataRootPath, "templates"));
        toolManager = new ToolManager(true);
        repoTools = new RepoToolsRegistry(dataRootPath);
        auto advisorSettings = loadAdvisorSettings(dataRootPath);
        toolchainCache = new ToolchainAdvisorCache(buildPath(dataRootPath, "toolchain-advisor"),
            advisorSettings.definitionsRepoUrl);
        toolchainFallbackPath = ToolchainAdvisorPanel.bundledFallbackKdlPath();
        cliToolsSettings = loadCliToolsSettings(dataRootPath);
        cliToolsCache = new CliToolsCatalogCache(buildPath(dataRootPath, "equivalence-rules-cli"),
            cliToolsSettings.definitionsRepoUrl);
        cliToolsFallbackJsonPath = CliToolsCatalogPanel.bundledFallbackJsonPath();

        uiSettings = loadAppearanceSettings(dataRootPath);
        themePref = uiSettings.themePreference.length ? uiSettings.themePreference : "system";
        if (uiSettings.codeRoot.length)
            codeRoot = uiSettings.codeRoot;
        else
        {
            string drive = environment.get("CODE_ROOT");
            if (drive is null || drive.length == 0)
            {
                version (Windows)
                    codeRoot = "Z:\\code";
                else
                    codeRoot = buildPath(getHomeDir(), "code");
            }
            else
                codeRoot = drive;
        }
        app.dew.setUserZoom(uiSettings.uiZoom);
        applyScrollbarStyle();

        string projectRoot = getcwd();
        string profilesDir = findProjectMapStacksDir();
        ViewOptions recogOpts;
        recogOpts.cacheRoot = buildPath(".dev-center", "cache", "recognizer");
        recogOpts.includeInactiveFiles = true;
        recogOpts.includeStacks = true;
        recogOpts.includeRoles = false;
        ProjectRecognizer recognizer;
        if (profilesDir.length && exists(profilesDir))
            recognizer = ProjectRecognizer.fromProfilesDir(profilesDir, recogOpts);
        else
            recognizer = new ProjectRecognizer([RecognitionRule("Generic", "General project", "", [], [], [], [], [])], recogOpts);
        projectManager = new ProjectWorkspaceManager(projectRoot, recognizer);

        try
            vcsProfiles = loadProfilesJson(buildPath(projectRoot, "src", "modules", "vcs", "profiles.json5"));
        catch (Exception e)
            logWarning("VCS profiles not loaded: " ~ e.msg);
        installed = runningFromInstallDir();
        initEssentials();
        probeSuiteAppsFast();
        startupVolume = probeVolumeUsage(codeRoot, currentStorageThresholds());
        storageWorstSeverity = startupVolume.severity;
        initThemeSync();
        registerRebuildBroadcaster(() @trusted nothrow {
            rebuildAllWindows();
        });
        logInfo("DevCenterApp constructed (no network or probes yet).");
    }

    private void initThemeSync() @trusted
    {
        if (themeSync !is null)
            return;
        AppThemeOverride defOv;
        defOv.appId = "devhome";
        defOv.followGlobal = true;
        defOv.chroma = devCentrTealAccent(true);
        themeSync = new ThemeSyncClient("devhome", defOv,
            (ThemeTokens nextTokens, bool dark, long) @trusted {
                isDark = dark;
                const float lerpMs = app.anims.reducedMotion ? 0f : themeSync.lerpDurationMs;
                app.theme.setTokens(nextTokens, dark ? ThemeMode.dark : ThemeMode.light, lerpMs);
                app.dew.windowBackground = app.theme.current.colors.windowBackground;
                themePref = themeSync.store.global.mode == ThemeSyncMode.system ? "system"
                    : (themeSync.store.global.mode == ThemeSyncMode.dark ? "dark" : "light");
                version (Windows)
                    if (host !is null)
                    {
                        host.themeChanged(dark);
                        host.syncWindowBackground(app.theme.current.colors.windowBackground);
                        host.startAnimTimer();
                        host.invalidate();
                    }
                if (settingsWin !is null)
                    settingsWin.syncThemeTokens(nextTokens, dark);
                if (fontBrowserWin !is null)
                    fontBrowserWin.syncTheme(dark, false);
                rebuildAllWindows();
            });
    }

    private bool _inRebuildAll = false;

    private void rebuildAllWindows() @trusted nothrow
    {
        if (_inRebuildAll)
            return;
        _inRebuildAll = true;
        scope (exit) _inRebuildAll = false;
        try
        {
            if (uiHost() !is null)
                uiHost().requestRebuild();
            version (Windows)
                if (host !is null && host.hwnd !is null)
                    host.requestRebuild();
            if (settingsWin !is null)
                settingsWin.requestRebuild();
            if (fontBrowserWin !is null)
                fontBrowserWin.requestRebuild();
        }
        catch (Exception)
        {
        }
    }

    private void initEssentials() @trusted
    {
        if (essentials !is null)
            return;
        auto binfo = buildVibratoBuildInfo(dataRootPath);
        essentials = new AppEssentials(binfo, false);
        essentials.setAutoCheck(uiSettings.autoCheckUpdates);
        essentials.daemonStatusProvider = () @trusted {
            auto suite = updaterDaemonStatusText();
            auto local = installed ? "installed / helpersd-ready" : "portable / standalone";
            return suite ~ " · " ~ local;
        };
        essentials.onStateChanged = () @trusted {
            version (Windows)
            {
                if (host !is null && host.hwnd !is null)
                {
                    host.post(() @trusted { rebuildAllWindows(); });
                    return;
                }
            }
            uiPost(() @trusted { rebuildAllWindows(); });
        };
        // NSIS/Inno installers stop any sibling helpersd.exe under $INSTDIR cleanly
        // (with wait, file-handle polling, and rename-aside); avoid blocking on taskkill pipes.
        essentials.onRequestQuit = () @trusted {
            version (Windows)
            {
                import core.sys.windows.windows : PostMessageW, WM_CLOSE;
                if (settingsWin !is null)
                    settingsWin.close();
                if (host !is null && host.hwnd !is null)
                    PostMessageW(host.hwnd, WM_CLOSE, 0, 0);
            }
        };
    }

    // ------------------------------------------------------------------
    // Startup
    // ------------------------------------------------------------------

    /// Kick off background work once the window is visible.
    void startBackgroundWork()
    {
        probeSuiteAppsAsync();
        reloadCliToolsCatalogAsync(false);
        syncAdvisorAsync(false, false);
        ensureSuiteUpdater();
        if (uiSettings.autoCheckUpdates)
            checkForUpdatesAsync(false);
        helpersPanel = new HelpersStatusPanel((size_t n) { helpersAttention = n; uiRebuild(); });
        helpersPanel.refresh();
        ensureStoragePanel();
        if (pendingOpenHelpers)
        {
            toolsTab = 3;
            showPage(Page.tools);
            if (pendingHelperId.length)
                helpersPanel.focusHelper(pendingHelperId);
        }
        else if (pendingDepsDeepLink.length)
        {
            ensureDepsPanel();
            depsPanel.handleDeepLink(pendingDepsDeepLink);
            pendingDepsDeepLink = "";
            showPage(Page.dependencies);
        }
        else if (pendingOpenPath.length)
        {
            selectedRepoPath = pendingOpenPath;
            showPage(Page.browse);
        }
        // In-app What's new changelog: seed fresh installs silently; open once after an upgrade.
        if (!uiSettings.lastSeenChangelogVersion.length)
        {
            uiSettings.lastSeenChangelogVersion = vibratoVersion;
            saveAppearanceSettings(dataRootPath, uiSettings);
        }
        else if (uiSettings.lastSeenChangelogVersion != vibratoVersion && uiSettings.showWhatsNewAfterUpdate)
        {
            uiSettings.lastSeenChangelogVersion = vibratoVersion;
            saveAppearanceSettings(dataRootPath, uiSettings);
            pendingWhatsNew = true;
        }
    }

    private void probeSuiteAppsFast() @trusted
    {
        string[string] found;
        foreach (ref spec; devCentrSuiteApps)
        {
            const p = findSuiteAppExe(spec, codeRoot, false);
            if (p.length)
                found[spec.toolId] = p;
        }
        suiteExePaths = found;
        pkgPublishStatus = loadPkgPublishLiveStatus();
    }

    void probeSuiteAppsAsync() @trusted
    {
        const root = codeRoot;
        string[string] found;
        runAsync("suite-apps-probe", () @trusted {
            foreach (ref spec; devCentrSuiteApps)
            {
                const p = findSuiteAppExe(spec, root, true);
                if (p.length)
                    found[spec.toolId] = p;
            }
        }, (string err) @trusted {
            if (!err.length)
                suiteExePaths = found;
            suiteProbedAsync = true;
            uiRebuild();
        });
    }

    private void launchOrHandleSuiteApp(const SuiteAppSpec spec) @trusted
    {
        if (spec.toolId == "devcentr-uniconfig")
        {
            openUniConfigHome();
            return;
        }
        if (spec.toolId == "devcentr-font-browser")
        {
            openFontBrowserWindow();
            return;
        }
        const exe = findSuiteAppExe(spec, codeRoot);
        if (!exe.length)
        {
            if (spec.toolId == "devcentr-projects")
            {
                openProjectsApp();
                return;
            }
            uiMessage(spec.title, "Could not launch " ~ spec.title ~ ". Try installing it from Tools → DevCentr Suite.");
            return;
        }
        try
        {
            string[] extra = spec.launchArgs.dup;
            if (spec.toolId == "devcentr-projects" && selectedRepoPath.length)
                extra ~= ["--project", selectedRepoPath];
            auto manifest = loadSplashManifestForExe(exe, spec.title);
            auto tok = preloadBroker.launchWithReadySignal(spec.toolId, exe, extra);
            launchOverlay.begin(manifest, suiteAppIcon(spec.toolId), tok);
            version (Windows)
                if (host !is null)
                    host.startAnimTimer();
            uiRebuild();
        }
        catch (Exception ex)
        {
            logWarning("Failed to launch " ~ spec.title ~ ": " ~ ex.msg);
            if (!launchSuiteApp(spec, codeRoot))
                uiMessage(spec.title, "Could not launch " ~ spec.title ~ ". Try installing it from Tools → DevCentr Suite.");
        }
    }

    private void installSuiteApp(const SuiteAppSpec spec) @trusted
    {
        if (cliCatalogPanel is null)
        {
            if (cliToolsCatalog.tools.length == 0)
            {
                try
                {
                    cliToolsCatalog = loadCliToolsCatalogFromJson(cliToolsFallbackJsonPath);
                    _cachedCliContextId = detectHostContext(cliToolsCatalog, cliToolsSettings.preferImmutable);
                }
                catch (Exception e)
                {
                    uiMessage("Install " ~ spec.title, "Could not load tool catalog: " ~ e.msg);
                    return;
                }
            }
            cliCatalogPanel = new CliToolsCatalogPanel(cliToolsCatalog, _cachedCliContextId,
                cliToolsSettings.preferImmutable, dataRootPath, () @trusted {
                    probeSuiteAppsAsync();
                    reloadCliToolsCatalogAsync(false);
                });
        }
        import modules.cli_tools.install_modal : InstallProcessModal;
        import modules.cli_tools.model : CliToolEntry, CliToolInstallMethod;
        CliToolEntry entry;
        CliToolInstallMethod method;
        if (!cliCatalogPanel.lookupInstallPreview(spec.toolId, entry, method))
        {
            toolsTab = 2;
            showPage(Page.tools);
            uiMessage("Install " ~ spec.title, spec.title ~ " was not found in the active catalog. Try refreshing the catalog under Tools.");
            return;
        }
        auto m = new InstallProcessModal(
            entry,
            spec.title,
            suiteAppIcon(spec.toolId),
            _cachedCliContextId,
            cliToolsSettings.preferImmutable,
            dataRootPath,
            () @trusted {
                probeSuiteAppsAsync();
                reloadCliToolsCatalogAsync(false);
            }
        );
        pushModal(m);
    }

    void applyScrollbarStyle() @trusted
    {
        import ui.page_scroll : registerPageScrollController;

        registerPageScrollController(&app.scrollbars);
        app.scrollbars.style = uiSettings.scrollbarStyle == "macos"
            ? ScrollbarStyle.macOsOverlay : ScrollbarStyle.proximityExpand;
    }

    void reloadCliToolsCatalogAsync(bool forceSync)
    {
        if (toolsLoad == Load.loading)
            return;
        toolsLoad = Load.loading;
        CliToolsCatalog cat;
        string detectedCtx = _cachedCliContextId;
        const preferImm = cliToolsSettings.preferImmutable;
        auto mgr = new ToolManager(true);
        runAsync("cli-tools-catalog", () {
            cliToolsCache.updateCache(forceSync);
            string jsonPath = cliToolsCache.resolveCatalogJsonPath(cliToolsFallbackJsonPath);
            cat = loadCliToolsCatalogFromJson(jsonPath);
            detectedCtx = detectHostContext(cat, preferImm);
            mgr.refresh(&cat);
        }, (string err) {
            if (err.length)
            {
                toolsLoad = Load.failed;
                toolsError = err;
                uiRebuild();
                return;
            }
            cliToolsCatalog = cat;
            _cachedCliContextId = detectedCtx;
            toolManager = mgr;
            toolDashboard = null;
            cliCatalogPanel = null;
            toolsLoad = Load.ready;
            probeSuiteAppsAsync();
            uiRebuild();
        });
    }

    void syncAdvisorAsync(bool forceful, bool reportFailure)
    {
        if (advisorLoad == Load.loading)
            return;
        advisorLoad = Load.loading;
        auto cache = toolchainCache;
        bool ok;
        typeof(ToolchainAdvisorPanel.loadCatalog("", "")) catalog;
        runAsync("advisor-definitions", () {
            ok = cache.updateCache(forceful);
            string kdlPath = cache.resolveCatalogKdlPath(toolchainFallbackPath);
            string jsonPath = cache.resolveCatalogJsonPath(ToolchainAdvisorPanel.bundledFallbackJsonPath());
            catalog = ToolchainAdvisorPanel.loadCatalog(kdlPath, jsonPath);
            catalog = ToolchainAdvisorPanel.mergeMissingFromBundled(catalog, ToolchainAdvisorPanel.loadBundledCatalog());
        }, (string err) {
            if (err.length)
            {
                advisorLoad = Load.failed;
                advisorError = err;
                return;
            }
            advisorPanel = new ToolchainAdvisorPanel(catalog);
            advisorLoad = Load.ready;
            if (!ok && reportFailure)
                uiMessage("Stack Advisor",
                    "Could not sync definitions from Git. Using bundled fallback. Check network and git.");
        });
    }

    void checkForUpdatesAsync(bool manual) @trusted
    {
        initEssentials();
        if (essentials.snapshot().busy)
            return;
        runAsync("vibrato-update-check", () @trusted {
            essentials.checkForUpdates();
        }, (string err) @trusted {
            auto s = essentials.snapshot();
            if (s.updateStatus == "update_available" || s.updateStatus == "managed_externally"
                || s.updateStatus == "error")
                updateBannerDismissed = false;
            if (manual)
            {
                if (s.updateStatus == "error")
                    uiMessage("Check for Updates", s.statusMessage.length ? s.statusMessage : err);
                else if (s.updateStatus == "up_to_date")
                    uiMessage("Check for Updates", "DevHome v" ~ s.currentVersion ~ " is the latest release.");
                else if (s.updateStatus == "update_available" || s.updateStatus == "managed_externally")
                    promptAndApplyUpdate();
            }
            rebuildAllWindows();
        });
        if (manual)
            runAsync("template-cache", () { installer.updateCache(true); });
    }

    void promptAndApplyUpdate() @trusted
    {
        initEssentials();
        auto snap = essentials.snapshot();
        if (snap.updateStatus == "disabled_by_policy")
        {
            uiMessage("Updates disabled", snap.statusMessage);
            return;
        }
        if (snap.updateStatus == "managed_externally")
        {
            if (snap.managedCommand.length && uiConfirm("Update available",
                    "DevHome v" ~ snap.latestVersion ~ " is available (running v"
                    ~ snap.currentVersion ~ ").\n\nManaged by " ~ snap.installChannel
                    ~ ". Run upgrade command now?\n" ~ snap.managedCommand))
            {
                if (snap.installChannel == "winget")
                    launchDetached(["winget", "upgrade", "-e", "--id", essentials.info.wingetId, "--disable-interactivity"]);
                else if (snap.releaseNotesUrl.length)
                    openUrlInBrowser(snap.releaseNotesUrl);
            }
            return;
        }
        if (!snap.canApply)
        {
            if (snap.releaseNotesUrl.length && uiConfirm("Update available",
                    "DevHome v" ~ snap.latestVersion ~ " is available. Open the release page?"))
                openUrlInBrowser(snap.releaseNotesUrl);
            return;
        }
        if (!uiConfirm("Update available",
                "DevHome v" ~ snap.latestVersion ~ " is available (running v"
                ~ snap.currentVersion ~ ").\n\nDownload, verify SHA-256, and run the installer now?\nDevHome will quit so the installer can replace its files."))
            return;
        installUpdateAsync();
    }

    void installUpdateAsync() @trusted
    {
        initEssentials();
        runAsync("vibrato-update-install", () @trusted {
            essentials.installUpdate();
        }, (string err) @trusted {
            auto snap = essentials.snapshot();
            if (snap.updateStatus == "error")
                uiMessage("Update failed", snap.statusMessage.length ? snap.statusMessage : err);
            rebuildAllWindows();
        });
    }

    void showAboutDialog() @trusted
    {
        initEssentials();
        auto snap = essentials.snapshot();
        string body = "DevHome v" ~ snap.currentVersion
            ~ "\nChannel: " ~ snap.installChannel
            ~ "\nPolicy: " ~ snap.updatePolicy
            ~ "\nUpdate status: " ~ snap.statusMessage
            ~ "\nConfig: " ~ (snap.updateConfigSource.length ? snap.updateConfigSource : "(embedded)")
            ~ "\n\nDocs: https://docs.devcentr.org"
            ~ "\nReleases: " ~ releasesPageUrl
            ~ "\nLog: " ~ snap.logFilePath;
        uiMessage("About DevHome", body);
    }

    void openHelp()
    {
        openUrlInBrowser("https://docs.devcentr.org");
    }

    ContextMenuItem[] helpMenuItems() @trusted
    {
        return [
            ContextMenuItem("Documentation", lucideBookOpen(), "", () @trusted { openHelp(); }),
            ContextMenuItem("What's new", lucideSparkles(), "", () @trusted { presentWhatsNewWindow(); }),
            ContextMenuItem("About DevHome", lucideInfo(), "", () @trusted { showAboutDialog(); }),
            ContextMenuItem.divider(),
            ContextMenuItem("Feedback", &iconFeedback, "Ctrl+Shift+B", () @trusted { reportIssue(); }),
        ];
    }

    void wireHelpOverlay() @trusted
    {
        app.buildOverlay = (ref UiBuilder ui, float w, float h) @trusted {
            if (app.overlays.activeId == "help-menu")
            {
                return buildContextMenu(helpMenuCache, () @trusted {
                    app.overlays.close();
                    uiRebuild();
                });
            }
            return Container().width(0).height(0);
        };
    }

    void openHelpMenu() @trusted
    {
        if (app.overlays.isOpen() && app.overlays.activeId == "help-menu")
        {
            app.overlays.close();
            uiRebuild();
            return;
        }
        helpMenuCache = helpMenuItems();
        float menuW, menuH;
        measureContextMenuSize(helpMenuCache, menuW, menuH);
        float ax = helpBtnX, ay = helpBtnY, aw = helpBtnW, ah = helpBtnH;
        if (aw < 8f || ah < 8f)
        {
            ax = uiViewportWidth() - 96f;
            ay = 8f;
            aw = 80f;
            ah = 28f;
        }
        app.overlays.openMenuBelowAnchor("help-menu", ax, ay, aw, ah, menuW, menuH);
        uiRebuild();
    }

    void openLogFolder()
    {
        import modules.infra.logging : currentLogPath;
        import modules.infra.os_open : openPath;
        import std.path : dirName;

        auto p = currentLogPath();
        if (p.length)
            openPath(dirName(p));
        else
            uiMessage("Logs", "No log file yet.");
    }

    void reportIssue()
    {
        showFeedbackModal(dataRootPath, page < pageLabels.length ? pageLabels[page] : "Unknown");
    }

    void initNavigation()
    {
        nav.initRoot(DevHomeNavNode(NavNodeKind.page, Page.home), "Home");
        nav.attachPath(app, &applyNavPath);
    }

    private void applyNavPath(const(TreeNavigator!DevHomeNavNode.Segment)[] path) @trusted
    {
        if (_inNav || !path.length)
            return;
        const leaf = path[$ - 1].node;
        final switch (leaf.kind)
        {
        case NavNodeKind.page:
            settingsDocked = false;
            if (leaf.page == Page.browse)
                selectedRepoPath = "";
            openPageInternal(leaf.page, false);
            break;
        case NavNodeKind.repo:
            settingsDocked = false;
            selectedRepoPath = leaf.payload;
            foreach (r; allRepos)
            {
                if (r.fullPath == selectedRepoPath)
                {
                    selectedHost = r.host;
                    selectedOwner = r.owner;
                    break;
                }
            }
            if (fontBrowserWin !is null)
                fontBrowserWin.syncSelectedProject();
            if (page == Page.browse)
                uiRebuild();
            else
                openPageInternal(Page.browse, false);
            break;
        case NavNodeKind.settings:
            ensureSettingsController();
            settingsDocked = true;
            settingsWin.isDetached = false;
            uiRebuild();
            break;
        }
    }

    private void syncNavToCurrentPage() @trusted
    {
        const target = cast(Page) page;
        const homeSeg = TreeNavigator!DevHomeNavNode.Segment(DevHomeNavNode(NavNodeKind.page, Page.home), "Home");
        if (target == Page.home)
            nav.selectBranch(homeSeg.node, homeSeg.label);
        else if (target == Page.browse && selectedRepoPath.length)
        {
            const browseSeg = TreeNavigator!DevHomeNavNode.Segment(
                DevHomeNavNode(NavNodeKind.page, Page.browse), pageLabels[Page.browse]);
            const repoSeg = TreeNavigator!DevHomeNavNode.Segment(
                DevHomeNavNode(NavNodeKind.repo, Page.browse, selectedRepoPath), baseName(selectedRepoPath));
            nav.setPath([homeSeg, browseSeg, repoSeg]);
        }
        else
            nav.selectBranch(DevHomeNavNode(NavNodeKind.page, target),
                target < pageLabels.length ? pageLabels[target] : "Page");
    }

    private void navigateToRepo(string fullPath) @trusted
    {
        const homeSeg = TreeNavigator!DevHomeNavNode.Segment(DevHomeNavNode(NavNodeKind.page, Page.home), "Home");
        const browseSeg = TreeNavigator!DevHomeNavNode.Segment(
            DevHomeNavNode(NavNodeKind.page, Page.browse), pageLabels[Page.browse]);
        const repoSeg = TreeNavigator!DevHomeNavNode.Segment(
            DevHomeNavNode(NavNodeKind.repo, Page.browse, fullPath), baseName(fullPath));
        const cur = nav.currentNode();
        if (cur.kind == NavNodeKind.repo)
            nav.replaceLeaf(repoSeg.node, repoSeg.label);
        else if (cur.kind == NavNodeKind.page && cur.page == Page.browse)
            nav.push(repoSeg.node, repoSeg.label);
        else
            nav.setPath([homeSeg, browseSeg, repoSeg]);
    }

    void ensureSettingsController() @trusted
    {
        if (settingsWin is null)
            settingsWin = new SettingsWindowController(makeSettingsBindings());
    }

    void openSettingsWindow(string deepLinkId = null) @trusted
    {
        ensureSettingsController();
        if (deepLinkId.length)
            settingsWin.open(deepLinkId, null, false);
        if (settingsWin.isDetached && settingsWin.isOpen())
        {
            void* owner = null;
            version (Windows)
                if (host !is null)
                    owner = host.hwnd;
            settingsWin.open(deepLinkId, owner, true);
            return;
        }
        // Default: dock Settings right under DevHome's Breadcrumb!
        settingsDocked = true;
        settingsWin.isDetached = false;
        _inNav = true;
        scope (exit)
            _inNav = false;
        nav.selectBranch(DevHomeNavNode(NavNodeKind.settings, Page.home), "Settings");
        uiRebuild();
    }

    void detachSettingsToWindow() @trusted
    {
        ensureSettingsController();
        settingsDocked = false;
        settingsWin.isDetached = true;
        {
            _inNav = true;
            scope (exit)
                _inNav = false;
            syncNavToCurrentPage();
        }
        void* owner = null;
        version (Windows)
            if (host !is null)
                owner = host.hwnd;
        settingsWin.open(null, owner, true);
        uiRebuild();
    }

    string resolveAppIconIcoPath(string iconId) @trusted
    {
        const bool isLegacy = iconId == "legacy";
        const flatName = isLegacy ? "devhome-legacy.ico" : "devhome.ico";
        const rel = isLegacy
            ? buildPath("assets", "icons", "history", "devhome.ico")
            : buildPath("assets", "icons", "devhome.ico");
        string exeDir;
        try
            exeDir = dirName(thisExePath());
        catch (Exception)
            exeDir = "";
        string cwd;
        try
            cwd = getcwd();
        catch (Exception)
            cwd = "";
        string[] cands;
        if (exeDir.length)
        {
            cands ~= buildPath(exeDir, flatName);
            cands ~= buildPath(exeDir, rel);
        }
        if (cwd.length)
        {
            cands ~= buildPath(cwd, rel);
            cands ~= buildPath(cwd, "app", rel);
        }
        foreach (cand; cands)
        {
            if (exists(cand))
                return cand;
        }
        return "";
    }

    bool applyWindowIconsNow(string iconId, out string resolvedIco) @trusted
    {
        import dui.window.icon_apply : applyWindowIconFromIco;
        resolvedIco = resolveAppIconIcoPath(iconId);
        if (!resolvedIco.length)
            return false;
        version (Windows)
        {
            bool anyOk = false;
            if (host !is null && host.hwnd !is null)
                anyOk = applyWindowIconFromIco(host.hwnd, resolvedIco) || anyOk;
            if (settingsWin !is null && settingsWin.host !is null && settingsWin.host.hwnd !is null)
                anyOk = applyWindowIconFromIco(settingsWin.host.hwnd, resolvedIco) || anyOk;
            if (fontBrowserWin !is null && fontBrowserWin.host !is null && fontBrowserWin.host.hwnd !is null)
                anyOk = applyWindowIconFromIco(fontBrowserWin.host.hwnd, resolvedIco) || anyOk;
            return anyOk;
        }
        else
            return true;
    }

    void applySelectedAppIcon(string iconId) @trusted
    {
        import dui.window.icon_apply : ShortcutIconUpdateResult, updateAppShortcutIcons;

        if (appIconApplying)
            return;
        const string targetId = iconId == "legacy" ? "legacy" : "current";
        const string expectedFile = targetId == "legacy" ? "devhome-legacy.ico" : "devhome.ico";
        const string icoPath = resolveAppIconIcoPath(targetId);
        if (!icoPath.length)
        {
            appIconStatusKind = "error";
            appIconStatusTitle = "Icon file missing";
            appIconStatusMessage = "Could not find " ~ expectedFile ~ " next to DevHome.exe. Reinstall DevHome to restore bundled icon assets.";
            logWarning("App icon switch aborted: missing " ~ expectedFile);
            rebuildAllWindows();
            return;
        }

        uiSettings.appIconId = targetId;
        saveAppearanceSettings(dataRootPath, uiSettings);

        string appliedPath;
        const bool windowOk = applyWindowIconsNow(targetId, appliedPath);
        logInfo(format("Applied live window icon '%s' from %s (ok=%s)", targetId, icoPath, windowOk));

        appIconApplying = true;
        appIconPendingId = targetId;
        appIconStatusKind = "working";
        appIconStatusTitle = "Applying icon & refreshing Windows shortcuts…";
        appIconStatusMessage = "Titlebar and live taskbar icon updated immediately. Updating Start Menu, Desktop, and pinned shortcuts…";
        rebuildAllWindows();

        version (Windows)
        {
            ShortcutIconUpdateResult res;
            runAsync("apply-app-icon", () @trusted {
                res = updateAppShortcutIcons(
                    ["DevHome.lnk", "DevCentr.lnk", "DevCentr Home.lnk"],
                    icoPath, 0, "DevHome");
            }, (string err) @trusted {
                appIconApplying = false;
                appIconPendingId = null;
                if (err.length || res.error.length || !windowOk)
                {
                    appIconStatusKind = "warning";
                    appIconStatusTitle = windowOk
                        ? "Window icon updated with shortcut warning"
                        : "Icon update completed with warnings";
                    string detail = err.length ? err : (res.error.length ? res.error : "Live window icon call returned false.");
                    appIconStatusMessage = detail;
                    logWarning("App icon shortcut refresh warning: " ~ detail);
                }
                else
                {
                    import std.array : join;
                    string[] parts;
                    parts ~= "live titlebar, taskbar, and Alt+Tab icon";
                    if (res.startMenuUpdated > 0)
                        parts ~= format("%d Start Menu shortcut(s)", res.startMenuUpdated);
                    if (res.desktopUpdated > 0)
                        parts ~= format("%d Desktop shortcut(s)", res.desktopUpdated);
                    if (res.taskbarPinnedUpdated > 0)
                        parts ~= format("%d pinned taskbar shortcut(s)", res.taskbarPinnedUpdated);
                    if (res.uninstallIconUpdated)
                        parts ~= "Apps & Features icon";
                    appIconStatusKind = "success";
                    appIconStatusTitle = "App icon updated — no restart required";
                    string msg = "Updated " ~ parts.join(", ") ~ ".";
                    if (res.taskbarPinnedUpdated > 0)
                        msg ~= " Windows 11 may briefly cache pinned taskbar tiles until Explorer refreshes.";
                    appIconStatusMessage = msg;
                    logInfo("App icon update complete: " ~ msg);
                }
                rebuildAllWindows();
            });
        }
        else
        {
            appIconApplying = false;
            appIconPendingId = null;
            appIconStatusKind = "success";
            appIconStatusTitle = "App icon updated";
            appIconStatusMessage = "Saved preference '" ~ targetId ~ "'.";
            rebuildAllWindows();
        }
    }

    void ensureFontBrowserController() @trusted
    {
        if (fontBrowserWin is null)
        {
            FontBrowserBindings fb;
            fb.dataRoot = dataRootPath;
            fb.getIsDark = () @trusted => isDark;
            fb.onToggleTheme = (bool dark) @trusted {
                setThemePrefValue(dark ? "dark" : "light");
            };
            fb.getUserZoom = () @trusted => app.dew.userZoom;
            fb.getRenderPolicy = () @trusted => app.dew.renderPolicy;
            fb.getSelectedProjectPath = () @trusted => selectedRepoPath;
            fb.onUiFontChanged = (string face) @trusted {
                uiSettings.uiFontFamily = face;
                rebuildAllWindows();
            };
            fontBrowserWin = new FontBrowserWindowController(fb);
        }
    }

    void registerSelfInUniConfig() @trusted
    {
        try
        {
            const settingsPath = buildPath(dataRootPath, "ui-settings.json");
            string schemaPath;
            const exeDir = dirName(thisExePath());
            foreach (cand; [
                buildPath(exeDir, "schemas", "vibrato-settings.schema.json"),
                buildPath(getcwd(), "assets", "schemas", "vibrato-settings.schema.json"),
                buildPath(getcwd(), "app", "assets", "schemas", "vibrato-settings.schema.json"),
            ])
            {
                if (exists(cand))
                {
                    schemaPath = cand;
                    break;
                }
            }
            registerAppConfig(AppConfigEntry(
                "org.devcentr.devhome",
                "DevHome",
                "Workspace orchestration suite settings (ui-settings.json)",
                settingsPath,
                schemaPath,
                "json",
                "Developer Tools",
                "1",
            ));
            const duiPath = defaultDuiEngineDefaultsPath();
            if (duiPath.length)
            {
                registerAppConfig(AppConfigEntry(
                    "org.devcentr.dui-defaults",
                    "DUI Engine Defaults",
                    "Shared default scroll, bounce, and interaction behavior for all DUI apps",
                    duiPath,
                    "",
                    "kdl",
                    "Engine",
                    "1",
                ));
            }
        }
        catch (Exception ex)
        {
            logWarning("UniConfig app registration skipped: " ~ ex.msg);
        }
    }

    void startLiveWatchers() @trusted
    {
        if (configWatcher is null)
        {
            configWatcher = new ConfigFileWatcher((string changed) @trusted {
                version (Windows)
                {
                    if (host !is null && host.hwnd !is null)
                    {
                        host.post(() @trusted {
                            loadAndApplyDuiEngineDefaults(app);
                            auto fresh = loadAppearanceSettings(dataRootPath);
                            uiSettings = fresh;
                            applyScrollbarStyle();
                            if (settingsWin !is null)
                            {
                                loadAndApplyDuiEngineDefaults(settingsWin.app);
                                settingsWin.syncAppearanceFromApp();
                            }
                            if (fontBrowserWin !is null)
                                loadAndApplyDuiEngineDefaults(fontBrowserWin.app);
                            rebuildAllWindows();
                        });
                    }
                }
            });
            configWatcher.watchFile(defaultDuiEngineDefaultsPath());
            configWatcher.watchFile(buildPath(dataRootPath, "ui-settings.json"));
            configWatcher.start();
        }
        if (fontRpcServer is null)
        {
            try
            {
                FontRpcBridgeCallbacks cb;
                cb.getActiveRepoPath = () @trusted => selectedRepoPath;
                cb.getIsDark = () @trusted => isDark;
                cb.getUserZoom = () @trusted => app.dew.userZoom;
                cb.onApplyUiFont = (string face) @trusted {
                    version (Windows)
                    {
                        if (host !is null && host.hwnd !is null)
                        {
                            host.post(() @trusted {
                                uiSettings.uiFontFamily = face;
                                saveAppearanceSettings(dataRootPath, uiSettings);
                                rebuildAllWindows();
                            });
                        }
                    }
                };
                cb.onStatusMessage = (string msg) @trusted {
                    logInfo("FontBrowser IPC: " ~ msg);
                };
                fontRpcServer = new FontRpcBridgeServer(cb);
            }
            catch (Exception ex)
            {
                logWarning("FontBrowser IPC bridge failed to start: " ~ ex.msg);
            }
        }
    }

    void stopLiveWatchers() @trusted
    {
        if (configWatcher !is null)
        {
            configWatcher.stop();
            configWatcher = null;
        }
        if (fontRpcServer !is null)
        {
            fontRpcServer.stop();
            fontRpcServer = null;
        }
    }

    private string findStandaloneFontBrowserExe() @trusted
    {
        version (Windows)
        {
            const localApp = environment.get("LOCALAPPDATA", "");
            if (localApp.length)
            {
                const p = buildPath(localApp, "Programs", "FontBrowser", "FontBrowser.exe");
                if (exists(p))
                    return p;
            }
            enum devFallback = `Z:\code\github.com\dev-centr\font-browser\FontBrowser.exe`;
            if (exists(devFallback))
                return devFallback;
        }
        return "";
    }

    private bool launchStandaloneFontBrowser(string extraFile = "", uint extraLine = 0, string extraFont = "") @trusted
    {
        const exe = findStandaloneFontBrowserExe();
        if (!exe.length)
            return false;
        import std.process : Config, spawnProcess;
        string[] args = [exe];
        if (selectedRepoPath.length)
            args ~= "--project=" ~ selectedRepoPath;
        if (extraFile.length)
            args ~= "--file=" ~ extraFile;
        if (extraLine > 0)
            args ~= "--line=" ~ to!string(extraLine);
        if (extraFont.length)
            args ~= "--font=" ~ extraFont;
        try
        {
            spawnProcess(args, null, Config.suppressConsole | Config.detached);
            return true;
        }
        catch (Exception ex)
        {
            logWarning("Failed to launch standalone FontBrowser: " ~ ex.msg);
            return false;
        }
    }

    /// Launch the separate DevCentr Projects app (selecting the current repository when there is one).
    /// When it is not installed, fall back to the built-in project browser.
    void openProjectsApp() @trusted
    {
        string err;
        if (launchProjectsApp(codeRoot, selectedRepoPath, err))
        {
            logInfo("Launched DevCentr Projects");
            return;
        }
        logWarning(err ~ "; opening the built-in project browser instead.");
        showPage(Page.browse);
    }

    void openFontBrowserWindow() @trusted
    {
        if (launchStandaloneFontBrowser())
            return;
        ensureFontBrowserController();
        void* owner = null;
        version (Windows)
            if (host !is null)
                owner = host.hwnd;
        fontBrowserWin.open(owner);
    }

    void deepLinkToSetting(string settingId) @trusted
    {
        openSettingsWindow(settingId);
    }

    private void openNotesUrl(string url) @trusted { openUrlInBrowser(url); }

    void presentWhatsNewWindow() @trusted
    {
        pendingWhatsNew = false;
        WhatsNewActions acts;
        acts.onOpenUrl = (string url) @safe { openNotesUrl(url); };
        acts.onOpenSetting = (string target) @safe { deepLinkToSetting(target); };
        version (Windows)
            showWhatsNewWindow(host !is null ? cast(void*) host.hwnd : null, "DevHome", vibratoVersion,
                toWhatsNewReleases(devHomeChangelogReleases), acts, isDark);
    }

    void setAppZoom(float z)
    {
        uiSetZoom(z);
        uiSettings.uiZoom = uiZoom();
        saveAppearanceSettings(dataRootPath, uiSettings);
        if (settingsWin !is null)
            settingsWin.syncZoom(uiSettings.uiZoom);
        if (fontBrowserWin !is null)
            fontBrowserWin.syncZoom(uiSettings.uiZoom);
        rebuildAllWindows();
    }

    private void setThemePrefValue(string pref) @trusted
    {
        themePref = pref;
        const m = pref == "light" ? ThemeSyncMode.light
            : (pref == "dark" ? ThemeSyncMode.dark : ThemeSyncMode.system);
        darkOverride = (m != ThemeSyncMode.system);
        if (themeSync !is null)
            themeSync.publishGlobalChange(m);
        else if (pref == "system")
        {
            version (Windows)
                applyTheme(dui.theme.systemPrefersDark(), true);
        }
        else
            applyTheme(pref == "dark", true);
        uiSettings.themePreference = themePref;
        saveAppearanceSettings(dataRootPath, uiSettings);
    }

    private SettingsWindowBindings makeSettingsBindings() @trusted
    {
        import modules.infra.os_open : openPath;
        SettingsWindowBindings b;
        b.getEssentials = () @trusted { initEssentials(); return essentials; };
        b.getThemeSync = () @trusted { initThemeSync(); return themeSync; };
        b.getIsDark = () @trusted => isDark;
        b.getThemePref = () @trusted => themePref;
        b.getUserZoom = () @trusted => app.dew.userZoom;
        b.getCodeRoot = () @trusted => codeRoot;
        b.getUiFontFamily = () @trusted => normalizeUiFontFamily(uiSettings.uiFontFamily);
        b.getCodeFontFace = () @trusted => normalizeCodeFontFace(uiSettings.codeFontFace);
        b.getTerminalShell = () @trusted => normalizeTerminalShell(uiSettings.terminalShell);
        b.getScrollbarStyle = () @trusted => normalizeScrollbarStyle(uiSettings.scrollbarStyle);
        b.getCodeFontLigatures = () @trusted => uiSettings.codeFontLigatures;
        b.getEnvRefreshAutoRun = () @trusted => uiSettings.envRefreshAutoRun;
        b.getAutoCheckUpdates = () @trusted => uiSettings.autoCheckUpdates;
        b.getShowWhatsNewAfterUpdate = () @trusted => uiSettings.showWhatsNewAfterUpdate;
        b.getSettingsFilePath = () @trusted => buildPath(dataRootPath, "ui-settings.json");
        b.getVerboseLogs = () @trusted { initEssentials(); return essentials.snapshot().verboseLogging; };
        b.getFeedbackText = () @trusted => settingsFeedback;
        b.getFontsChecked = () @trusted => settingsFontsChecked;
        b.getFontInstalled = (string face) @trusted => settingsFontInstalled.get(face, false);
        b.getScriptbookAvailable = () @trusted => settingsScriptbook;
        b.getFontInstallHint = () @trusted => settingsInstallHint;
        b.getFontInstalling = () @trusted => settingsFontInstalling;
        b.getExplorerStatus = () @trusted => settingsExplorerStatus;
        b.getInstalled = () @trusted => installed;
        b.getAdvisorRepoUrl = () @trusted => toolchainCache !is null ? toolchainCache.remoteUrl : "";
        b.getCliToolsRepoUrl = () @trusted => cliToolsSettings.definitionsRepoUrl;
        b.getCliToolsPreferImmutable = () @trusted => cliToolsSettings.preferImmutable;
        b.getRenderPolicy = () @trusted {
            RenderPolicy rp;
            rp.fontSmoothing = parseFontSmoothingMode(uiSettings.fontSmoothing);
            rp.vectorSmoothing = parseVectorSmoothingMode(uiSettings.vectorSmoothing);
            return rp;
        };
        b.getStorageThresholds = () @trusted => currentStorageThresholds();
        b.getAppIconId = () @trusted => uiSettings.appIconId.length ? uiSettings.appIconId : "current";
        b.getAppIconApplying = () @trusted => appIconApplying;
        b.getAppIconPendingId = () @trusted => appIconPendingId;
        b.getAppIconStatusKind = () @trusted => appIconStatusKind;
        b.getAppIconStatusTitle = () @trusted => appIconStatusTitle;
        b.getAppIconStatusMessage = () @trusted => appIconStatusMessage;
        b.getAppIconIcoPath = () @trusted => resolveAppIconIcoPath(uiSettings.appIconId.length ? uiSettings.appIconId : "current");
        b.onSelectAppIcon = (string id) @trusted { applySelectedAppIcon(id); };
        b.onDockRequested = () @trusted {
            settingsDocked = true;
            {
                _inNav = true;
                scope (exit)
                    _inNav = false;
                nav.selectBranch(DevHomeNavNode(NavNodeKind.settings, Page.home), "Settings");
            }
            uiRebuild();
        };
        b.onDetachRequested = () @trusted { detachSettingsToWindow(); };
        b.onRequestHostRebuild = () @trusted {
            if (uiHost() !is null)
                uiHost().requestRebuild();
            version (Windows)
                if (host !is null && host.hwnd !is null)
                    host.requestRebuild();
        };

        b.onApplyCodeRoot = (string next) @trusted { applyCodeRootPath(next); };
        b.onResetCodeRoot = () @trusted {
            string envRoot = environment.get("CODE_ROOT");
            string defRoot = envRoot.length ? envRoot : `Z:\code`;
            uiSettings.codeRoot = "";
            saveAppearanceSettings(dataRootPath, uiSettings);
            if (exists(defRoot) && isDir(defRoot))
                applyCodeRootPath(defRoot);
            else
            {
                codeRoot = defRoot;
                if (settingsWin !is null)
                    settingsWin.codeRootField = defRoot;
                rebuildAllWindows();
            }
        };
        b.onSetThemePref = (string pref) @trusted { setThemePrefValue(pref); };
        b.onSetZoom = (float z) @trusted { setAppZoom(z); };
        b.onSetScrollbarStyle = (string style) @trusted {
            uiSettings.scrollbarStyle = normalizeScrollbarStyle(style);
            applyScrollbarStyle();
            saveAppearanceSettings(dataRootPath, uiSettings);
            rebuildAllWindows();
        };
        b.onSetRenderPolicy = (RenderPolicy next) @trusted {
            uiSettings.fontSmoothing = fontSmoothingString(next.fontSmoothing);
            uiSettings.vectorSmoothing = vectorSmoothingString(next.vectorSmoothing);
            app.dew.renderPolicy = next;
            if (fontBrowserWin !is null)
                fontBrowserWin.syncRenderPolicy(next);
            saveAppearanceSettings(dataRootPath, uiSettings);
            version (Windows)
                setGdiFontSmoothing(next.fontSmoothing);
            rebuildAllWindows();
        };
        b.onSaveCodeFont = (string face) @trusted {
            uiSettings.codeFontFace = face;
            saveAppearanceSettings(dataRootPath, uiSettings);
        };
        b.onToggleLigatures = (bool on) @trusted {
            uiSettings.codeFontLigatures = on;
            saveAppearanceSettings(dataRootPath, uiSettings);
            rebuildAllWindows();
        };
        b.onInstallFont = (string face) @trusted {
            auto res = launchFontInstall(face, dataRootPath);
            uiMessage(res.ok ? "Font Install" : "Install Unavailable", res.message);
            if (res.ok && res.pid !is Pid.init)
            {
                settingsFontInstalling = true;
                auto pid = res.pid;
                runAsync("settings-font-install", () { wait(pid); }, (string err) {
                    settingsFontInstalling = false;
                    probeSettingsAsync();
                });
            }
        };
        b.onOpenFontLab = () @trusted {
            openFontBrowserWindow();
        };
        b.onOpenAppearanceModal = () @trusted {
            showAppearanceSettingsDialog(dataRootPath, (AppearanceSettings s) {
                uiSettings = s;
                applyScrollbarStyle();
                probeSettingsAsync();
                rebuildAllWindows();
            });
            version (Windows)
                if (host !is null) host.restoreAndFocus();
        };
        b.onOpenAdvisorSources = () @trusted {
            showAdvisorSettingsDialog(dataRootPath, toolchainCache.remoteUrl, (string url) {
                toolchainCache = new ToolchainAdvisorCache(buildPath(dataRootPath, "toolchain-advisor"), url);
                syncAdvisorAsync(true, true);
                rebuildAllWindows();
            });
            version (Windows)
                if (host !is null) host.restoreAndFocus();
        };
        b.onTogglePreferImmutable = (bool on) @trusted {
            import modules.cli_tools.settings : saveCliToolsSettings;
            cliToolsSettings.preferImmutable = on;
            saveCliToolsSettings(dataRootPath, cliToolsSettings);
            reloadCliToolsCatalogAsync(false);
            rebuildAllWindows();
        };
        b.onSaveTerminalShell = (string shell) @trusted {
            uiSettings.terminalShell = shell;
            saveAppearanceSettings(dataRootPath, uiSettings);
        };
        b.onToggleEnvRefreshAutoRun = (bool on) @trusted {
            uiSettings.envRefreshAutoRun = on;
            saveAppearanceSettings(dataRootPath, uiSettings);
            rebuildAllWindows();
        };
        b.onInstallExplorerMenu = () @trusted {
            import modules.shell_integration.explorer_menu : installExplorerMenu;
            string msg;
            settingsExplorerStatus = "Installing…";
            runAsync("explorer-install", () { msg = installExplorerMenu(); }, (string err) {
                uiMessage("File-manager integration", err.length ? err : msg);
                probeSettingsAsync();
            });
        };
        b.onRemoveExplorerMenu = () @trusted {
            import modules.shell_integration.explorer_menu : uninstallExplorerMenu;
            string msg;
            settingsExplorerStatus = "Removing…";
            runAsync("explorer-remove", () { msg = uninstallExplorerMenu(); }, (string err) {
                uiMessage("File-manager integration", err.length ? err : msg);
                probeSettingsAsync();
            });
        };
        b.onInstallSelf = () @trusted { installSelfInteractive(); };
        b.onCheckForUpdates = () @trusted { checkForUpdatesAsync(false); };
        b.onInstallUpdate = () @trusted { installUpdateAsync(); };
        b.onOpenReleaseNotes = () @trusted {
            auto url = essentials.snapshot().releaseNotesUrl;
            openUrlInBrowser(url.length ? url : releasesPageUrl);
        };
        b.onCopyDebugInfo = () @trusted {
            initEssentials();
            const ok = essentials.copyDebugInfo();
            settingsFeedback = ok ? "Copied redacted debug information." : "Clipboard copy unavailable.";
            rebuildAllWindows();
        };
        b.onExportDebugDump = () @trusted {
            initEssentials();
            auto p = essentials.exportDebugDumpFile();
            settingsFeedback = "Exported debug dump to " ~ p;
            rebuildAllWindows();
        };
        b.onOpenLogFile = () @trusted { initEssentials(); essentials.openLogFile(); };
        b.onOpenLogsFolder = () @trusted { initEssentials(); essentials.openLogsFolder(); };
        b.onSendFeedback = () @trusted { reportIssue(); };
        b.onToggleAutoCheck = (bool on) @trusted {
            uiSettings.autoCheckUpdates = on;
            saveAppearanceSettings(dataRootPath, uiSettings);
            initEssentials();
            essentials.setAutoCheck(on);
        };
        b.onToggleShowWhatsNew = (bool on) @trusted {
            uiSettings.showWhatsNewAfterUpdate = on;
            saveAppearanceSettings(dataRootPath, uiSettings);
        };
        b.onToggleVerboseLogs = (bool on) @trusted {
            initEssentials();
            essentials.setVerboseLogging(on);
        };
        b.onProbeSettings = () @trusted { probeSettingsAsync(); };
        b.onToggleInspector = () @trusted { uiToggleInspector(); };
        b.onOpenUrl = (string url) @trusted { openUrlInBrowser(url); };
        b.onShowWhatsNew = () @trusted { presentWhatsNewWindow(); };
        b.onOpenPath = (string path) @trusted { openPath(path); };
        b.onSaveStorageThresholds = (StorageThresholds next) @trusted {
            uiSettings.storageWarningsEnabled = next.warningsEnabled;
            uiSettings.storageDriveWarnPercent = cast(int) next.driveWarnPercent;
            uiSettings.storageDriveCriticalPercent = cast(int) next.driveCriticalPercent;
            uiSettings.storageArtifactWarnSizeMb = cast(int) next.artifactWarnSizeMb;
            uiSettings.storageStaleWarnDays = cast(int) next.staleWarnDays;
            saveAppearanceSettings(dataRootPath, uiSettings);
            storageBannerDismissed = false;
            startupVolume = probeVolumeUsage(codeRoot, currentStorageThresholds());
            if (storagePanel !is null)
                storagePanel.refreshQuick();
            else
                storageWorstSeverity = startupVolume.severity;
            rebuildAllWindows();
        };
        b.onOpenStoragePage = () @trusted {
            showPage(Page.storage);
            rebuildAllWindows();
        };
        return b;
    }

    StorageThresholds currentStorageThresholds() const @safe pure nothrow
    {
        StorageThresholds t;
        t.warningsEnabled = uiSettings.storageWarningsEnabled;
        t.driveWarnPercent = cast(uint) (uiSettings.storageDriveWarnPercent >= 50 ? uiSettings.storageDriveWarnPercent : 85);
        t.driveCriticalPercent = cast(uint) (uiSettings.storageDriveCriticalPercent > t.driveWarnPercent ? uiSettings.storageDriveCriticalPercent : 95);
        t.artifactWarnSizeMb = cast(ulong) (uiSettings.storageArtifactWarnSizeMb >= 128 ? uiSettings.storageArtifactWarnSizeMb : 2048);
        t.staleWarnDays = cast(uint) (uiSettings.storageStaleWarnDays >= 1 ? uiSettings.storageStaleWarnDays : 14);
        return t;
    }

    void ensureDepsPanel() @trusted
    {
        if (depsPanel is null)
        {
            depsPanel = new DependencyStatusPanel(
                dataRootPath,
                () @trusted => codeRoot,
                (size_t n) @trusted {
                    depsAttention = n;
                    uiRebuild();
                }
            );
        }
    }

    void ensureStoragePanel() @trusted
    {
        if (storagePanel is null)
        {
            storagePanel = new StorageMonitorPanel(
                dataRootPath,
                () @trusted => codeRoot,
                () @trusted => currentStorageThresholds(),
                (size_t alerts, StorageSeverity worst) @trusted {
                    storageAttention = alerts;
                    storageWorstSeverity = worst;
                    startupVolume = storagePanel !is null ? storagePanel.liveVolume() : startupVolume;
                },
                () @trusted { openSettingsWindow("workspace.storage"); }
            );
        }
    }

    private string storageBannerSummary() const @trusted
    {
        if (startupVolume.valid && startupVolume.severity != StorageSeverity.ok)
        {
            string base = format("Drive %s is %.1f%% full (%s free)",
                startupVolume.volumeRoot, startupVolume.usedPercent, formatBytes(startupVolume.freeBytes));
            if (storageAttention > 0)
                base ~= format(" · %d stale cache alert(s)", storageAttention);
            return base;
        }
        return format("%d storage threshold alert(s) exceed your size + age limits", storageAttention);
    }

    void probeSettingsAsync()
    {
        static immutable string[] fontFaces = [
            CODE_FONT_CASCADIA_MONO, CODE_FONT_JETBRAINS_MONO, CODE_FONT_FIRA_CODE, CODE_FONT_IOSEVKA, CODE_FONT_MONASPACE,
        ];
        bool[string] inst;
        bool sb;
        string hint, status;
        size_t idx = 0;
        if (settingsWin !is null && settingsWin.fontIndex.value < fontFaces.length)
            idx = settingsWin.fontIndex.value;
        const f = fontFaces[idx];
        const root = dataRootPath;
        runAsync("settings-probe", () {
            foreach (x; fontFaces)
                inst[x] = isCodeFontInstalled(x);
            sb = scriptbookOnPath();
            hint = fontInstallAvailabilityHint(f, root);
            import modules.shell_integration.explorer_menu : explorerMenuStatusText;

            status = explorerMenuStatusText();
        }, (string err) {
            settingsFontInstalled = inst;
            settingsFontsChecked = true;
            settingsScriptbook = sb;
            settingsInstallHint = hint;
            settingsExplorerStatus = status;
            rebuildAllWindows();
        });
    }

    void installSelfInteractive()
    {
        const bundledSetup = findBundledInstaller();
        if (bundledSetup.length)
        {
            if (!uiConfirm("Install DevHome",
                    "Launch the bundled DevHome installer?\n\nInstaller:\n" ~ bundledSetup
                    ~ "\n\nYou can choose Current User (no admin required) or All Users (Program Files via UAC)."))
                return;
            launchDetached([bundledSetup], dirName(bundledSetup));
            uiCloseWindow();
            return;
        }
        if (!uiConfirm("Install DevHome", "Install DevHome for this user?\n\nFiles are copied to:\n"
                ~ installDir() ~ "\n\nand a Start Menu shortcut is added.\n\n"
                ~ "Note: No bundled setup executable was found alongside this binary. "
                ~ "Run scripts/package-windows.ps1 to bundle the full Ibex installer (with Current User / Program Files options)."))
            return;
        string err, exe;
        runAsync("install-self", () { exe = installSelf(err); }, (string e) {
            if (!exe.length)
            {
                uiMessage("Install DevHome", "Install failed: " ~ (err.length ? err : e));
                return;
            }
            installed = true;
            auto msg = "DevHome is installed at:\n" ~ exe;
            if (err.length)
                msg ~= "\n\nNote: " ~ err;
            if (uiConfirm("Install DevHome", msg ~ "\n\nLaunch the installed copy now?"))
                launchDetached([exe], dirName(exe));
        });
    }

    // ------------------------------------------------------------------
    // Navigation
    // ------------------------------------------------------------------

    void showPage(size_t index)
    {
        openPageInternal(cast(Page) index, true);
    }

    private void openPageInternal(Page target, bool updateNav)
    {
        if (_inNav)
            return;
        _inNav = true;
        scope (exit)
            _inNav = false;
        const index = cast(size_t) target;
        logInfo("Switching to page " ~ (index < pageLabels.length ? pageLabels[index] : to!string(index)));
        settingsDocked = false;
        page = index;
        if (updateNav)
            syncNavToCurrentPage();
        final switch (target)
        {
        case Page.home:
            probeSuiteAppsFast();
            break;
        case Page.browse:
            if (reposLoad == Load.idle)
                refreshReposAsync();
            if (repoTab == 1 && projectLoad == Load.idle)
                refreshProjectAsync();
            else if (repoTab == 3 && workflowsLoad == Load.idle)
                refreshWorkflowsAsync();
            else if (repoTab == 4 && infraLoad == Load.idle)
                refreshInfraAsync();
            break;
        case Page.tools:
            if (toolsLoad == Load.idle || toolsLoad == Load.failed)
                reloadCliToolsCatalogAsync(false);
            if (toolsTab == 3)
            {
                if (helpersPanel is null)
                    helpersPanel = new HelpersStatusPanel((size_t n) { helpersAttention = n; uiRebuild(); });
                else
                    helpersPanel.refresh();
                warnIfDamagedHelperBlocksAction("installing tools or technologies", ["explorer-path-fix"],
                    () { toolsTab = 3; showPage(Page.tools); });
            }
            break;
        case Page.environments:
            if (envTab == 0 && (advisorLoad == Load.idle || advisorLoad == Load.failed))
                syncAdvisorAsync(false, false);
            else if (envTab == 1)
            {
                if (wslPanel is null)
                    wslPanel = new WslManagerPanel(loadDistroGuideFromKdl(bundledGuideKdlPath()));
                wslPanel.refresh();
            }
            else if (envTab == 2)
                mountFlutterAsync();
            else if (envTab == 3)
            {
                if (fontPreviewPanel is null)
                    fontPreviewPanel = new FontPreviewPanel(dataRootPath);
                if (scriptingLab is null)
                    scriptingLab = new ScriptingLabPanel();
            }
            break;
        case Page.storage:
            ensureStoragePanel();
            storagePanel.refreshQuick();
            break;
        case Page.dependencies:
            ensureDepsPanel();
            break;
        }
        resetScroll("page");
        uiRebuild();
    }

    string flutterError;
    bool flutterLoading;

    void mountFlutterAsync()
    {
        if (flutterLoading || flutterPanel !is null)
            return;
        flutterLoading = true;
        EcosystemDefinition loadedDef;
        string loadedErr;
        runAsync("flutter-mount", () {
            try
                loadedDef = loadEcosystemFromKdl(bundledLanguageKdlPath("flutter"), "flutter");
            catch (Exception e)
                loadedErr = e.msg;
        }, (string asyncErr) {
            flutterLoading = false;
            if (asyncErr.length || loadedErr.length)
            {
                flutterPanel = null;
                flutterError = asyncErr.length ? asyncErr : loadedErr;
                logError("Flutter ecosystem definition failed to load: " ~ flutterError);
                return;
            }
            flutterDef = loadedDef;
            flutterPanel = new EcosystemManagerPanel(flutterDef, defaultTcpDocsUrl,
                "https://docs.devcentr.org/general-knowledge/latest/how-to/flutter-setup.html");
            flutterError = null;
        });
    }

    void mountFlutter()
    {
        try
        {
            flutterDef = loadEcosystemFromKdl(bundledLanguageKdlPath("flutter"), "flutter");
            flutterPanel = new EcosystemManagerPanel(flutterDef, defaultTcpDocsUrl,
                "https://docs.devcentr.org/general-knowledge/latest/how-to/flutter-setup.html");
            flutterError = null;
        }
        catch (Exception e)
        {
            flutterPanel = null;
            flutterError = e.msg;
            logError("Flutter ecosystem definition failed to load: " ~ e.msg);
        }
    }

    bool tickExtraAnimations(float dtMs) @trusted
    {
        const wasDl = deepLink.animating();
        const wasOv = launchOverlay.active;
        const keepDl = wasDl && deepLink.tick(dtMs);
        const keepOv = wasOv && launchOverlay.poll();
        if ((wasDl && !keepDl) || (wasOv && !keepOv))
            app.requestRebuild();
        return keepDl || keepOv;
    }

    void tick()
    {
        if (terminal !is null && page == Page.browse)
            terminal.tick();
        if (auto m = topModal())
            if (m.tick())
                uiRebuild();
    }

    // ------------------------------------------------------------------
    // Data refresh (background)
    // ------------------------------------------------------------------

    void refreshReposAsync()
    {
        reposLoad = Load.loading;
        RepoNode[] repos;
        DiffStats[string] stats;
        const root = codeRoot;
        runAsync("repo-scan", () {
            repos = scanCodeRoot(root);
            // Build the stats map in a variable local to this worker, then publish it.
            // Inserting into the outer stats (captured in the closure shared with the
            // UI-thread callback) from the worker stalled the scan.
            DiffStats[string] local;
            foreach (r; repos)
                local[r.fullPath] = computeDiffStats(r.fullPath);
            stats = local;
        }, (string err) {
            if (err.length)
            {
                reposLoad = Load.failed;
                reposError = err;
                return;
            }
            allRepos = repos;
            diffStats = stats;
            reposLoad = Load.ready;
        });
    }

    void refreshProjectAsync()
    {
        projectLoad = Load.loading;
        ArchitectureModel model;
        auto pm = projectManager;
        runAsync("project-analysis", () { model = pm.identifyStacks(); }, (string err) {
            projectLoad = err.length ? Load.failed : Load.ready;
            if (!err.length)
                currentModel = model;
        });
    }

    void refreshWorkflowsAsync()
    {
        workflowsLoad = Load.loading;
        WorkflowTemplateRef[] list;
        runAsync("workflow-templates", () { list = fetchTemplatesList(getWorkflowTemplatesStoreURL()); }, (string err) {
            if (err.length)
            {
                workflowsLoad = Load.failed;
                workflowsError = err;
                return;
            }
            workflowTemplateList = list;
            selectedWorkflow = size_t.max;
            workflowsLoad = Load.ready;
        });
    }

    void refreshInfraAsync()
    {
        infraLoad = Load.loading;
        InfraDiscoverySummary summary;
        string scopeRoot = getcwd();
        runAsync("infra-discovery", () {
            summary = discoverInfra(scopeRoot, InfraDiscoveryMode.IntegratedPerRepo, scopeRoot);
        }, (string err) {
            if (err.length)
            {
                infraLoad = Load.failed;
                infraError = err;
                return;
            }
            infraPanel = new InfraDiscoveryPanel(summary);
            infraLoad = Load.ready;
        });
    }

    // ------------------------------------------------------------------
    // Root build
    // ------------------------------------------------------------------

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
            logError("UI build failed: " ~ e.msg ~ "\n" ~ e.info.toString());
            beginKitBuild(app.theme.current, uiViewportWidth() - modalHorizontalInsetPx);
            return VStack(
                Label("DevHome hit an error while drawing this screen.", LabelStyle.title2),
                Muted(e.msg),
                Muted("Details are in " ~ currentLogPath()),
                Row(PrimaryBtn("Go to Overview", () @trusted { page = Page.home; uiRebuild(); }))
            ).spacing(12).padding(pagePaddingPx).width(Length.percent(100)).height(Length.percent(100));
        }
    }

    private Widget buildRootUnsafe()
    {
        const vw = uiViewportWidth();
        if (auto m = topModal())
        {
            beginKitBuild(app.theme.current, vw - modalHorizontalInsetPx);
            return buildModal(m);
        }
        if (launchOverlay.active)
        {
            beginKitBuild(app.theme.current, vw - modalHorizontalInsetPx);
            return LaunchOverlayWidget(launchOverlay, () @trusted {
                launchOverlay.dismiss();
                uiRebuild();
            });
        }
        if (standalone)
        {
            version (Windows)
                uiPost(() @trusted {
                    import core.sys.windows.windows : PostMessageW, WM_CLOSE;

                    PostMessageW(host.hwnd, WM_CLOSE, 0, 0);
                });
            beginKitBuild(app.theme.current, vw - modalHorizontalInsetPx);
            return VStack(Label("Closing…")).padding(pagePaddingPx).width(Length.percent(100)).height(Length.percent(100));
        }
        const effectiveSidebarW = currentSidebarWidth();
        // gContentWidth is the inner scroll column after chrome, sidebar, and page padding.
        beginKitBuild(app.theme.current, vw - effectiveSidebarW - chromeHorizontalInsetPx - 2f * pagePaddingPx);

        Widget[] main;
        {
            if (settingsDocked)
            {
                ensureSettingsController();
                Widget[] trailing = [
                    IconLabelButton(uniConfigIconPtr(), "Open in UniConfig", () @trusted {
                        settingsWin.openUniConfigForApp();
                    }, ButtonVariant.bordered).margin(0),
                    StyledButton("Detach", ButtonVariant.bordered, () @trusted {
                        detachSettingsToWindow();
                    }).margin(0),
                    ThemeToggleButton(isDark, () @trusted { toggleTheme(); }).margin(0),
                ];
                main ~= BreadcrumbBar(nav, null, trailing, 40f);
                main ~= Separator();
                main ~= settingsWin.buildEmbeddedContent(vw - effectiveSidebarW - chromeHorizontalInsetPx);
            }
            else
            {
                main ~= BreadcrumbBar(nav);
                main ~= Separator();
            }
        }
        import std.algorithm : max;
        Widget[] topBanners;
        const float contentPaneW = vw - effectiveSidebarW - 1f;
        const float bannerCardW = max(160f, contentPaneW - 2f * pagePaddingPx);
        const float bannerInnerW = max(120f, bannerCardW - 28f); // 14px left + 14px right
        float calcBannerActsW(const(char)[][] labels) @trusted
        {
            import std.algorithm : max;
            import std.math : ceil;
            float total = 0f;
            foreach (i, lbl; labels)
            {
                if (i > 0)
                    total += 6f;
                total += ceil(max(measureText(lbl, 13, false), measureText(lbl, 13, true))) + 40f;
            }
            return total;
        }
        if (!settingsDocked && startupError.length)
            topBanners ~= Alert("Startup problem", startupError, AlertVariant.destructive);
        auto snap = essentials !is null ? essentials.snapshot() : UpdatesDiagnosticsSnapshot.init;
        if (!settingsDocked && !updateBannerDismissed)
        {
            auto updModel = currentUpdateBannerModel(snap);
            auto updBanner = UpdateNotificationBanner(
                updModel,
                () @trusted {
                    if (snap.updateStatus == "error")
                        checkForUpdatesAsync(true);
                    else
                        promptAndApplyUpdate();
                },
                () @trusted {
                    openUrlInBrowser(
                        snap.releaseNotesUrl.length
                            ? snap.releaseNotesUrl
                            : (snap.lastKnownGoodRepoUrl.length ? snap.lastKnownGoodRepoUrl : releasesPageUrl)
                    );
                },
                () @trusted {
                    updateBannerDismissed = true;
                    uiRebuild();
                }
            );
            if (updBanner.id.valid)
                topBanners ~= updBanner;
        }
        if (!settingsDocked && uiSettings.storageWarningsEnabled && !storageBannerDismissed
            && (storageWorstSeverity != StorageSeverity.ok || storageAttention > 0))
        {
            const bannerMsg = storageBannerSummary();
            const isCrit = storageWorstSeverity == StorageSeverity.critical;
            const(char)[][] bLabels = ["Inspect & Clean…", "Thresholds…", "Dismiss"];
            Widget[] bActs = [
                PrimaryBtn("Inspect & Clean…", () @trusted { showPage(Page.storage); }).margin(0),
                Btn("Thresholds…", () @trusted { openSettingsWindow("workspace.storage"); }).margin(0),
                Btn("Dismiss", () @trusted { storageBannerDismissed = true; uiRebuild(); }, ButtonVariant.plain).margin(0),
            ];
            const float actsW = calcBannerActsW(bLabels);
            const float textW = bannerInnerW - actsW - 12f;
            Widget bannerInner;
            if (textW >= 280f)
            {
                bannerInner = HStack(
                    VStack(Para(bannerMsg, LabelStyle.headline, textW)).flexGrow(1).minWidth(0).alignItems(AlignItems.Stretch),
                    HStack(bActs).spacing(6).alignItems(AlignItems.Center)
                ).spacing(12).paddingXY(14, 8).alignItems(AlignItems.Center).width(Length.percent(100));
            }
            else
            {
                bannerInner = VStack(
                    Para(bannerMsg, LabelStyle.headline, bannerInnerW),
                    ButtonWrap(bActs, bLabels, bannerInnerW, 6f).margin(0)
                ).spacing(6).paddingXY(14, 8).alignItems(AlignItems.Stretch).width(Length.percent(100));
            }
            topBanners ~= hintSurface(bannerInner, isCrit ? SurfaceRole.alertWarning : SurfaceRole.alertInfo, true);
        }
        if (!settingsDocked && !pkgPublishBannerDismissed && shouldShowPkgPublishBanner(pkgPublishStatus))
        {
            const pkMsg = pkgPublishBannerHeadline(pkgPublishStatus);
            const bool slotOpen = pkgPublishStatus.availableSlots > 0 && (pkgPublishStatus.queuedCount + pkgPublishStatus.blockedCount) > 0;
            const pkCalPath = pkgPublishStatus.calendarPath;
            Widget[] pkActs;
            const(char)[][] pkLabels;
            pkActs ~= PrimaryBtn("Open PkgPublish", () @trusted {
                foreach (ref spec; devCentrSuiteApps)
                    if (spec.toolId == "devcentr-pkgpublish")
                    {
                        launchOrHandleSuiteApp(spec);
                        break;
                    }
            }).margin(0);
            pkLabels ~= "Open PkgPublish";
            if (slotOpen)
            {
                const pkExe = suiteExePaths.get("devcentr-pkgpublish", "");
                pkActs ~= Btn("Trigger Next", () @trusted { triggerPkgPublishNextDetached(pkExe); }).margin(0);
                pkLabels ~= "Trigger Next";
            }
            if (pkCalPath.length && exists(pkCalPath))
            {
                pkActs ~= Btn("Calendar (.ics)", () @trusted {
                    import modules.infra.os_open : openPath;
                    openPath(pkCalPath);
                }).margin(0);
                pkLabels ~= "Calendar (.ics)";
            }
            pkActs ~= Btn("Dismiss", () @trusted { pkgPublishBannerDismissed = true; uiRebuild(); }, ButtonVariant.plain).margin(0);
            pkLabels ~= "Dismiss";
            const float actsW = calcBannerActsW(pkLabels);
            const float textW = bannerInnerW - actsW - 12f;
            Widget pkInner;
            if (textW >= 280f)
            {
                pkInner = HStack(
                    VStack(Para(pkMsg, LabelStyle.headline, textW)).flexGrow(1).minWidth(0).alignItems(AlignItems.Stretch),
                    HStack(pkActs).spacing(6).alignItems(AlignItems.Center)
                ).spacing(12).paddingXY(14, 8).alignItems(AlignItems.Center).width(Length.percent(100));
            }
            else
            {
                pkInner = VStack(
                    Para(pkMsg, LabelStyle.headline, bannerInnerW),
                    ButtonWrap(pkActs, pkLabels, bannerInnerW, 6f).margin(0)
                ).spacing(6).paddingXY(14, 8).alignItems(AlignItems.Stretch).width(Length.percent(100));
            }
            topBanners ~= hintSurface(pkInner, slotOpen ? SurfaceRole.alertWarning : SurfaceRole.alertInfo, true);
        }
        if (topBanners.length)
            main ~= VStack(topBanners)
                .spacing(8)
                .paddingXY(pagePaddingPx, 10)
                .alignItems(AlignItems.Stretch)
                .width(Length.percent(100));
        if (!settingsDocked)
            main ~= ScrollArea_("page", VStack(buildPage()).padding(pagePaddingPx).spacing(16)
                .alignItems(AlignItems.Stretch).width(Length.percent(100)), true);

        auto content = VStack(main)
            .spacing(0)
            .flexGrow(1)
            .minWidth(0)
            .height(Length.percent(100))
            .clipContent(true)
            .alignItems(AlignItems.Stretch);
        auto sidebar = sidebarCollapsed ? buildSidebarRail() : buildSidebar(effectiveSidebarW);
        auto body = HStack(sidebar, Separator(true), content)
            .flexGrow(1)
            .clipContent(true)
            .alignItems(AlignItems.Stretch)
            .width(Length.percent(100));

        return VStack(buildTopBar(), Separator(), body, Separator(), buildStatusBar())
            .width(Length.percent(100)).height(Length.percent(100)).alignItems(AlignItems.Stretch);
    }

    private UpdatesDiagnosticsModel currentUpdateBannerModel(in UpdatesDiagnosticsSnapshot snap) const @safe
    {
        UpdatesDiagnosticsModel m;
        m.appName = snap.appName.length ? snap.appName : "DevHome";
        m.currentVersion = snap.currentVersion.length ? snap.currentVersion : vibratoVersion;
        m.latestVersion = snap.latestVersion;
        m.updateStatus = snap.updateStatus;
        m.statusMessage = snap.statusMessage;
        m.releaseNotesUrl = snap.releaseNotesUrl;
        m.lastKnownGoodRepoUrl = snap.lastKnownGoodRepoUrl.length ? snap.lastKnownGoodRepoUrl : releasesPageUrl;
        m.cascadeTrace = snap.cascadeTrace.dup;
        m.canApply = snap.canApply;
        m.busy = snap.busy;
        return m;
    }

    private Widget buildTopBar()
    {
        const vw = uiViewportWidth();
        Widget[] leftKids = [
            VectorIcon(devHomeBrandIconFor(uiSettings.appIconId), 20).anchorId("title:brand"),
            Label("DevHome", LabelStyle.title3),
        ];
        Widget[] rightKids;
        auto snap = essentials !is null ? essentials.snapshot() : UpdatesDiagnosticsSnapshot.init;
        auto updBtn = UpdateStatusButton(
            currentUpdateBannerModel(snap),
            () @trusted {
                if (snap.updateStatus == "error")
                    openSettingsWindow("settings.updates");
                else
                    promptAndApplyUpdate();
            },
            vw < 820f
        );
        if (updBtn.id.valid)
            rightKids ~= updBtn;
        if (vw >= 820f)
        {
            rightKids ~= DropdownButton(&iconHelp, "Help", () @trusted { openHelpMenu(); },
                ButtonVariant.secondary,
                (float x, float y, float w, float h) @safe {
                    helpBtnX = x;
                    helpBtnY = y;
                    helpBtnW = w;
                    helpBtnH = h;
                })
                .focusKey("top:help-menu");
        }
        else
        {
            rightKids ~= hintPostPaint(
                themedIconButton(ChromeIcon.help, () @trusted { openHelpMenu(); }, ButtonVariant.secondary)
                    .focusKey("top:help-menu"),
                (ref DisplayList, const ref ThemeTokens, float x, float y, float w, float h) @safe {
                    helpBtnX = x;
                    helpBtnY = y;
                    helpBtnW = w;
                    helpBtnH = h;
                });
        }

        WindowChromeMode mode;
        WindowControlActions winActs;
        chromeState(mode, winActs);
        return buildDevHomeTitleBar(mode, leftKids, rightKids, winActs, topBarHeightPx);
    }

    private void chromeState(out WindowChromeMode mode, out WindowControlActions winActs)
    {
        if (testForceRimlessChrome)
        {
            mode = WindowChromeMode.rimless;
            winActs = WindowControlActions(
                () @trusted {},
                () @trusted {},
                () @trusted {},
                false
            );
            return;
        }
        mode = WindowChromeMode.native_;
        version (Windows)
        {
            if (host !is null)
            {
                mode = host.chromeMode;
                winActs = WindowControlActions(
                    () @trusted { uiMinimizeWindow(); },
                    () @trusted { uiToggleMaximizeWindow(); uiRebuild(); },
                    () @trusted { uiCloseWindow(); },
                    uiIsWindowMaximized()
                );
            }
        }
    }

    private bool testForceRimlessChrome;

    private ClickHandler makeSidebarClickHandler(size_t idx) @trusted
    {
        return () @trusted { showPage(idx); };
    }

    private float currentSidebarWidth() const @safe @nogc nothrow
    {
        return sidebarCollapsed ? sidebarRailWidthPx : sidebarWidthPx;
    }

    private Widget sidebarToggleButton() @trusted
    {
        return VectorIconButton(&iconSidebarToggle, () @trusted {
            sidebarCollapsed = !sidebarCollapsed;
            uiRebuild();
        }, ButtonVariant.plain, false, 28, 16)
            .focusKey("sidebar:toggle")
            .anchorId("sidebar:toggle");
    }

    private Widget buildSidebarRail() @trusted
    {
        Widget[] railKids = [
            HStack(sidebarToggleButton())
                .width(Length.percent(100))
                .justifyContent(JustifyContent.Center)
                .alignItems(AlignItems.Center),
            Spacer()
        ];
        version (Windows)
        {
            if (!installed)
            {
                railKids ~= HStack(
                    VectorIconButton(lucideDownload(), () @trusted { installSelfInteractive(); },
                        ButtonVariant.plain, false, 28, 16, SurfaceRole.listRow, "Install DevHome")
                        .focusKey("nav:install")
                        .anchorId("nav:install")
                ).width(Length.percent(100)).justifyContent(JustifyContent.Center).alignItems(AlignItems.Center);
            }
        }
        return hintSurface(
            VStack(railKids).spacing(4)
                .paddingXY(0, 8)
                .width(sidebarRailWidthPx)
                .height(Length.percent(100))
                .clipContent(true)
                .alignItems(AlignItems.Stretch),
            SurfaceRole.sidebar
        );
    }

    private Widget buildSidebar(float w)
    {
        Widget[] navItems;
        foreach (i, label; pageLabels)
        {
            // Projects is consolidated into the single standalone Projects launcher tile on Home.
            if (i == Page.browse)
                continue;
            string text = label;
            if (i == Page.tools && helpersAttention > 0)
                text = "Tools (" ~ to!string(helpersAttention) ~ ")";
            else if (i == Page.storage && storageAttention > 0)
                text = "Storage (" ~ to!string(storageAttention) ~ ")";
            else if (i == Page.storage && startupVolume.valid && startupVolume.severity != StorageSeverity.ok)
                text = "Storage (!)";
            else if (i == Page.dependencies && depsAttention > 0)
                text = "Dependencies (" ~ to!string(depsAttention) ~ ")";
            navItems ~= sidebarNavRow(i, text, page == i, makeSidebarClickHandler(i), false);
        }
        auto navList = VStack(navItems)
            .spacing(3)
            .paddingXY(10, 4)
            .width(Length.percent(100))
            .alignItems(AlignItems.Stretch);
        auto navScroll = ScrollArea_("sidebar", navList, false).anchorId("sidebar:scroll");
        Widget[] footerKids;
        footerKids ~= Separator();
        version (Windows)
        {
            if (!installed)
            {
                footerKids ~= sidebarNavRowWithIcon(lucideDownload(), "Install DevHome", false,
                    () @trusted { installSelfInteractive(); }, "nav:install",
                    findBundledInstaller().length > 0);
            }
        }
        footerKids ~= sidebarNavRowWithIcon(settingsIconPtr(), "Settings", settingsDocked,
            () @trusted { openSettingsWindow(); }, "nav:settings", false);
        auto pinnedFooter = VStack(footerKids)
            .spacing(4).paddingXY(10, 0).width(Length.percent(100)).alignItems(AlignItems.Stretch);

        auto hideRow = HStack(Spacer(), sidebarToggleButton())
            .paddingXY(10, 0)
            .width(Length.percent(100))
            .alignItems(AlignItems.Center);

        return hintSurface(
            VStack(hideRow, navScroll, pinnedFooter)
                .spacing(4)
                .paddingXY(0, 8)
                .width(w)
                .height(Length.percent(100))
                .clipContent(true)
                .alignItems(AlignItems.Stretch),
            SurfaceRole.sidebar
        );
    }

    private Widget buildStatusBar()
    {
        import modules.infra.os_open : openPath;
        import std.algorithm : max;

        float linkW(string s) @trusted
        {
            import std.math : ceil;
            return ceil(max(measureText(s, 11f, false), measureText(s, 11f, true))) + 20f;
        }

        const float availW = max(120f, uiViewportWidth() - 20f);
        enum float leftGap = 4f;
        enum float rightGap = 10f;
        enum float minCenterGap = 12f;
        enum float minCwdTextW = 56f;
        enum float minCrTextW = 48f;
        enum float minRightTextW = 40f;

        const crFull = codeRoot;
        const cwFull = getcwd();
        const crLabel = "Code root:";
        const cwdLabel = "·   cwd:";
        const z = app.dew.userZoom;
        const bool showZoom = abs(z - 1.0f) > 0.02f;
        const string zoomText = showZoom ? format("Zoom %.0f%%", z * 100f) : "";
        const float zoomW = showZoom ? linkW(zoomText) + rightGap : 0f;

        auto snap = essentials !is null ? essentials.snapshot() : UpdatesDiagnosticsSnapshot.init;
        const string rightFull = snap.statusMessage.length ? snap.statusMessage : ("DevHome v" ~ vibratoVersion);
        const string rightShort = "v" ~ vibratoVersion;

        const float crLabelW = linkW(crLabel);
        const float crFullW = linkW(crFull);
        const float cwdLabelW = measureText(cwdLabel, 11f, false);
        const float cwFullW = linkW(cwFull);
        const float rightFullW = linkW(rightFull);
        const float rightShortW = linkW(rightShort);

        const float leftFullW = crLabelW + leftGap + crFullW + leftGap + cwdLabelW + leftGap + cwFullW;
        const float leftNoCwdW = crLabelW + leftGap + crFullW;

        string crText = crFull;
        string cwText = cwFull;
        bool showCwd = true;
        string rightText = rightFull;

        if (leftFullW + minCenterGap + zoomW + rightFullW > availW)
        {
            // First try keeping full right status while middle-eliding cwd.
            const float cwdBudgetFullRight = availW - (leftNoCwdW + leftGap + cwdLabelW + leftGap + minCenterGap + zoomW + rightFullW) - 20f;
            if (cwdBudgetFullRight >= minCwdTextW)
            {
                cwText = elideMiddlePath(cwFull, cwdBudgetFullRight, 11f);
            }
            else
            {
                // Try shortening the right status label to recover room for cwd.
                const string rCand = (rightShortW < rightFullW) ? rightShort : rightFull;
                const float rCandW = linkW(rCand);
                const float cwdBudgetShortRight = availW - (leftNoCwdW + leftGap + cwdLabelW + leftGap + minCenterGap + zoomW + rCandW) - 20f;
                if (cwdBudgetShortRight >= minCwdTextW)
                {
                    rightText = rCand;
                    cwText = elideMiddlePath(cwFull, cwdBudgetShortRight, 11f);
                }
                else
                {
                    // Omit cwd so Code root + right status stay comfortably visible.
                    showCwd = false;
                    const float remForCrAndRight = availW - (crLabelW + leftGap + minCenterGap + zoomW);
                    if (crFullW + rightFullW <= remForCrAndRight)
                    {
                        rightText = rightFull;
                    }
                    else if (crFullW + rightShortW <= remForCrAndRight)
                    {
                        rightText = rightShort;
                    }
                    else
                    {
                        // Ultra-narrow window: elide both Code root path and right status cleanly.
                        rightText = (rightShortW < rightFullW) ? rightShort : rightFull;
                        float rTargetW = linkW(rightText);
                        if (rTargetW > remForCrAndRight * 0.45f)
                        {
                            const float rTextBudget = max(minRightTextW, remForCrAndRight * 0.45f - 20f);
                            rightText = elideRightText(rightText, rTextBudget, 11f);
                            rTargetW = linkW(rightText);
                        }
                        const float crTextBudget = max(minCrTextW, remForCrAndRight - rTargetW - 20f);
                        crText = elideMiddlePath(crFull, crTextBudget, 11f);
                    }
                }
            }
        }

        Widget[] leftKids = [
            Hyperlink(crLabel, () @trusted { deepLinkToSetting("workspace.code_root"); }).anchorId("status:code_root"),
            Hyperlink(crText, () @trusted { openPath(crFull); }),
        ];
        if (showCwd)
        {
            leftKids ~= Label(cwdLabel, LabelStyle.tertiary);
            leftKids ~= Hyperlink(cwText, () @trusted { openPath(cwFull); });
        }

        Widget[] rightKids;
        if (showZoom)
            rightKids ~= Hyperlink(zoomText, () @trusted { setAppZoom(1.0f); }, LabelStyle.tertiary, true);
        rightKids ~= Hyperlink(rightText, () @trusted { openSettingsWindow("settings.updates"); }, LabelStyle.tertiary)
            .anchorId("status:updates");

        return hintSurface(
            HStack(
                HStack(leftKids).spacing(leftGap).alignItems(AlignItems.Center),
                Spacer(),
                HStack(rightKids).spacing(rightGap).alignItems(AlignItems.Center)
            ).paddingXY(10, 4).height(statusBarHeightPx).clipContent(true).alignItems(AlignItems.Center)
                .width(Length.percent(100)).anchorId("status:footer"),
            SurfaceRole.toolbar);
    }

    private Widget buildModal(Modal m)
    {
        Widget[] leftBar = [Label(m.title, LabelStyle.title3)];
        Widget[] rightBar;
        rightBar ~= m.actions();
        rightBar ~= Btn("Close", () @trusted { closeModal(); });
        WindowChromeMode mode;
        WindowControlActions winActs;
        chromeState(mode, winActs);
        auto header = buildDevHomeTitleBar(mode, leftBar, rightBar, winActs, topBarHeightPx);
        return VStack(header, Separator(),
            ScrollArea_("modal:" ~ m.title, VStack(m.build()).padding(pagePaddingPx).spacing(12)
                .alignItems(AlignItems.Stretch).width(Length.percent(100)), true))
            .width(Length.percent(100)).height(Length.percent(100)).alignItems(AlignItems.Stretch);
    }

    void toggleTheme()
    {
        if (themeSync !is null)
        {
            themeSync.toggleGlobalLightDark();
            darkOverride = true;
            themePref = isDark ? "dark" : "light";
            uiSettings.themePreference = themePref;
            saveAppearanceSettings(dataRootPath, uiSettings);
            return;
        }
        darkOverride = true;
        themePref = !isDark ? "dark" : "light";
        uiSettings.themePreference = themePref;
        saveAppearanceSettings(dataRootPath, uiSettings);
        applyTheme(!isDark, true);
    }

    void applyTheme(bool dark, bool animate)
    {
        isDark = dark;
        if (animate)
            app.theme.setMode(dark ? ThemeMode.dark : ThemeMode.light, 150f);
        else
            app.theme.reset(dark ? ThemeMode.dark : ThemeMode.light);
        version (Windows)
            if (host !is null)
                host.themeChanged(dark);
        if (settingsWin !is null)
            settingsWin.syncTheme(dark, animate);
        if (fontBrowserWin !is null)
            fontBrowserWin.syncTheme(dark, animate);
        uiRebuild();
    }

    // ------------------------------------------------------------------
    // Pages
    // ------------------------------------------------------------------

    private Widget buildPage()
    {
        final switch (cast(Page) page)
        {
        case Page.home:
            return buildHome();
        case Page.browse:
            return buildBrowse();
        case Page.tools:
            return buildTools();
        case Page.environments:
            return buildEnvironments();
        case Page.storage:
            ensureStoragePanel();
            return storagePanel.build();
        case Page.dependencies:
            ensureDepsPanel();
            return depsPanel.build();
        }
    }

    private Widget buildEnvironments()
    {
        static immutable const(char)[][] tabs = ["Stack Advisor", "WSL", "Flutter", "Labs"];
        Widget body;
        switch (envTab)
        {
        case 0:
            body = buildAdvisor();
            break;
        case 1:
            if (wslPanel is null)
            {
                wslPanel = new WslManagerPanel(loadDistroGuideFromKdl(bundledGuideKdlPath()));
                wslPanel.refresh();
            }
            body = Col(
                Row(Btn("Refresh", () @trusted { wslPanel.refresh(); })),
                wslPanel.build()
            ).spacing(12);
            break;
        case 2:
            body = buildFlutter();
            break;
        default:
            if (scriptingLab is null)
                scriptingLab = new ScriptingLabPanel();
            if (fontPreviewPanel is null)
            {
                fontPreviewPanel = new FontPreviewPanel(dataRootPath);
                fontPreviewPanel.getSelectedProjectPath = () @trusted => selectedRepoPath;
                fontPreviewPanel.onUiFontChanged = (string face) @trusted {
                    uiSettings.uiFontFamily = face;
                    rebuildAllWindows();
                };
            }
            body = Col(
                Card(
                    HStack(
                        VectorIcon(&appIconFontBrowser, 28),
                        VStack(
                            Label("Font Comparison Lab", LabelStyle.headline),
                            Muted("Compare installed UI and monospace typefaces or launch the standalone Font Browser.")
                        ).spacing(2).flexGrow(1).alignItems(AlignItems.Start),
                        PrimaryBtn("Open Font Browser", () @trusted { openFontBrowserWindow(); })
                    ).spacing(12).alignItems(AlignItems.Center).width(Length.percent(100))
                ),
                scriptingLab.build()
            ).spacing(12);
            break;
        }
        return Col(
            PageHeader("Environments", "Toolchains, WSL distros, language ecosystems, and developer labs."),
            Chips(cast(const(char)[][]) tabs, envTab, (size_t i) @trusted {
                envTab = i;
                if (i == 0 && (advisorLoad == Load.idle || advisorLoad == Load.failed))
                    syncAdvisorAsync(false, false);
                else if (i == 1 && wslPanel is null)
                {
                    wslPanel = new WslManagerPanel(loadDistroGuideFromKdl(bundledGuideKdlPath()));
                    wslPanel.refresh();
                }
                else if (i == 2)
                    mountFlutterAsync();
                uiRebuild();
            }),
            body
        ).spacing(12);
    }

    private Widget loadingOr(Load l, string err, lazy Widget ready, string what)
    {
        final switch (l)
        {
        case Load.idle:
        case Load.loading:
            return Row(Label("Loading " ~ what ~ "…", LabelStyle.secondary));
        case Load.failed:
            return Alert("Could not load " ~ what, err.length ? err : "See the log for details.", AlertVariant.warning);
        case Load.ready:
            return ready;
        }
    }

    private ubyte[][ulong] _homeBackdropCache;

    private const(ubyte)[] homeCardBackdrop(size_t target, bool dark) @trusted
    {
        const accent = kitTokens().colors.accent;
        const ulong colorKey = (cast(ulong) accent.r << 16) | (cast(ulong) accent.g << 8) | cast(ulong) accent.b;
        const ulong key = colorKey ^ (cast(ulong) target * 0x9E3779B97F4A7C15UL) ^ (dark ? 1UL : 0UL);
        if (auto p = key in _homeBackdropCache)
            return *p;
        // Translucent 256x128 periodic glass shimmer composited via dew.background.Background
        // (`withBrightness(0.2f)` + `withOpacity(...)`) so cards feel sleek, not iced over.
        enum uint bw = 256;
        enum uint bh = 128;
        enum float tau = 2.0f * cast(float) PI;
        auto buf = new ubyte[bw * bh * 4];
        const float phaseA = cast(float)((target * 53) % 100) / 100.0f * tau;
        const float phaseB = cast(float)((target * 29 + 17) % 100) / 100.0f * tau;
        const int freqX1 = 1 + cast(int)(target % 2);
        const int freqY1 = 1 + cast(int)((target + 1) % 2);
        const int diagFreq = 2 + cast(int)(target % 3);

        for (uint y = 0; y < bh; y++)
        {
            const float fy = cast(float) y / bh;
            const float wy1 = sin(tau * freqY1 * fy + phaseB);
            const float wy2 = cos(tau * 2.0f * fy - phaseA * 0.5f);
            for (uint x = 0; x < bw; x++)
            {
                const float fx = cast(float) x / bw;
                const float wx1 = sin(tau * freqX1 * fx + phaseA);
                const float wx2 = cos(tau * 2.0f * fx + phaseB);

                const float field = 0.5f + 0.25f * wx1 * wy1 + 0.15f * (wx2 + wy2) * 0.5f;
                const float diag = sin(tau * (diagFreq * fx + fy) + phaseA);
                const float ribbon = diag > 0.72f ? ((diag - 0.72f) / 0.28f) * 0.45f : 0.0f;
                const float intensity = clamp(field * 0.65f + ribbon, 0.0f, 1.0f);
                const ubyte a = cast(ubyte)(clamp(intensity * 255.0f, 0.0f, 255.0f));

                const idx = (y * bw + x) * 4;
                buf[idx + 0] = accent.r;
                buf[idx + 1] = accent.g;
                buf[idx + 2] = accent.b;
                buf[idx + 3] = a;
            }
        }
        _homeBackdropCache[key] = buf;
        return buf;
    }

    private ClickHandler makeHomeCardClick(size_t target) @trusted
    {
        return () @trusted { showPage(target); };
    }

    private static string homeCardFocusKey(size_t target) @safe
    {
        return "home:card:" ~ to!string(target);
    }

    private Widget homeSquareTile(const(IconGlyph)* icon, string title, string subtitle,
        string badgeText, string focusKeyStr, ClickHandler onClick, float tileH, bool mutedStyle = false)
    {
        const cols = app.theme.current.colors;
        Widget[] kids = [
            VectorIcon(icon, 52),
            Label(title, LabelStyle.headline).color(cols.label),
            Label(subtitle, LabelStyle.caption).color(cols.tertiaryLabel),
        ];
        if (badgeText.length)
            kids ~= Badge(badgeText, mutedStyle ? BadgeVariant.outline : BadgeVariant.secondary);
        auto inner = keepAuto(
            VStack(kids)
                .spacing(6)
                .paddingXY(10, 14)
                .height(tileH)
                .alignItems(AlignItems.Center)
                .justifyContent(JustifyContent.Center)
                .width(Length.percent(100))
                .focusable()
                .focusKey(focusKeyStr)
                .cursor(CursorShape.Pointer)
                .onClick(onClick)
        );
        return hintSurface(inner, mutedStyle ? SurfaceRole.muted : SurfaceRole.card, true, 12);
    }

    private Widget tileGrid(Widget[] tiles, size_t cols, float gap, float tileW = 156f, float tileH = 156f)
    {
        import std.algorithm : max;
        const size_t safeCols = max(cast(size_t) 1, cols);
        Widget[] rows;
        for (size_t i = 0; i < tiles.length; i += safeCols)
        {
            Widget[] rowKids;
            for (size_t c = 0; c < safeCols && (i + c) < tiles.length; c++)
                rowKids ~= VStack(tiles[i + c]).width(tileW).height(tileH).alignItems(AlignItems.Stretch);
            rows ~= HStack(rowKids).spacing(gap).alignItems(AlignItems.Start).width(Length.percent(100));
        }
        return VStack(rows).spacing(gap).alignItems(AlignItems.Start).width(Length.percent(100));
    }

    private bool shouldRebuildForResize(float prevW, float prevH, float newW, float newH) @trusted
    {
        if (topModal() !is null || app.overlays.isOpen())
            return true;
        if (page != Page.home)
            return true;
        static bool crossed(float a, float b, float bp) @safe @nogc pure nothrow
        {
            return (a >= bp) != (b >= bp);
        }
        const float sbW = currentSidebarWidth();
        const float prevContent = prevW - sbW - chromeHorizontalInsetPx - 2f * pagePaddingPx;
        const float newContent = newW - sbW - chromeHorizontalInsetPx - 2f * pagePaddingPx;
        foreach (bp; [580f, 820f, 1040f])
            if (crossed(prevContent, newContent, bp))
                return true;
        foreach (bp; [780f, 820f, 980f])
            if (crossed(prevW, newW, bp))
                return true;
        return false;
    }

    private ClickHandler makeSuiteLaunchClick(const SuiteAppSpec spec) @trusted
    {
        return () @trusted { launchOrHandleSuiteApp(spec); };
    }

    private ClickHandler makeSuiteInstallClick(const SuiteAppSpec spec) @trusted
    {
        return () @trusted { installSuiteApp(spec); };
    }

    private Widget buildHome()
    {
        import std.algorithm : max;
        const w = contentWidth();
        enum float gap = 14f;
        enum float tileSize = 156f;
        const size_t cols = max(cast(size_t) 1, cast(size_t)((w + gap) / (tileSize + gap)));
        const float tileH = tileSize;

        // Primary band: built-in DevHome areas + already-installed standalone DevCentr apps.
        // Note: "Projects" lives once as the unified standalone app in `devCentrSuiteApps` (no duplicate "Project Browser").
        Widget[] primaryTiles = [
            homeSquareTile(pageFeatureIcon(Page.tools), "Tools", "Suite & helpers",
                "", "home:card:tools", () @trusted { showPage(Page.tools); }, tileH),
            homeSquareTile(pageFeatureIcon(Page.environments), "Environments", "Advisor, WSL & labs",
                "", "home:card:environments", () @trusted { showPage(Page.environments); }, tileH),
            homeSquareTile(pageFeatureIcon(Page.storage), "Storage", "Drives & caches",
                "", "home:card:storage", () @trusted { showPage(Page.storage); }, tileH),
            homeSquareTile(pageFeatureIcon(Page.dependencies), "Dependencies", "Graph & deprecations",
                depsAttention > 0 ? to!string(depsAttention) ~ " alerts" : "",
                "home:card:dependencies", () @trusted { showPage(Page.dependencies); }, tileH),
        ];

        Widget[] availableTiles;
        foreach (ref spec; devCentrSuiteApps)
        {
            const bool isInst = (spec.toolId in suiteExePaths) !is null;
            if (isInst)
            {
                const string tileBadge = spec.toolId == "devcentr-pkgpublish"
                    ? pkgPublishTileBadge(pkgPublishStatus) : "";
                primaryTiles ~= homeSquareTile(
                    suiteAppIcon(spec.toolId),
                    spec.title,
                    spec.subtitle,
                    tileBadge,
                    "home:app:" ~ spec.toolId,
                    makeSuiteLaunchClick(spec),
                    tileH,
                    false
                );
            }
            else
            {
                availableTiles ~= homeSquareTile(
                    suiteAppIcon(spec.toolId),
                    spec.title,
                    spec.subtitle,
                    "Install",
                    "home:install:" ~ spec.toolId,
                    makeSuiteInstallClick(spec),
                    tileH,
                    true
                );
            }
        }

        Widget[] sections = [
            PageHeader("DevHome", "Select an area or launch an app."),
            tileGrid(primaryTiles, cols, gap, tileSize, tileH),
        ];
        if (availableTiles.length)
        {
            sections ~= Separator();
            sections ~= VStack(
                Label("Available DevCentr Apps", LabelStyle.title3),
                Muted("Install standalone apps via the equivalence-rules-cli catalog.")
            ).spacing(4).alignItems(AlignItems.Start).width(Length.percent(100));
            sections ~= tileGrid(availableTiles, cols, gap, tileSize, tileH);
        }
        return Col(sections).spacing(18);
    }

    // --- Browse Projects --------------------------------------------------

    private Widget buildBrowse()
    {
        Widget[] header = [
            PageHeader("Browse Projects", "Repositories under " ~ codeRoot ~ ", grouped by host and owner."),
            WideRow(VStack(Field(&repoQuery, "Search repositories…")).flexGrow(1).alignItems(AlignItems.Stretch),
                Btn("Refresh", () @trusted { refreshReposAsync(); }),
                Btn("Open Git Viewer", () @trusted {
                    if (selectedRepoPath.length)
                        showGitGuiSelectorDialog(selectedRepoPath, repoTools);
                    else
                        uiMessage("Git Viewer", "Select a repository first.");
                }),
                Btn("Discover Tools", () @trusted {
                    string[] roots;
                    foreach (r; allRepos)
                        roots ~= r.fullPath;
                    auto reg = repoTools;
                    runAsync("discover-tools", () { reg.discoverExternalTools(roots); });
                })),
        ];
        auto listW = contentWidth() >= masterDetailBreakpointPx ? 380f : contentWidth();
        auto list = loadingOr(reposLoad, reposError, buildRepoList(listW), "repositories");
        auto details = buildRepoDetails();
        Widget body;
        if (contentWidth() >= masterDetailBreakpointPx)
            body = HStack(
                VStack(ScrollBox("repos", 560, list)).width(listW).alignItems(AlignItems.Stretch),
                VStack(details).flexGrow(1).alignItems(AlignItems.Stretch).spacing(12)
            ).spacing(masterDetailGapPx).alignItems(AlignItems.Start).width(Length.percent(100));
        else
            body = Col(ScrollBox("repos", 360, list), details);
        return Col(header ~ [body]).spacing(12);
    }

    private ClickHandler makeOwnerRowClick(string h, string o) @trusted
    {
        return () @trusted {
            selectedHost = h;
            selectedOwner = o;
            selectedRepoPath = "";
            {
                _inNav = true;
                scope (exit)
                    _inNav = false;
                nav.selectBranch(DevHomeNavNode(NavNodeKind.page, Page.browse), pageLabels[Page.browse]);
            }
            uiRebuild();
        };
    }

    private ClickHandler makeRepoRowClick(RepoNode r) @trusted
    {
        return () @trusted {
            selectedHost = r.host;
            selectedOwner = r.owner;
            selectedRepoPath = r.fullPath;
            repoTab = 0;
            if (fontBrowserWin !is null)
                fontBrowserWin.syncSelectedProject();
            navigateToRepo(r.fullPath);
            uiRebuild();
        };
    }

    private ClickHandler makeBringProcessClick(uint pid) @trusted
    {
        return () @trusted {
            import modules.repo_tools.platform : bringProcessToFront;
            bringProcessToFront(pid);
        };
    }

    private Widget buildRepoList(float width)
    {
        auto filtered = filterRepos(allRepos, repoQuery.value);
        if (!filtered.length)
            return Muted(allRepos.length ? "No repositories match the search." : "No repositories found under " ~ codeRoot ~ ".");
        Widget[] rows;
        string lastHost, lastOwner;
        foreach (repo; filtered)
        {
            if (repo.host != lastHost)
            {
                rows ~= Label(repo.host, LabelStyle.headline);
                lastHost = repo.host;
                lastOwner = "";
            }
            if (repo.owner != lastOwner)
            {
                const h = repo.host, o = repo.owner;
                rows ~= TextRow((repo.isClone ? "  .clones/" : "  ") ~ repo.owner,
                    selectedRepoPath.length == 0 && selectedOwner == o && selectedHost == h,
                    makeOwnerRowClick(h, o),
                    LabelStyle.secondary);
                lastOwner = repo.owner;
            }
            string label = (repo.isFork ? "    ⑂ " : "    ") ~ repo.name;
            if (auto s = repo.fullPath in diffStats)
            {
                if (s.isDirty)
                    label ~= "  [+" ~ to!string(s.linesAdded) ~ " / -" ~ to!string(s.linesRemoved)
                        ~ " (" ~ to!string(s.filesChanged) ~ " files)]";
                else
                    label ~= "  (clean)";
            }
            auto tools = repoTools.instancesForRepo(repo.fullPath);
            if (tools.length)
                label ~= "  🔧" ~ to!string(tools.length);
            const r = repo;
            rows ~= TextRow(elideRightText(label, width > 80f ? width - 48f : 240f, 12f),
                selectedRepoPath == repo.fullPath, makeRepoRowClick(r));
        }
        return LongCol(rows, 2);
    }

    private Widget buildRepoDetails()
    {
        Widget[] kids;
        if (selectedRepoPath.length)
            kids ~= createRepoToolbar(selectedRepoPath, installer, repoTools);
        if (selectedOwner.length && selectedHost.length && !selectedRepoPath.length)
            kids ~= buildOrgProfile();
        if (selectedRepoPath.length)
        {
            static immutable const(char)[][] tabs = ["Overview", "Analysis", "Terminal", "Workflows", "Infra"];
            kids ~= Chips(cast(const(char)[][]) tabs, repoTab, (size_t i) @trusted {
                repoTab = i;
                if (i == 1 && projectLoad == Load.idle)
                    refreshProjectAsync();
                else if (i == 3 && workflowsLoad == Load.idle)
                    refreshWorkflowsAsync();
                else if (i == 4 && infraLoad == Load.idle)
                    refreshInfraAsync();
                uiRebuild();
            });
            if (repoTab == 0)
            {
                const detailWrap = wrapBesideList(380f);
                kids ~= Card(
                    Label("Repository Details", LabelStyle.title3),
                    Para("Repository: " ~ selectedRepoPath, LabelStyle.secondary, detailWrap),
                    Actions(
                        Act("Open in Projects", () @trusted { openProjectsApp(); }, ButtonVariant.accent),
                        Act("Open Context7 Skills Browser", () @trusted { openUrlInBrowser("https://context7.com/skills/"); }),
                        Act("New file / project…", () @trusted {
                            CreateContentOptions opts;
                            opts.repoPath = selectedRepoPath;
                            showCreateContentMenu(opts);
                        })),
                    Muted("Use the Analysis, Terminal, Workflows, and Infra tabs for repo-scoped actions.",
                        detailWrap));
                // Surgical "Change font…" actions for detected font declarations
                auto fontBlocks = detectFontBlocksInRepo(selectedRepoPath, 6);
                if (fontBlocks.length)
                {
                    Widget[] fbKids = [Label("Detected Font Blocks", LabelStyle.headline)];
                    foreach (blk; fontBlocks)
                    {
                        const fPath = blk.filePath;
                        const lNum = blk.lineNumber;
                        const fName = blk.fontName;
                        fbKids ~= HStack(
                            VStack(
                                Label(blk.relPath ~ ":" ~ to!string(blk.lineNumber) ~ "  ·  " ~ blk.fontName, LabelStyle.body),
                                Label(blk.snippet, LabelStyle.caption)
                            ).spacing(2).flexGrow(1).alignItems(AlignItems.Start),
                            StyledButton("Change font…", ButtonVariant.bordered, () @trusted {
                                if (!launchStandaloneFontBrowser(fPath, lNum, fName))
                                    openFontBrowserWindow();
                            })
                        ).spacing(8).alignItems(AlignItems.Center).width(Length.percent(100));
                    }
                    kids ~= Card(fbKids);
                }
                if (storagePanel !is null)
                {
                    auto repoFindings = storagePanel.findingsForRepo(selectedRepoPath);
                    if (repoFindings.length)
                    {
                        Widget[] sfKids = [Label("Storage & Caches", LabelStyle.headline)];
                        foreach (rf; repoFindings)
                        {
                            const copyRf = rf;
                            sfKids ~= HStack(
                                VStack(
                                    Label(rf.label ~ "  ·  " ~ formatBytes(rf.logicalBytes), LabelStyle.body),
                                    Label(format("%ud idle · %s", rf.ageDays, rf.deduped ? "deduped" : storageSeverityBadge(rf.severity)), LabelStyle.caption)
                                ).spacing(2).flexGrow(1).alignItems(AlignItems.Start),
                                StyledButton("Manage…", ButtonVariant.bordered, () @trusted {
                                    showPage(Page.storage);
                                })
                            ).spacing(8).alignItems(AlignItems.Center).width(Length.percent(100));
                        }
                        kids ~= Card(sfKids);
                    }
                }
            }
            else if (repoTab == 1)
            {
                kids ~= buildProject();
            }
            else if (repoTab == 2)
            {
                if (terminal is null || terminalRepo != selectedRepoPath)
                {
                    terminal = new RepoTerminalWidget(selectedRepoPath, repoTools);
                    terminalRepo = selectedRepoPath;
                }
                kids ~= terminal.build();
            }
            else if (repoTab == 3)
            {
                kids ~= buildWorkflows();
            }
            else
            {
                kids ~= buildInfra();
                kids ~= buildInstall();
            }
        }
        else if (!(selectedOwner.length && selectedHost.length))
            kids ~= Muted("Select a repository or organization to view details.");

        // Attached tools
        Widget[] toolRows = [Label("Attached Tools", LabelStyle.headline)];
        if (!selectedRepoPath.length)
            toolRows ~= Muted(selectedOwner.length ? "Select a repo under this org to see attached tools." : "Select a repo to see tools");
        else
        {
            auto tools = repoTools.instancesForRepo(selectedRepoPath);
            if (!tools.length)
                toolRows ~= Muted("No tools attached");
            foreach (t; tools)
            {
                toolRows ~= TextRow(t.label ~ " (PID " ~ to!string(t.pid) ~ ")", false,
                    makeBringProcessClick(t.pid));
            }
        }
        kids ~= Card(toolRows);
        return Col(kids).spacing(12);
    }

    private Widget buildOrgProfile()
    {
        auto profile = getProviderForHost(vcsProfiles, selectedHost);
        if (!hasOrgProfileSupport(profile))
            return InfoCard("Organization: " ~ selectedHost ~ "/" ~ selectedOwner, "This host has no organization profile support.");
        string infoText = "Provider: " ~ profile.displayName ~ " — Profile READMEs in " ~ profile.orgProfile.publicRepo;
        if (profile.orgProfile.privateRepo.length > 0)
            infoText ~= " / " ~ profile.orgProfile.privateRepo;
        const owner = selectedOwner;
        Act[] acts = [
            Act("Open Public Profile", () @trusted { openUrlInBrowser(orgProfilePublicUrl(profile, owner)); }),
            Act("Open Private Profile", () @trusted { openUrlInBrowser(orgProfileMemberUrl(profile, owner)); }),
            Act("Open Public Profile Repo", () @trusted { openUrlInBrowser(orgProfilePublicRepoUrl(profile, owner)); }),
        ];
        if (profile.orgProfile.privateRepo.length)
            acts ~= Act("Open Private Profile Repo", () @trusted { openUrlInBrowser(orgProfilePrivateRepoUrl(profile, owner)); });
        acts ~= Act("Highlight Profile Repos in Tree", () @trusted { highlightProfileRepos(profile); });
        return Card(Label("Organization Profile", LabelStyle.title3), Muted(infoText), Actions(acts));
    }

    void highlightProfileRepos(VCSProviderProfile profile)
    {
        string publicPath = buildPath(codeRoot, selectedHost, selectedOwner, profile.orgProfile.publicRepo);
        string privatePath = profile.orgProfile.privateRepo.length > 0
            ? buildPath(codeRoot, selectedHost, selectedOwner, profile.orgProfile.privateRepo) : "";
        foreach (r; allRepos)
        {
            if (r.host == selectedHost && r.owner == selectedOwner
                && (r.fullPath == publicPath || (privatePath.length && r.fullPath == privatePath)))
            {
                selectedRepoPath = r.fullPath;
                navigateToRepo(r.fullPath);
                uiRebuild();
                return;
            }
        }
        uiMessage("Profile Repos", "No local copy of profile repos found. Clone " ~ profile.orgProfile.publicRepo
            ~ " or " ~ profile.orgProfile.privateRepo ~ " first.");
    }

    // --- Project Analysis -------------------------------------------------------

    private Widget buildProject()
    {
        Widget[] rows;
        foreach (s; currentModel.techStacks)
            rows ~= Card(Label(s.name, LabelStyle.headline), Muted(s.description));
        if (projectLoad == Load.ready && !rows.length)
            rows ~= Muted("No stacks recognized in this folder.");
        return Col(PageHeader("Project Analysis", "Path: " ~ getcwd()),
            Row(Btn("Re-analyze", () @trusted { refreshProjectAsync(); })),
            projectLoad == Load.loading ? Muted("Analyzing…") : LongCol(rows, 8)).spacing(12);
    }

    // --- Tool Status ----------------------------------------------------------------

    private Widget buildDevCentrSuiteTab()
    {
        Widget[] rows;
        foreach (ref spec; devCentrSuiteApps)
        {
            const exe = suiteExePaths.get(spec.toolId, "");
            const bool isInst = exe.length > 0;
            rows ~= Card(
                HStack(
                    VectorIcon(suiteAppIcon(spec.toolId), 36),
                    VStack(
                        HStack(
                            Label(spec.title, LabelStyle.headline),
                            isInst ? Badge("Installed", BadgeVariant.accent) : Badge("Available", BadgeVariant.outline)
                        ).spacing(8).alignItems(AlignItems.Center),
                        Label(spec.subtitle ~ (isInst ? " · " ~ exe : " · equivalence-rules-cli catalog"), LabelStyle.caption)
                    ).spacing(2).flexGrow(1).alignItems(AlignItems.Start),
                    isInst
                        ? PrimaryBtn("Launch", makeSuiteLaunchClick(spec))
                        : StyledButton("Install", ButtonVariant.bordered, makeSuiteInstallClick(spec))
                ).spacing(12).alignItems(AlignItems.Center).width(Length.percent(100))
            );
        }
        return LongCol(rows, 10);
    }

    private Widget buildTools()
    {
        string ctxText = "DevCentr Suite apps, installed CLI tools, equivalence-rules-cli catalog, and background helpers.";
        if (toolsLoad == Load.ready)
        {
            string ctx = _cachedCliContextId;
            ctxText = "Host: " ~ contextLabel(cliToolsCatalog, ctx) ~ " | Profiles: dev-centr/equivalence-rules-cli | "
                ~ to!string(cliToolsCatalog.tools.length) ~ " tools | Audit: ~/.dev-center/install-audit/";
            if (toolDashboard is null)
                toolDashboard = new ToolStatusDashboard(toolManager, true);
            if (cliCatalogPanel is null)
                cliCatalogPanel = new CliToolsCatalogPanel(cliToolsCatalog, ctx, cliToolsSettings.preferImmutable,
                    dataRootPath, () { probeSuiteAppsAsync(); reloadCliToolsCatalogAsync(false); });
        }
        static immutable const(char)[][] tabs = ["DevCentr Suite", "Installed", "Catalog", "Helpers"];
        Widget body;
        if (toolsTab == 0)
        {
            body = buildDevCentrSuiteTab();
        }
        else if (toolsTab == 3)
        {
            if (helpersPanel is null)
                helpersPanel = new HelpersStatusPanel((size_t n) { helpersAttention = n; uiRebuild(); });
            body = helpersPanel.build();
        }
        else if (toolsLoad == Load.failed)
            body = Alert("Could not load tools", toolsError.length ? toolsError : "See the log for details.", AlertVariant.warning);
        else if (toolsLoad != Load.ready)
            body = LongCol([
                PlaceholderCard("Windows Explorer PATH & Environment", "Checking PATH and system registry…", 2),
                PlaceholderCard("Developer CLI Tooling", "Scanning installed developer tools in background…", 3),
            ], 10);
        else
            body = toolsTab == 1 ? toolDashboard.build() : cliCatalogPanel.build();
        return Col(PageHeader("Tools", ctxText),
            WideRow(Chips(cast(const(char)[][]) tabs, toolsTab, (size_t i) @trusted {
                toolsTab = i;
                if (i == 3)
                {
                    if (helpersPanel is null)
                        helpersPanel = new HelpersStatusPanel((size_t n) { helpersAttention = n; uiRebuild(); });
                    else
                        helpersPanel.refresh();
                }
                uiRebuild();
            }),
                Spacer(), Btn("Refresh catalog", () @trusted {
                    probeSuiteAppsAsync();
                    reloadCliToolsCatalogAsync(true);
                }, ButtonVariant.secondary, toolsLoad == Load.loading)),
            body).spacing(12);
    }

    // --- Workflow templates ---------------------------------------------------------

    private ClickHandler makeWorkflowRowClick(size_t idx) @trusted
    {
        return () @trusted { selectedWorkflow = idx; uiRebuild(); };
    }

    private Widget buildWorkflows()
    {
        Widget[] rows;
        foreach (i, t; workflowTemplateList)
        {
            rows ~= TextRow(t.name ~ " (" ~ t.source ~ ")", selectedWorkflow == i,
                makeWorkflowRowClick(i));
        }
        if (workflowsLoad == Load.ready && !rows.length)
            rows ~= Muted("No templates found in the store.");
        return Col(PageHeader("Workflow templates", "Install into: " ~ getcwd()),
            Actions(Act("Refresh list", () @trusted { refreshWorkflowsAsync(); }),
                Act("Install into repo", () @trusted { installSelectedWorkflow(); }, ButtonVariant.accent),
                Act("Open store in browser", () @trusted { openWorkflowTemplatesStore(); })),
            loadingOr(workflowsLoad, workflowsError, LongCol(rows, 2), "workflow templates")).spacing(12);
    }

    void installSelectedWorkflow()
    {
        if (selectedWorkflow >= workflowTemplateList.length)
        {
            uiMessage("Install", "Select a template first.");
            return;
        }
        string baseUrl = getWorkflowTemplatesStoreURL();
        string id = workflowTemplateList[selectedWorkflow].id;
        auto content = fetchTemplateContent(baseUrl, id);
        if (!content)
        {
            uiMessage("Install", "Could not fetch template content.");
            return;
        }
        string errMsg;
        bool ok = installTemplateIntoRepo(getcwd(), content.filename, content.content, errMsg);
        if (ok)
            uiMessage("Install", "Installed " ~ content.filename ~ " into .github/workflows/");
        else
            uiMessage("Install failed", errMsg);
    }

    // --- Infra ----------------------------------------------------------------------

    private Widget buildInfra()
    {
        return Col(PageHeader("Infrastructure (IaC)", "Scope: " ~ getcwd()),
            Actions(Act("Refresh", () @trusted { refreshInfraAsync(); }),
                Act("Docs", () @trusted {
                    openUrlInBrowser("https://docs.devcentr.org/general-knowledge/latest/explanation/infrastructure/iac.html");
                })),
            loadingOr(infraLoad, infraError, infraPanel !is null ? infraPanel.build() : Muted(""), "infrastructure")).spacing(12);
    }

    // --- Install or add ---------------------------------------------------------------

    private Widget buildInstall()
    {
        return Col(PageHeader("Install or add", "Repo: " ~ getcwd()),
            InfoCard("Infrastructure as Code", "Bootstrap an OpenTofu root module in infra/ (main.tofu + variables.tofu).",
                PrimaryBtn("Add Infrastructure as Code (OpenTofu)", () @trusted { bootstrapOpenTofuHere(); }),
                Btn("Docs: Infrastructure as Code", () @trusted {
                    openUrlInBrowser("https://docs.devcentr.org/general-knowledge/latest/explanation/infrastructure/iac.html");
                })),
            InfoCard("Project technologies", "Frameworks and runtimes.",
                Btn("Add project technologies (frameworks, runtimes)", () @trusted {
                    uiMessage("Project technologies",
                        "Frameworks and runtimes will be available here. Use the sidebar to open Project Analysis or Infra.");
                }))).spacing(12);
    }

    void bootstrapOpenTofuHere()
    {
        string repo = getcwd();
        string infraDir = buildPath(repo, "infra");
        if (exists(infraDir) && isDir(infraDir))
        {
            uiMessage("Infra", "infra/ already exists. Use the Infra page to view it.");
            return;
        }
        mkdirRecurse(infraDir);
        string mainContent = `// OpenTofu root module. Add resources and modules here.
// See https://developer.opentofu.org/docs

resource "null_resource" "example" {
  triggers = {
    example = "bootstrap"
  }
}
`;
        string varsContent = `// Input variables for this OpenTofu configuration.

variable "example" {
  description = "Example variable"
  type        = string
  default     = "hello"
}
`;
        std.file.write(buildPath(infraDir, "main.tofu"), mainContent);
        std.file.write(buildPath(infraDir, "variables.tofu"), varsContent);
        uiMessage("Infra", "Created infra/ with main.tofu and variables.tofu. Open the Infra page to see it.");
    }

    // --- Stack Advisor ----------------------------------------------------------------

    /// Apply the saved Stack Advisor preview variant and persist later changes.

    private Widget buildAdvisor()
    {
        return Col(PageHeader("Stack Advisor",
            "Definitions sync from github.com/dev-centr/stack-advisor. Walk through each step; recommendations update as you select."),
            Row(Btn("Advisor settings…", () @trusted {
                showAdvisorSettingsDialog(dataRootPath, toolchainCache.remoteUrl, (string url) {
                    toolchainCache = new ToolchainAdvisorCache(buildPath(dataRootPath, "toolchain-advisor"), url);
                    syncAdvisorAsync(true, true);
                });
            }), IconLabelButton(&iconRefresh, "Refresh", () @trusted { syncAdvisorAsync(true, true); },
                ButtonVariant.secondary, advisorLoad == Load.loading)),
            loadingOr(advisorLoad, advisorError, advisorPanel !is null ? advisorPanel.build() : Muted(""),
                "Stack Advisor definitions")).spacing(12);
    }

    // --- Flutter ------------------------------------------------------------------------

    private Widget buildFlutter()
    {
        if (flutterPanel is null && !flutterError.length)
            mountFlutter();
        Widget[] kids = [PageHeader("Flutter",
            "Ecosystem management for Flutter. Community version managers are a bridge until the official entrypoint owns pinning and repair."),
            Row(Btn("Refresh", () @trusted { mountFlutter(); uiRebuild(); }))];
        if (flutterPanel is null)
        {
            kids ~= Alert("Could not load the Flutter definition", flutterError, AlertVariant.destructive);
            return Col(kids).spacing(12);
        }
        auto advisory = controlPlaneAdvisory(flutterDef, defaultTcpDocsUrl);
        if (advisory.id.valid)
            kids ~= advisory;
        kids ~= flutterPanel.build();
        return Col(kids).spacing(12);
    }

    // --- Settings -----------------------------------------------------------------------

    private void applyCodeRootPath(string nextRoot)
    {
        auto cleaned = nextRoot.strip;
        if (!cleaned.length)
            return;
        if (!exists(cleaned) || !isDir(cleaned))
        {
            uiMessage("Code root", "Folder does not exist:\n" ~ cleaned);
            return;
        }
        codeRoot = cleaned;
        if (settingsWin !is null)
            settingsWin.codeRootField = cleaned;
        uiSettings.codeRoot = cleaned;
        saveAppearanceSettings(dataRootPath, uiSettings);
        reposLoad = Load.idle;
        refreshReposAsync();
        rebuildAllWindows();
    }

    static string getHomeDir()
    {
        version (Windows)
        {
            // USERPROFILE is the real user profile (C:\Users\<name>).
            // HOMEDRIVE/HOMEPATH can point at a share/drive root (e.g. Z:\),
            // which would create a stray "Users/" tree relative to that root.
            string up = environment.get("USERPROFILE");
            if (up && up.length)
                return up;
            string la = environment.get("LOCALAPPDATA");
            if (la && la.length)
                return dirName(la);
            string drive = environment.get("HOMEDRIVE");
            string path = environment.get("HOMEPATH");
            if (drive && path)
                return buildPath(drive, path);
            return environment.get("HOME");
        }
        else
            return environment.get("HOME");
    }
}

private string elideRightText(string text, float maxWidthPx, float fontSize = 11f) @safe
{
    if (!text.length || measureText(text, fontSize, false) <= maxWidthPx)
        return text;
    if (maxWidthPx <= 0 || measureText("…", fontSize, false) > maxWidthPx)
        return "…";

    const dstring d = to!dstring(text);
    size_t lo = 0;
    size_t hi = d.length;
    while (lo < hi)
    {
        const mid = (lo + hi + 1) / 2;
        const cand = to!string(d[0 .. mid]) ~ "…";
        if (measureText(cand, fontSize, false) <= maxWidthPx)
            lo = mid;
        else
            hi = mid - 1;
    }
    return lo == 0 ? "…" : (to!string(d[0 .. lo]) ~ "…");
}

private string elideMiddlePath(string path, float maxWidthPx, float fontSize = 11f) @safe
{
    if (!path.length || measureText(path, fontSize, false) <= maxWidthPx)
        return path;
    if (maxWidthPx <= 0 || measureText("…", fontSize, false) > maxWidthPx)
        return "…";

    const dstring d = to!dstring(path);
    size_t rootEnd = 0;
    if (d.length >= 3 && d[1] == ':' && (d[2] == '\\' || d[2] == '/'))
        rootEnd = 3;
    else if (d.length >= 1 && (d[0] == '\\' || d[0] == '/'))
        rootEnd = 1;

    // Prefer keeping a recognizable drive/root prefix and trailing path segments when they fit.
    if (rootEnd > 0 && rootEnd < d.length)
    {
        const string rootPrefix = to!string(d[0 .. rootEnd]);
        string bestSeg;
        for (size_t i = rootEnd; i < d.length; i++)
        {
            if (d[i] == '\\' || d[i] == '/')
            {
                const cand = rootPrefix ~ "…" ~ to!string(d[i .. $]);
                if (measureText(cand, fontSize, false) <= maxWidthPx)
                {
                    bestSeg = cand;
                    break;
                }
            }
        }
        if (bestSeg.length)
            return bestSeg;
    }

    // Fallback: UTF-8-safe character-level middle truncation.
    size_t lo = 0;
    size_t hi = d.length;
    string best = "…";
    while (lo < hi)
    {
        const mid = (lo + hi + 1) / 2;
        size_t leftCount = mid / 2;
        if (rootEnd > 0 && mid >= rootEnd + 1 && leftCount < rootEnd)
            leftCount = rootEnd;
        const size_t rightCount = mid > leftCount ? mid - leftCount : 0;
        const cand = (leftCount + rightCount >= d.length)
            ? path
            : (to!string(d[0 .. leftCount]) ~ "…" ~ to!string(d[$ - rightCount .. $]));
        if (measureText(cand, fontSize, false) <= maxWidthPx)
        {
            best = cand;
            lo = mid;
        }
        else
            hi = mid - 1;
    }
    return best;
}

/// Last-resort crash report when the UI cannot start.
private void reportFatal(string what, string detail) nothrow
{
    logError(what ~ ": " ~ detail);
    version (Windows)
    {
        try
        {
            import core.sys.windows.windows : MessageBoxW, MB_OK, MB_ICONERROR;
            import std.utf : toUTF16z;

            auto msg = what ~ "\n\n" ~ detail ~ "\n\nLog: " ~ currentLogPath();
            MessageBoxW(null, msg.toUTF16z, "DevHome"w.ptr, MB_OK | MB_ICONERROR);
        }
        catch (Exception)
        {
        }
    }
    else
    {
        import core.stdc.stdio : fprintf, stderr;

        try
            fprintf(stderr, "%.*s: %.*s\n", cast(int) what.length, what.ptr, cast(int) detail.length, detail.ptr);
        catch (Exception)
        {
        }
    }
}

int main(string[] args)
{
    attachParentConsoleIfAny();
    try
        initDevCenterLogging(buildPath(DevCenterApp.getHomeDir(), ".dev-center"));
    catch (Exception e)
    {
        // Logging is best-effort; keep going.
    }
    logInfo("DevHome " ~ vibratoVersion ~ " starting: " ~ to!string(args));
    version (Windows)
    {
        // Let devcentr:// deep links (e.g. from Pathman GUI) reach this install.
        if (!args.canFind("--self-test") && !args.canFind("--headless-test"))
            ensureDeepLinkProtocolRegistered();
    }

    const bool headlessCli = args.canFind("--test-interactions")
        || args.canFind("--probe-test")
        || args.canFind("--self-test")
        || args.canFind("--bench")
        || args.canFind("--dump-tree")
        || args.canFind("--version")
        || args.canFind("-V")
        || {
            foreach (a; args)
                if (a.length > 13 && a[0 .. 13] == "--dump-shots=")
                    return true;
            return false;
        }();
    if (headlessCli)
        environment["APP_ESSENTIALS_SKIP_UPDATER"] = "1";
    try
        return runApp(args);
    catch (Throwable t)
    {
        if (headlessCli)
        {
            import std.stdio : stderr;

            logError("Headless CLI failed: " ~ t.msg ~ "\n" ~ t.info.toString());
            try
            {
                stderr.writeln("ERROR: ", t.msg);
                stderr.writeln(t.info.toString());
                stderr.flush();
            }
            catch (Exception)
            {
            }
            return 1;
        }
        reportFatal("DevHome failed to start", t.msg ~ "\n" ~ t.info.toString());
        return 1;
    }
}

private int runApp(string[] args)
{
    if (args.length >= 2 && isVibratoCliCommand(args[1]))
    {
        environment["APP_ESSENTIALS_SKIP_UPDATER"] = "1";
        return runVibratoCli(args);
    }

    auto la = parseLaunchArgs(args);
    if (args.length >= 2 && args[1] == "open")
    {
        la.mode = "open";
        if (args.length >= 3)
            la.path = args[2];
    }
    const specialized = la.mode == "new-file" || la.mode == "new-project" || la.mode == "new-installer"
        || la.mode == "emit-ci" || la.mode == "inplace-path";

    auto dc = new DevCenterApp();
    if (la.mode == "open" && la.path.length)
        dc.pendingOpenPath = la.path;
    if (la.mode == "helpers")
        dc.pendingOpenHelpers = true;
    foreach (a; args)
    {
        if (a == "--mode=helpers" || a == "vibrato://helpers" || a == "devcentr://helpers")
            dc.pendingOpenHelpers = true;
        else if (a.length > 9 && a[0 .. 9] == "--helper=")
        {
            dc.pendingOpenHelpers = true;
            dc.pendingHelperId = a[9 .. $];
        }
        else if (a.length > 18 && a[0 .. 18] == "vibrato://helpers/")
        {
            dc.pendingOpenHelpers = true;
            dc.pendingHelperId = a[18 .. $];
        }
        else if (a.length > 19 && a[0 .. 19] == "devcentr://helpers/")
        {
            dc.pendingOpenHelpers = true;
            dc.pendingHelperId = a[19 .. $];
        }
        else if ((a.length >= 23 && a[0 .. 23] == "devcentr://dependencies")
            || (a.length >= 22 && a[0 .. 22] == "vibrato://dependencies"))
        {
            dc.pendingDepsDeepLink = a;
        }
    }

    if (args.canFind("--version") || args.canFind("-V"))
    {
        import std.stdio : writeln;

        writeln("DevHome ", vibratoVersion);
        return 0;
    }
    if (args.canFind("--self-test"))
        return selfTest(dc);
    foreach (a; args)
        if (a.length > 13 && a[0 .. 13] == "--dump-shots=")
            return dumpVisualShotsCli(dc, a[13 .. $]);
    if (args.canFind("--bench"))
        return benchmarkCli(dc);
    if (args.canFind("--test-interactions"))
    {
        runInteractionRegressionChecks();
        return 0;
    }
    if (args.canFind("--probe-test"))
    {
        runProbeRegressionChecks();
        return 0;
    }
    if (args.canFind("--dump-tree"))
        return dumpTreeCli(dc);

    string probeUri = environment.get("VIBRATO_PROBE_URI");
    foreach (a; args)
        if (a.length > 8 && a[0 .. 8] == "--probe=")
            probeUri = a[8 .. $];

    version (Windows)
    {
        ui.host.win32.SingleInstanceGuard singleGuard;
        if (!specialized)
        {
            string launchPayload;
            if (dc.pendingOpenHelpers)
                launchPayload = dc.pendingHelperId.length ? ("helper:" ~ dc.pendingHelperId) : "helpers";
            else if (dc.pendingDepsDeepLink.length)
                launchPayload = "deps:" ~ dc.pendingDepsDeepLink;
            else if (dc.pendingOpenPath.length)
                launchPayload = "open:" ~ dc.pendingOpenPath;

            singleGuard = acquireDevHomeSingleInstance(launchPayload);
            if (singleGuard.alreadyRunning)
            {
                logInfo("DevHome is already running; activated existing window.");
                return 0;
            }
        }
        scope (exit)
            singleGuard.release();

        dc.host = new Win32Host(&dc.app);
        dc.host.onActivateFromSecondInstance = (string payload) @trusted {
            if (payload.length > 5 && payload[0 .. 5] == "open:")
            {
                dc.selectedRepoPath = payload[5 .. $];
                dc.showPage(Page.browse);
            }
            else if (payload.length > 7 && payload[0 .. 7] == "helper:")
            {
                dc.toolsTab = 3;
                dc.showPage(Page.tools);
                if (dc.helpersPanel !is null)
                    dc.helpersPanel.focusHelper(payload[7 .. $]);
            }
            else if (payload == "helpers")
            {
                dc.toolsTab = 3;
                dc.showPage(Page.tools);
            }
            else if (payload.length > 5 && payload[0 .. 5] == "deps:")
            {
                dc.ensureDepsPanel();
                dc.depsPanel.handleDeepLink(payload[5 .. $]);
                dc.showPage(Page.dependencies);
            }
            dc.app.requestRebuild();
            dc.host.invalidate();
        };
        setUiHost(dc.host);
        registerDefaultFontSetter(&setDefaultUiFont);
        setDefaultUiFont(dc.uiSettings.uiFontFamily);
        dc.app.dew.renderPolicy.fontSmoothing = parseFontSmoothingMode(dc.uiSettings.fontSmoothing);
        dc.app.dew.renderPolicy.vectorSmoothing = parseVectorSmoothingMode(dc.uiSettings.vectorSmoothing);
        setGdiFontSmoothing(dc.app.dew.renderPolicy.fontSmoothing);
        dc.applyScrollbarStyle();
        dc.app.init((ref UiBuilder ui) @trusted => dc.buildRoot(ui));
        dc.wireHelpOverlay();
        dc.initNavigation();
        dc.initThemeSync();
        auto initToks = dc.themeSync.resolveCurrentTokens(dc.isDark);
        dc.themePref = dc.themeSync.store.global.mode == ThemeSyncMode.system ? "system"
            : (dc.themeSync.store.global.mode == ThemeSyncMode.dark ? "dark" : "light");
        dc.darkOverride = (dc.themePref != "system");
        dc.app.theme.setTokens(initToks, dc.isDark ? ThemeMode.dark : ThemeMode.light, 0f);
        dc.app.dew.windowBackground = initToks.colors.windowBackground;
        dc.host.syncWindowBackground(initToks.colors.windowBackground);
        dc.host.onTick = () { dc.tick(); };
        dc.host.onCustomMessage = (uint msg, size_t wp, ptrdiff_t lp) @trusted {
            return dc.themeSync !is null && dc.themeSync.handleWin32Message(msg, wp, lp);
        };
        dc.host.onThemeAnimationState = (bool anim) @trusted {
            if (dc.themeSync !is null)
                dc.themeSync.updateAnimationState(anim);
        };
        dc.host.onSystemTheme = (bool dark) {
            if (dc.themePref != "system")
                return;
            dc.darkOverride = false;
            dc.applyTheme(dark, true);
        };
        dc.host.onZoomChanged = (float z) {
            dc.uiSettings.uiZoom = z;
            saveAppearanceSettings(dc.dataRootPath, dc.uiSettings);
        };
        dc.host.onAnimTick = (float dtMs) {
            return dc.tickExtraAnimations(dtMs);
        };
        dc.host.onPostLayout = () {
            if (!dc.deepLink.pendingScroll)
                return false;
            dc.deepLink.pendingScroll = false;
            const svId = scrollAreaNodeId("page");
            float sy = scrollOffset("page");
            if (svId.valid && resolveDeepLinkScroll(dc.app.dew.ui.store, svId, dc.deepLink.targetId, sy))
            {
                setScrollOffset("page", sy);
                return true;
            }
            return false;
        };
        dc.host.shouldRebuildOnResize = (float pw, float ph, float nw, float nh) @trusted {
            return dc.shouldRebuildForResize(pw, ph, nw, nh);
        };
        dc.host.onKeyPre = (KeyEvent ev) {
            if (ev.key == "Escape" && topModal() !is null && !dc.standalone)
            {
                closeModal();
                return true;
            }
            if (dc.settingsDocked && dc.settingsWin !is null && dc.settingsWin.handleKey(ev, false, &dc.app))
                return true;
            if (ev.key == "F5")
            {
                dc.showPage(dc.page);
                return true;
            }
            if (ev.ctrl && ev.key == ",")
            {
                dc.openSettingsWindow();
                return true;
            }
            if (ev.phase == KeyPhase.Down && ev.ctrl && ev.shift
                && (ev.key == "B" || ev.key == "b"))
            {
                dc.reportIssue();
                return true;
            }
            return false;
        };
        dc.host.onClosed = () @trusted {
            if (dc.probeHost !is null)
            {
                dc.probeHost.stop();
                dc.probeHost = null;
            }
            if (dc.settingsWin !is null)
                dc.settingsWin.close();
            if (dc.fontBrowserWin !is null)
                dc.fontBrowserWin.close();
        };
        const title = specialized ? specializedModeTitle(la) : "DevHome";
        if (!dc.host.create(title, specialized ? 760 : 1280, specialized ? 620 : 820, WindowChromeMode.native_))
        {
            reportFatal("DevHome could not create its window", "See the log for the Win32 error.");
            return 1;
        }
        if (dc.themeSync !is null)
            dc.themeSync.attachWindow(cast(void*) dc.host.hwnd);
        dc.host.themeChanged(dc.isDark);
        {
            string startupIco;
            dc.applyWindowIconsNow(dc.uiSettings.appIconId.length ? dc.uiSettings.appIconId : "current", startupIco);
        }
        if (specialized)
        {
            if (la.path.length == 0)
                la.path = getcwd();
            runSpecializedMode(la);
            dc.standalone = true;
        }
        dc.host.show();
        if (dc.pendingWhatsNew && !specialized)
            dc.presentWhatsNewWindow();
        signalAppReadyFromArgs(args);
        if (!specialized)
        {
            string[] warmPaths;
            foreach (k, v; dc.suiteExePaths)
                warmPaths ~= v;
            warmBinaryCacheAsync(warmPaths);
        }
        if (probeUri.length)
        {
            static if (uiRemoteControlEnabled)
            {
                try
                {
                    auto bridge = makeVibratoProbeBridge(dc, true);
                    dc.probeHost = new VibratoProbeHost(bridge.makeService());
                    const bound = dc.probeHost.start(probeUri);
                    logInfo("DevHome UI probe listening on " ~ bound);
                }
                catch (Exception ex)
                {
                    logWarning("Failed to start DevHome UI probe on " ~ probeUri ~ ": " ~ ex.msg);
                }
            }
            else
                logWarning("Ignoring --probe=" ~ probeUri ~ " (remote control disabled by DewNoRemote/ProtorpcNoNetwork)");
        }
        scope (exit)
        {
            if (dc.settingsWin !is null)
                dc.settingsWin.dispose();
            dc.stopLiveWatchers();
            if (dc.probeHost !is null)
            {
                dc.probeHost.stop();
                dc.probeHost = null;
            }
        }
        if (!specialized)
        {
            dc.registerSelfInUniConfig();
            dc.startLiveWatchers();
            dc.startBackgroundWork();
            version (Windows)
            {
                if (dc.host !is null && dc.host.hwnd !is null)
                {
                    dc.ensureSettingsController();
                    dc.settingsWin.prewarm(dc.host.hwnd);
                }
            }
        }
        return dc.host.run();
    }
    else
        return selfTest(dc);
}

private int dumpTreeCli(DevCenterApp dc)
{
    import std.stdio : writeln;
    import ui.host.headless : HeadlessHost;
    import dew.inspect : auditLayout, dumpTree;

    auto host = new HeadlessHost();
    setUiHost(host);
    setTextMeasure(&defaultTextMeasure);
    dc.app.init((ref UiBuilder ui) @trusted => dc.buildRoot(ui));
    dc.wireHelpOverlay();
    dc.initNavigation();
    dc.app.dew.resize(1280, 820);
    dc.app.rebuild();
    fixIntrinsicSizes(dc.app.dew.ui.store, dc.app.dew.root);
    layoutTree(dc.app.dew.ui.store, dc.app.dew.root, dc.app.dew.width, dc.app.dew.height);
    dc.app.frame(0);
    writeln(dumpTree(dc.app.dew.ui.store, dc.app.dew.root));
    auto issues = auditLayout(dc.app.dew.ui.store, dc.app.dew.root, dc.app.dew.list);
    writeln("Audit issues: ", issues.length);
    foreach (ref iss; issues)
        writeln("  [", iss.kind, "] ", iss.detail, " text=", iss.text);
    return 0;
}

/// Build every page and dialog without a window (`--self-test`, and the default on
/// non-Windows hosts). Background loads are pumped until they settle, and `dew.inspect.auditLayout`
/// checks every rendered screen for text overflow, cramped padding, or parent clipping.
/// Render offscreen Win32 GDI PNG screenshots for Light/Dark and 100%/150% DPI inspection.
private int dumpVisualShotsCli(DevCenterApp dc, string outDir) @trusted
{
    import std.file : mkdirRecurse, write;
    import std.path : buildPath;
    import std.stdio : writeln;
    import dew.screenshot : encodeRgbaToPng;
    import ui.host.headless : HeadlessHost;

    if (!exists(outDir))
        mkdirRecurse(outDir);

    auto host = new HeadlessHost();
    setUiHost(host);
    version (Windows)
    {
        loadBundledFonts();
        setDefaultUiFont(dc.uiSettings.uiFontFamily);
        installGdiTextMeasure();
        auto backend = new GdiBackend();
        dc.app.dew.backend = backend;
    }
    else
    {
        setTextMeasure(&defaultTextMeasure);
    }

    dc.app.dew.setUserZoom(1.0f);
    dc.app.init((ref UiBuilder ui) @trusted => dc.buildRoot(ui));
    dc.wireHelpOverlay();
    dc.initNavigation();

    void snap(string name, size_t targetPage, bool dark, float scale, float logW = 1280f, float logH = 820f)
    {
        dc.page = targetPage;
        dc.isDark = dark;
        dc.app.theme.reset(dark ? ThemeMode.dark : ThemeMode.light);
        dc.app.dew.contentScale = ScaleFactor(scale, scale);
        version (Windows)
            setGdiMeasureScale(dc.app.dew.effectiveScale().x);
        host.width = logW;
        host.height = logH;
        dc.app.dew.resize(logW, logH);
        dc.app.rebuild();
        fixIntrinsicSizes(dc.app.dew.ui.store, dc.app.dew.root);
        layoutTree(dc.app.dew.ui.store, dc.app.dew.root, logW, logH);
        clampScrollAreas(dc.app.dew.ui.store);
        layoutTree(dc.app.dew.ui.store, dc.app.dew.root, logW, logH);
        dc.app.markLayoutValid();
        version (Windows)
            backend.clearColor = dc.app.theme.current.colors.windowBackground;
        dc.app.frame(0);
        version (Windows)
        {
            ubyte[] rgba;
            uint pw, ph;
            if (backend.captureRgba(rgba, pw, ph))
            {
                auto png = encodeRgbaToPng(rgba, pw, ph);
                auto path = buildPath(outDir, name);
                write(path, png);
                writeln("shot: ", path, " (", pw, "x", ph, ")");
            }
        }
    }

    dc.sidebarCollapsed = false;
    snap("devhome_home_dark_100.png", Page.home, true, 1.0f);
    snap("devhome_home_light_100.png", Page.home, false, 1.0f);
    snap("devhome_home_wide_100.png", Page.home, true, 1.0f, 1600f, 820f);
    snap("devhome_home_narrow_100.png", Page.home, true, 1.0f, 860f, 820f);
    snap("devhome_home_light_150.png", Page.home, false, 1.5f);
    snap("devhome_small_720x480_dark_100.png", Page.home, true, 1.0f, 720f, 480f);
    snap("devhome_small_900x520_light_100.png", Page.home, false, 1.0f, 900f, 520f);

    // Collapsed sidebar launcher focus shot
    dc.sidebarCollapsed = true;
    snap("devhome_home_collapsed_dark_100.png", Page.home, true, 1.0f);
    dc.sidebarCollapsed = false;

    // Nested Tools -> DevCentr Suite & Helpers
    dc.toolsTab = 0;
    snap("devhome_tools_suite_dark_100.png", Page.tools, true, 1.0f);
    dc.toolsTab = 3;
    snap("devhome_helpers_dark_100.png", Page.tools, true, 1.0f);
    dc.toolsTab = 0;

    // Environments -> Stack Advisor & Labs
    {
        auto bundled = ToolchainAdvisorPanel.loadBundledCatalog();
        dc.advisorPanel = new ToolchainAdvisorPanel(bundled);
        dc.advisorLoad = Load.ready;
    }
    dc.envTab = 0;
    snap("devhome_env_advisor_dark_100.png", Page.environments, true, 1.0f, 1500f, 1100f);
    dc.envTab = 3;
    snap("devhome_env_labs_light_100.png", Page.environments, false, 1.0f);
    dc.envTab = 0;

    // Docked Settings inside DevHome under Breadcrumb
    dc.ensureSettingsController();
    dc.settingsDocked = true;
    dc.nav.selectBranch(DevHomeNavNode(NavNodeKind.settings, Page.home), "Settings");
    dc.settingsWin.selectTopic(SettingsTopic.appearance);
    snap("devhome_docked_settings_dark_100.png", Page.home, true, 1.0f);
    dc.settingsDocked = false;

    // Separate Settings window screenshots (Light, Dark, What's new, Global Search, Narrow 760x520)
    void snapSettings(string name, SettingsTopic topic, bool dark, string globalQ = "", string subQ = "",
        float swW = 1040f, float swH = 720f)
    {
        dc.ensureSettingsController();
        auto sw = dc.settingsWin;
        sw.testForceRimlessChrome = true;
        sw.globalSearch = globalQ;
        sw.selectTopic(topic);
        sw.subpageSearch[cast(size_t) topic] = subQ;
        sw.showAllSearchResults = globalQ.length > 0;
        sw.app.theme.reset(dark ? ThemeMode.dark : ThemeMode.light);
        sw.app.dew.contentScale = ScaleFactor(1.0f, 1.0f);
        version (Windows)
            setGdiMeasureScale(1.0f);
        sw.app.dew.backend = backend;
        host.width = swW;
        host.height = swH;
        sw.app.dew.resize(swW, swH);
        sw.app.rebuild();
        fixIntrinsicSizes(sw.app.dew.ui.store, sw.app.dew.root);
        layoutTree(sw.app.dew.ui.store, sw.app.dew.root, swW, swH);
        clampScrollAreas(sw.app.dew.ui.store);
        layoutTree(sw.app.dew.ui.store, sw.app.dew.root, swW, swH);
        sw.app.markLayoutValid();
        version (Windows)
            backend.clearColor = sw.app.theme.current.colors.windowBackground;
        sw.app.frame(0);
        version (Windows)
        {
            ubyte[] rgba;
            uint pw, ph;
            if (backend.captureRgba(rgba, pw, ph))
            {
                auto png = encodeRgbaToPng(rgba, pw, ph);
                auto path = buildPath(outDir, name);
                write(path, png);
                writeln("shot: ", path, " (", pw, "x", ph, ")");
            }
        }
    }

    snapSettings("devhome_settings_light_100.png", SettingsTopic.updates, false);
    snapSettings("devhome_settings_dark_100.png", SettingsTopic.updates, true);
    snapSettings("devhome_settings_appearance_dark_100.png", SettingsTopic.appearance, true);
    snapSettings("devhome_settings_rendering_dark_100.png", SettingsTopic.rendering, true);
    snapSettings("devhome_settings_whatsnew_dark_100.png", SettingsTopic.whatsNew, true);
    snapSettings("devhome_settings_search_light_100.png", SettingsTopic.workspace, false, "font");
    snapSettings("devhome_settings_narrow_workspace.png", SettingsTopic.workspace, true, "", "", 760f, 520f);
    snapSettings("devhome_settings_narrow_appearance.png", SettingsTopic.appearance, true, "", "", 760f, 520f);
    snapSettings("devhome_settings_narrow_rendering.png", SettingsTopic.rendering, true, "", "", 760f, 520f);
    snapSettings("devhome_settings_narrow_rendering.png", SettingsTopic.rendering, true, "", "", 760f, 520f);
    snapSettings("devhome_settings_narrow_updates.png", SettingsTopic.updates, true, "", "", 760f, 520f);

    return 0;
}

private int benchmarkCli(DevCenterApp dc) @trusted
{
    import core.time : MonoTime;
    import std.stdio : writeln;
    import ui.host.headless : HeadlessHost;

    auto host = new HeadlessHost();
    setUiHost(host);
    version (Windows)
    {
        loadBundledFonts();
        setDefaultUiFont(dc.uiSettings.uiFontFamily);
        installGdiTextMeasure();
        auto cpu = new GdiBackend();
        dc.app.dew.backend = cpu;
    }
    else
    {
        setTextMeasure(&defaultTextMeasure);
    }

    dc.app.init((ref UiBuilder ui) @trusted => dc.buildRoot(ui));
    dc.wireHelpOverlay();
    dc.initNavigation();
    dc.page = Page.home;
    dc.isDark = true;
    dc.app.theme.reset(ThemeMode.dark);
    dc.app.dew.resize(1280, 820);
    dc.app.rebuild();
    fixIntrinsicSizes(dc.app.dew.ui.store, dc.app.dew.root);
    layoutTree(dc.app.dew.ui.store, dc.app.dew.root, 1280, 820);
    dc.app.markLayoutValid();
    version (Windows)
        cpu.clearColor = dc.app.theme.current.colors.windowBackground;
    dc.app.frame(0); // Warm caches (steady-state benchmark)

    const s0 = MonoTime.currTime;
    foreach (f; 0 .. 60)
    {
        dc.app.wheel(wheelEvent(640f, 400f, 0f, (f % 2 == 0) ? -1.0f : 1.0f));
        dc.app.frame(0);
    }
    const scrollMs = cast(double)(MonoTime.currTime - s0).total!"usecs" / 1000.0 / 60.0;

    const r0 = MonoTime.currTime;
    float prevW = 1280.0f;
    float prevH = 820.0f;
    foreach (f; 0 .. 30)
    {
        const float w = 1100.0f + (f % 15) * 32.0f;
        dc.app.dew.resize(w, 820.0f);
        if (dc.shouldRebuildForResize(prevW, prevH, w, 820.0f))
        {
            dc.app.rebuild();
            fixIntrinsicSizes(dc.app.dew.ui.store, dc.app.dew.root);
        }
        prevW = w;
        layoutTree(dc.app.dew.ui.store, dc.app.dew.root, w, 820.0f);
        dc.app.markLayoutValid();
        dc.app.frame(0);
    }
    const resizeMs = cast(double)(MonoTime.currTime - r0).total!"usecs" / 1000.0 / 30.0;

    const r2_0 = MonoTime.currTime;
    foreach (f; 0 .. 30)
    {
        const float w = 1020.0f + (f % 15) * 30.0f;
        const float h = 680.0f + (f % 10) * 26.0f;
        dc.app.dew.resize(w, h);
        if (dc.shouldRebuildForResize(prevW, prevH, w, h))
        {
            dc.app.rebuild();
            fixIntrinsicSizes(dc.app.dew.ui.store, dc.app.dew.root);
        }
        prevW = w;
        prevH = h;
        layoutTree(dc.app.dew.ui.store, dc.app.dew.root, w, h);
        dc.app.markLayoutValid();
        dc.app.frame(0);
    }
    const resize2Ms = cast(double)(MonoTime.currTime - r2_0).total!"usecs" / 1000.0 / 30.0;
    writeln("VIBRATO_BENCH cpu_scroll_ms_per_frame=", scrollMs,
        " cpu_resize_ms_per_frame=", resizeMs,
        " cpu_resize_2axis_ms_per_frame=", resize2Ms);

    version (Windows)
    {
        auto winHost = new Win32Host(&dc.app);
        setUiHost(winHost);
        if (winHost.create("DevHome Bench", 1280, 820, WindowChromeMode.native_))
        {
            dc.app.scrollbars.smoothWheelEnabled = false;
            dc.app.dew.resize(1280, 820);
            dc.app.rebuild();
            fixIntrinsicSizes(dc.app.dew.ui.store, dc.app.dew.root);
            layoutTree(dc.app.dew.ui.store, dc.app.dew.root, 1280, 820);
            dc.app.markLayoutValid();
            dc.app.frame(0); // Warm GPU caches

            const g0 = MonoTime.currTime;
            foreach (f; 0 .. 60)
            {
                dc.app.wheel(wheelEvent(640f, 400f, 0f, (f % 2 == 0) ? -1.0f : 1.0f));
                dc.app.frame(0);
            }
            const gpuScrollMs = cast(double)(MonoTime.currTime - g0).total!"usecs" / 1000.0 / 60.0;

            const gr0 = MonoTime.currTime;
            float gPrevW = 1280.0f;
            float gPrevH = 820.0f;
            foreach (f; 0 .. 30)
            {
                const float w = 1100.0f + (f % 15) * 32.0f;
                dc.app.dew.resize(w, 820.0f);
                if (dc.shouldRebuildForResize(gPrevW, gPrevH, w, 820.0f))
                {
                    dc.app.rebuild();
                    fixIntrinsicSizes(dc.app.dew.ui.store, dc.app.dew.root);
                }
                gPrevW = w;
                layoutTree(dc.app.dew.ui.store, dc.app.dew.root, w, 820.0f);
                dc.app.markLayoutValid();
                dc.app.frame(0);
            }
            const gpuResizeMs = cast(double)(MonoTime.currTime - gr0).total!"usecs" / 1000.0 / 30.0;

            const gr2_0 = MonoTime.currTime;
            foreach (f; 0 .. 30)
            {
                const float w = 1020.0f + (f % 15) * 30.0f;
                const float h = 680.0f + (f % 10) * 26.0f;
                dc.app.dew.resize(w, h);
                if (dc.shouldRebuildForResize(gPrevW, gPrevH, w, h))
                {
                    dc.app.rebuild();
                    fixIntrinsicSizes(dc.app.dew.ui.store, dc.app.dew.root);
                }
                gPrevW = w;
                gPrevH = h;
                layoutTree(dc.app.dew.ui.store, dc.app.dew.root, w, h);
                dc.app.markLayoutValid();
                dc.app.frame(0);
            }
            const gpuResize2Ms = cast(double)(MonoTime.currTime - gr2_0).total!"usecs" / 1000.0 / 30.0;
            writeln("VIBRATO_BENCH active_renderer=", winHost.rendererKind(),
                " active_scroll_ms_per_frame=", gpuScrollMs,
                " active_resize_ms_per_frame=", gpuResizeMs,
                " active_resize_2axis_ms_per_frame=", gpuResize2Ms);
        }
    }
    return 0;
}

private int selfTest(DevCenterApp dc)
{
    import core.thread : Thread;
    import core.time : Duration, msecs, MonoTime, seconds;
    import std.algorithm : sort;
    import std.stdio : writeln, stdout;
    import ui.host.headless : HeadlessHost;
    import dew.inspect : auditLayout, LayoutIssueKind;

    auto host = new HeadlessHost();
    setUiHost(host);
    setTextMeasure(&defaultTextMeasure);
    dc.app.init((ref UiBuilder ui) @trusted => dc.buildRoot(ui));
    dc.wireHelpOverlay();
    dc.initNavigation();
    dc.app.dew.resize(1280, 820);

    int failures;
    int layoutIssueCount;
    void render(string what)
    {
        dc.app.rebuild();
        fixIntrinsicSizes(dc.app.dew.ui.store, dc.app.dew.root);
        layoutTree(dc.app.dew.ui.store, dc.app.dew.root, dc.app.dew.width, dc.app.dew.height);
        if (dc.deepLink.pendingScroll)
        {
            const svId = scrollAreaNodeId("page");
            float sy = scrollOffset("page");
            if (svId.valid && resolveDeepLinkScroll(dc.app.dew.ui.store, svId, dc.deepLink.targetId, sy))
            {
                setScrollOffset("page", sy);
                layoutTree(dc.app.dew.ui.store, dc.app.dew.root, dc.app.dew.width, dc.app.dew.height);
            }
            dc.deepLink.pendingScroll = false;
        }
        if (clampScrollAreas(dc.app.dew.ui.store))
            layoutTree(dc.app.dew.ui.store, dc.app.dew.root, dc.app.dew.width, dc.app.dew.height);
        dc.app.frame(0);
        const nodes = dc.app.dew.ui.store.length;
        auto issues = auditLayout(dc.app.dew.ui.store, dc.app.dew.root, dc.app.dew.list);
        if (dc.lastBuildError.length)
        {
            failures++;
            writeln("FAIL  ", what, ": ", dc.lastBuildError);
        }
        else if (issues.length)
        {
            layoutIssueCount += cast(int) issues.length;
            writeln("LAYOUT ISSUE (", issues.length, ") on ", what);
            foreach (ref iss; issues)
            {
                const pId = iss.node.valid ? dc.app.dew.ui.store[iss.node].parent : NodeId.init;
                string pInfo = pId.valid
                    ? format("parent=%s(%s,%.1f,%.1f,%.1fx%.1f,anchor=%s)", pId.index,
                        dc.app.dew.ui.store[pId].kind,
                        dc.app.dew.ui.store[pId].x, dc.app.dew.ui.store[pId].y,
                        dc.app.dew.ui.store[pId].w, dc.app.dew.ui.store[pId].h,
                        dc.app.dew.ui.store[pId].anchorId)
                    : "parent=none";
                writeln("      ", iss.kind, " node=", iss.node.index, "(", iss.nodeKind, ",",
                    iss.x, ",", iss.y, ",", iss.w, "x", iss.h, ") ", pInfo, ": ", iss.detail,
                    " text=\"", iss.text, "\"");
            }
        }
        else
            writeln("ok    ", what, " (", nodes, " nodes)");
        stdout.flush();
    }

    void pump(Duration limit = 45.seconds)
    {
        const deadline = MonoTime.currTime + limit;
        while (MonoTime.currTime < deadline)
        {
            host.drain();
            dc.tick();
            if (uiPendingTasks() == 0)
            {
                Thread.sleep(50.msecs);
                if (host.drain() == 0 && uiPendingTasks() == 0)
                    break;
            }
            Thread.sleep(50.msecs);
        }
        if (uiPendingTasks() > 0)
            writeln("      (", uiPendingTasks(), " background task(s) still running)");
    }

    writeln("DevHome ", vibratoVersion, " self-test (headless, 1280x820)");
    foreach (p; 0 .. pageLabels.length)
    {
        dc.showPage(p);
        render(pageLabels[p] ~ " (loading)");
        pump();
        render(pageLabels[p]);
    }
    // Browse with a selected repository (all 5 nested tabs).
    if (dc.allRepos.length)
    {
        dc.page = Page.browse;
        dc.selectedRepoPath = dc.allRepos[0].fullPath;
        static immutable string[5] repoTabNames = ["Overview", "Analysis", "Terminal", "Workflows", "Infra"];
        foreach (tab; 0 .. 5)
        {
            dc.repoTab = tab;
            render("Browse › " ~ dc.selectedRepoPath ~ " › " ~ repoTabNames[tab]);
            pump(10.seconds);
            render("Browse › " ~ repoTabNames[tab] ~ " settled");
        }
        dc.repoTab = 0;
    }
    // Nested Tools & Environments sub-tabs.
    dc.page = Page.tools;
    foreach (tab; 0 .. 4)
    {
        dc.toolsTab = tab;
        render("Tools › tab " ~ to!string(tab));
        pump(10.seconds);
    }
    dc.toolsTab = 0;
    dc.page = Page.environments;
    foreach (tab; 0 .. 4)
    {
        dc.envTab = tab;
        render("Environments › tab " ~ to!string(tab));
        pump(10.seconds);
    }
    dc.envTab = 0;
    // Separate Settings window: render every topic, global search, per-subpage search, and deep-link!
    dc.ensureSettingsController();
    auto sw = dc.settingsWin;
    sw.testForceRimlessChrome = true;
    sw.app.dew.resize(1040, 720);
    host.width = 1040;
    host.height = 720;
    void renderSettings(string what)
    {
        sw.app.rebuild();
        fixIntrinsicSizes(sw.app.dew.ui.store, sw.app.dew.root);
        layoutTree(sw.app.dew.ui.store, sw.app.dew.root, 1040, 720);
        if (clampScrollAreas(sw.app.dew.ui.store))
            layoutTree(sw.app.dew.ui.store, sw.app.dew.root, 1040, 720);
        sw.app.frame(0);
        auto issues = auditLayout(sw.app.dew.ui.store, sw.app.dew.root, sw.app.dew.list);
        if (sw.lastBuildError.length)
        {
            failures++;
            writeln("FAIL  ", what, ": ", sw.lastBuildError);
        }
        else if (issues.length)
        {
            layoutIssueCount += cast(int) issues.length;
            writeln("LAYOUT ISSUE (", issues.length, ") on ", what);
            foreach (ref iss; issues)
                writeln("      ", iss.kind, ": ", iss.detail, " text=\"", iss.text, "\"");
        }
        else
            writeln("ok    ", what, " (", sw.app.dew.ui.store.length, " nodes)");
        stdout.flush();
    }
    foreach (t; 0 .. settingsTopicCount)
    {
        sw.globalSearch = "";
        sw.selectTopic(cast(SettingsTopic) t);
        renderSettings("Settings window › " ~ settingsTopics[t].label);
    }
    sw.globalSearch = "update";
    sw.showAllSearchResults = true;
    renderSettings("Settings window › Global search 'update'");
    sw.globalSearch = "";
    sw.selectTopic(SettingsTopic.updates);
    sw.subpageSearch[cast(size_t) SettingsTopic.updates] = "log";
    renderSettings("Settings window › Updates subpage filter 'log'");
    sw.subpageSearch[cast(size_t) SettingsTopic.updates] = "";
    sw.open("updates.vibrato", null, false);
    assert(sw.activeTopic == SettingsTopic.updates);
    assert(sw.deepLink.isHighlighted("updates.vibrato"));
    renderSettings("Settings window › Deep-link updates.vibrato");
    host.width = 1280;
    host.height = 820;

    // Navigation back/forward on main window
    assert(dc.app.pointer(mouseBack(20, 20)));
    render("Nav back via mouseBack");
    assert(dc.app.pointer(mouseForward(20, 20)));
    render("Nav forward via mouseForward");

    // Theme switch.
    dc.applyTheme(!dc.isDark, false);
    render("Overview (theme toggled)");
    dc.applyTheme(!dc.isDark, false);

    // Feedback modal with pre-captured screenshot.
    showFeedbackModal(dc.dataRootPath, "Overview");
    render("Dialog Feedback (with screenshot)");
    while (topModal() !is null)
        closeModal();

    // Dialogs.
    import modules.appearance.settings;
import modules.appearance.fonts;
import modules.appearance.font_install;
import modules.appearance.font_preview : FontPreviewPanel;
import modules.appearance.font_rpc_bridge : DetectedFontBlock, detectFontBlocksInRepo,
    FontRpcBridgeCallbacks, FontRpcBridgeServer;
import modules.uniconfig.launch : openUniConfigHome;
import ui.font_browser_window : FontBrowserBindings, FontBrowserWindowController;
import modules.scripting.lab : ScriptingLabPanel;
import modules.storage.model : formatBytes, StorageFinding, StorageSeverity, StorageThresholds, VolumeUsage;
import modules.storage.ui : StorageMonitorPanel;
import modules.storage.volume : probeVolumeUsage, storageSeverityBadge;
import modules.infra.pkgpublish_notify : loadPkgPublishLiveStatus, pkgPublishBannerHeadline,
    PkgPublishLiveNotification, pkgPublishTileBadge, shouldShowPkgPublishBanner, triggerPkgPublishNextDetached;
import modules.cli.agent_cli : isVibratoCliCommand, runVibratoCli;
import modules.appearance.settings_dialog : showAppearanceSettingsDialog;
import modules.feedback.dialog : showFeedbackModal;
    import modules.content_create.installer_create : showNewInstallerDialog;
    import modules.content_create.project_create : showNewProjectDialog;
    import modules.content_create.ui : showNewFileLauncher;
    import modules.repo_tools.git_attributes_helper : showGitAttributesLocationsDialog;
    import modules.repo_tools.git_viewer_widget : showGitViewer;
    import modules.repo_tools.gitignore_viewer_widget : showGitignoreViewer;
    import modules.repo_tools.repo_init : showRepoInitDialog;
    import modules.vcs.git_performance_dialog : showGitPerformanceDialog;

    const repo = dc.selectedRepoPath.length ? dc.selectedRepoPath : getcwd();
    CreateContentOptions opts;
    opts.repoPath = repo;
    void delegate()[string] dialogs = [
        "Appearance": () { showAppearanceSettingsDialog(dc.dataRootPath); },
        "Create content": () { showCreateContentMenu(opts); },
        "New file": () { showNewFileLauncher(opts); },
        "New project": () { showNewProjectDialog(repo); },
        "New installer": () { showNewInstallerDialog(repo, false); },
        "Repo init": () { showRepoInitDialog(repo, dc.installer); },
        "Gitignore viewer": () { showGitignoreViewer(repo, dc.installer); },
        "Git GUI selector": () { showGitGuiSelectorDialog(repo, dc.repoTools); },
        "Git viewer": () { showGitViewer(repo); },
        "Git performance": () { showGitPerformanceDialog(); },
        ".gitattributes": () { showGitAttributesLocationsDialog(repo); },
    ];
    foreach (name; dialogs.keys.sort)
    {
        dialogs[name]();
        render("Dialog " ~ name ~ " (opening)");
        pump(20.seconds);
        render("Dialog " ~ name);
        while (topModal() !is null)
            closeModal();
    }
    pump(5.seconds);
    runInteractionRegressionChecks();
    const totalFails = failures + layoutIssueCount;
    writeln(totalFails ? "SELF-TEST FAILED: " : "SELF-TEST PASSED: ", failures, " failing screen(s), ",
        layoutIssueCount, " layout issue(s); ", host.messages.length, " message box(es) shown");
    foreach (m; host.messages)
        writeln("      message: ", m.length > 160 ? m[0 .. 160] ~ "…" : m);
    stdout.flush();
    logInfo("Self-test finished with " ~ to!string(failures) ~ " failure(s) and " ~ to!string(layoutIssueCount) ~ " layout issue(s)");
    import core.stdc.stdlib : _Exit;
    _Exit(totalFails ? 2 : 0);
    return totalFails ? 2 : 0;
}

private void runInteractionRegressionChecks() @trusted
{
    import ui.host.headless : HeadlessHost;

    auto host = new HeadlessHost();
    host.width = 1280;
    host.height = 620;
    setUiHost(host);
    setTextMeasure(&defaultTextMeasure);
    auto dc = new DevCenterApp();
    dc.app.dew.setUserZoom(1.0f);
    dc.testForceRimlessChrome = true;
    dc.app.init((ref UiBuilder ui) @trusted => dc.buildRoot(ui));
    dc.wireHelpOverlay();
    dc.initNavigation();
    dc.app.dew.resize(1280, 620);
    dc.app.rebuild();
    fixIntrinsicSizes(dc.app.dew.ui.store, dc.app.dew.root);
    layoutTree(dc.app.dew.ui.store, dc.app.dew.root, 1280, 620);
    dc.app.frame(0);

    // 1. Close button ('X') has NO red fill at rest, and shows red (#E81123) only when hovered
    bool hasCloseRed()
    {
        foreach (ref cmd; dc.app.dew.list.cmds)
            if ((cmd.op == DrawOp.FillRect || cmd.op == DrawOp.FillRoundedRect)
                && cmd.x >= 1220.0f && cmd.y <= 36.0f
                && cmd.color.r == 0xE8 && cmd.color.g == 0x11 && cmd.color.b == 0x23)
                return true;
        return false;
    }
    assert(!hasCloseRed(), "Close button must not show red background at rest");
    dc.app.pointer(mouseMove(1264, 14, false));
    dc.app.frame(0);
    assert(hasCloseRed(), "Close button must show #E81123 red background when hovered");
    dc.app.pointer(mouseMove(200, 200, false));
    dc.app.frame(0);
    assert(!hasCloseRed(), "Close button red background must clear on hover exit");

    // 2. Clicking Tools tab keeps focus strictly on "nav:tools" across page switch
    float toolsX = 0, toolsY = 0;
    bool foundTools;
    foreach (ref n; dc.app.dew.ui.store.nodes)
        if (n.focusKey == "nav:tools")
        {
            toolsX = n.x + n.w * 0.5f;
            toolsY = n.y + n.h * 0.5f;
            foundTools = true;
            break;
        }
    assert(foundTools, "Expected sidebar node with focusKey nav:tools");
    assert(dc.app.pointer(mouseDown(toolsX, toolsY)), "mouseDown on nav:tools should hit");
    assert(dc.app.pointer(mouseUp(toolsX, toolsY)), "mouseUp on nav:tools should hit");
    dc.app.rebuild();
    assert(dc.page == Page.tools, "Expected page to switch to Tools after clicking nav:tools");
    assert(dc.app.dew.focused.valid, "Expected valid focus after clicking nav:tools");
    assert(dc.app.dew.ui.store[dc.app.dew.focused].focusKey == "nav:tools",
        "Expected focusKey to remain nav:tools");

    // 2b. Verify brand, UniConfig, and Settings icons NEVER fall back to Vibrato wave mark.
    assert(uniConfigIconPtr() !is &iconVibratoMark);
    assert(settingsIconPtr() !is &iconVibratoMark);
    assert(devHomeBrandIconPtr() !is &iconVibratoMark);

    // 3. Live scrollbar thumb drag & middle-click autoscroll work on Homepage scroll area
    dc.showPage(Page.home);
    host.width = 1280;
    host.height = 460;
    dc.app.dew.resize(1280, 460); // ensure Homepage overflows vertically
    dc.app.rebuild();
    fixIntrinsicSizes(dc.app.dew.ui.store, dc.app.dew.root);
    layoutTree(dc.app.dew.ui.store, dc.app.dew.root, 1280, 460);
    dc.app.frame(0);

    const svId = scrollAreaNodeId("page");
    assert(svId.valid, "scrollAreaNodeId(\"page\") must be valid after rebuild");
    assert(dc.app.dew.ui.store[svId].middleClickScroll,
        "Homepage scroll area must have middleClickScroll=true (node="
        ~ to!string(svId.index) ~ ", kind=" ~ to!string(dc.app.dew.ui.store[svId].kind) ~ ")");
    const sv = dc.app.dew.ui.store[svId];
    const barX = sv.x + sv.w - dc.app.scrollbars.edgeInset - 3.0f;
    const bool dragDown = dc.app.pointer(mouseDown(barX, sv.y + 18));
    assert(dragDown, format("Scrollbar thumb mouseDown failed at (%.1f, %.1f) for sv (%.1f, %.1f, %.1fx%.1f)",
        barX, sv.y + 18, sv.x, sv.y, sv.w, sv.h));
    assert(dc.app.scrollbars.isDragging(), "Scrollbar should enter dragging state");
    const bool dragMove = dc.app.pointer(mouseMove(barX, sv.y + 120, true));
    assert(dragMove, "Scrollbar thumb mouseMove failed");
    assert(dc.app.dew.ui.store[svId].scrollY > 0,
        format("Scrollbar drag should increase scrollY, got %.2f", dc.app.dew.ui.store[svId].scrollY));
    const bool dragUp = dc.app.pointer(mouseUp(barX, sv.y + 120));
    assert(dragUp, "Scrollbar thumb mouseUp failed");
    assert(!dc.app.scrollbars.isDragging(), "Scrollbar should exit dragging state on mouseUp");

    // Middle-click autoscroll activates and ticks on Homepage content area
    const bool midDown = dc.app.pointer(mouseDown(sv.x + 200, sv.y + 120, PointerButton.Middle));
    assert(midDown, "Middle mouseDown should activate autoscroll");
    assert(dc.app.scrollbars.isAutoScrolling(), "Autoscroll should be active after middle mouseDown");
    const bool midUp = dc.app.pointer(mouseUp(sv.x + 200, sv.y + 120, PointerButton.Middle));
    assert(midUp, "Middle mouseUp should be handled");
    assert(dc.app.scrollbars.isAutoScrolling(), "Autoscroll should stay active after quick middle click");
    const bool autoMove = dc.app.pointer(mouseMove(sv.x + 200, sv.y + 220, false));
    assert(autoMove, "Autoscroll mouseMove failed");
    const bool autoTick = dc.app.scrollbars.tickAutoScroll(dc.app.dew.ui.store, 16.0f);
    assert(autoTick, "Autoscroll tick should scroll content");
    const bool cancelDown = dc.app.pointer(mouseDown(sv.x + 200, sv.y + 220, PointerButton.Left));
    assert(cancelDown, "Left click should cancel autoscroll");
    assert(!dc.app.scrollbars.isAutoScrolling(), "Autoscroll should stop after left click");

    // 3b. Smooth wheel scroll on docked Settings -> Workspace completes full ~108px tick
    //     without idle onAnimTick triggering rebuilds, and Home > Settings chevron is symmetric.
    {
        import std.math : fabs;
        import dew.layout : measureText;
        import std.math : ceil;

        dc.ensureSettingsController();
        dc.settingsDocked = true;
        dc.nav.selectBranch(DevHomeNavNode(NavNodeKind.settings, Page.home), "Settings");
        dc.settingsWin.selectTopic(SettingsTopic.workspace);
        host.width = 1040;
        host.height = 620;
        dc.app.dew.resize(1040, 620);
        dc.app.rebuild();
        fixIntrinsicSizes(dc.app.dew.ui.store, dc.app.dew.root);
        layoutTree(dc.app.dew.ui.store, dc.app.dew.root, 1040, 620);
        clampScrollAreas(dc.app.dew.ui.store);
        dc.app.markLayoutValid();
        dc.app.frame(0);

        // Verify Home > Settings breadcrumb chevron symmetry
        NodeId bcHomeId, bcChevId, bcSettingsId;
        foreach (i, ref n; dc.app.dew.ui.store.nodes)
        {
            if (n.kind == NodeKind.Button && n.text == "Home")
                bcHomeId = NodeId(cast(uint) i);
            else if (n.kind == NodeKind.Icon && n.icon is &iconChevronRight)
                bcChevId = NodeId(cast(uint) i);
            else if (n.kind == NodeKind.Text && n.text == "Settings" && n.y < 100f)
                bcSettingsId = NodeId(cast(uint) i);
        }
        assert(bcHomeId.valid && bcChevId.valid && bcSettingsId.valid,
            "Docked Settings breadcrumb must contain Home, chevron-right, and Settings");
        const bcHome = dc.app.dew.ui.store[bcHomeId];
        const bcChev = dc.app.dew.ui.store[bcChevId];
        const bcSettings = dc.app.dew.ui.store[bcSettingsId];
        const float homeTextW = measureText("Home", 13, false);
        assert(bcHome.w <= ceil(homeTextW) + 16f,
            format("Breadcrumb Home button too wide: %.1f vs text %.1f", bcHome.w, homeTextW));
        const float bcHomeTextRight = bcHome.x + (bcHome.w + homeTextW) * 0.5f;
        const float bcSettingsTextLeft = bcSettings.x + bcSettings.padX;
        const float bcChevCenter = bcChev.x + bcChev.w * 0.5f;
        assert(fabs((bcChevCenter - bcHomeTextRight) - (bcSettingsTextLeft - bcChevCenter)) <= 2.0f,
            format("Breadcrumb chevron asymmetric: left=%.1f right=%.1f",
                bcChevCenter - bcHomeTextRight, bcSettingsTextLeft - bcChevCenter));

        // Verify smooth wheel scroll advances full step without idle rebuild cancellation
        const wsSvId = scrollAreaNodeId("settings-content");
        assert(wsSvId.valid, "settings-content ScrollView must be registered on docked Settings Workspace");
        const float wsMaxScroll = maxScrollYFor(dc.app.dew.ui.store, wsSvId);
        assert(wsMaxScroll > 40f,
            format("Expected Workspace settings-content to overflow at 1040x620, maxScroll=%.1f", wsMaxScroll));
        const float startScrollY = dc.app.dew.ui.store[wsSvId].scrollY;
        const float expectedDelta = wsMaxScroll < 108f ? wsMaxScroll : 108f;

        dc.app.scrollbars.smoothWheelEnabled = true;
        dc.app.scrollbars.wheelStepPx = 108f;
        dc.app.scrollbars.smoothWheelDurationMs = 100f;
        const wsSv = dc.app.dew.ui.store[wsSvId];
        const bool wsScrolled = dc.app.wheel(wheelEvent(wsSv.x + wsSv.w * 0.5f, wsSv.y + wsSv.h * 0.5f, 0f, -1.0f));
        assert(wsScrolled, "Mouse wheel over docked Settings Workspace must be consumed");

        foreach (tickIdx; 0 .. 10)
        {
            dc.app.scrollbars.tickSmoothScroll(dc.app.dew.ui.store, 16f);
            const bool extraKeep = dc.tickExtraAnimations(16f);
            assert(!extraKeep, "Idle tickExtraAnimations must return false");
            assert(!dc.app.needsRebuild,
                format("Idle tickExtraAnimations must not requestRebuild on tick %d (would cancel smooth scroll)", tickIdx));
        }
        const float finalScrollY = dc.app.dew.ui.store[wsSvId].scrollY;
        assert(fabs((finalScrollY - startScrollY) - expectedDelta) <= 1.0f,
            format("Smooth wheel scroll delta too small/wrong: got %.2f, expected %.2f (max=%.2f)",
                finalScrollY - startScrollY, expectedDelta, wsMaxScroll));

        // Verify Ctrl+F and Ctrl+Shift+F target the docked host DuiApp (dc.app)
        KeyEvent evGlobal;
        evGlobal.key = "F";
        evGlobal.phase = KeyPhase.Down;
        evGlobal.ctrl = true;
        assert(dc.settingsWin.handleKey(evGlobal, false, &dc.app), "Docked Ctrl+F must be handled");
        assert(dc.app.dew.focused.valid
            && dc.app.dew.ui.store[dc.app.dew.focused].focusKey == "settings:global-search",
            "Docked Ctrl+F must focus settings:global-search on dc.app");
        dc.app.rebuild();
        fixIntrinsicSizes(dc.app.dew.ui.store, dc.app.dew.root);
        layoutTree(dc.app.dew.ui.store, dc.app.dew.root, 1040, 620);
        dc.app.markLayoutValid();
        dc.app.frame(0);
        assert(dc.app.dew.focused.valid
            && dc.app.dew.ui.store[dc.app.dew.focused].focusKey == "settings:global-search",
            "Docked Ctrl+F focus must survive rebuild + restoreFocus");

        KeyEvent evSub;
        evSub.key = "F";
        evSub.phase = KeyPhase.Down;
        evSub.ctrl = true;
        evSub.shift = true;
        assert(dc.settingsWin.handleKey(evSub, false, &dc.app), "Docked Ctrl+Shift+F must be handled");
        assert(dc.app.dew.focused.valid
            && dc.app.dew.ui.store[dc.app.dew.focused].focusKey == "settings:subpage-search",
            "Docked Ctrl+Shift+F must focus settings:subpage-search on dc.app");

        // Verify clicking global search box focuses it (not subpage) and uses low-frequency blink (no VBlank pacer)
        NodeId gSearchId;
        foreach (i, ref n; dc.app.dew.ui.store.nodes)
            if (n.focusKey == "settings:global-search")
                gSearchId = NodeId(cast(uint) i);
        assert(gSearchId.valid, "Missing settings:global-search node");
        const gRect = dc.app.dew.ui.store[gSearchId];
        dc.app.pointer(mouseDown(gRect.x + gRect.w * 0.5f, gRect.y + gRect.h * 0.5f));
        dc.app.pointer(mouseUp(gRect.x + gRect.w * 0.5f, gRect.y + gRect.h * 0.5f));
        assert(dc.app.dew.focused.valid
            && dc.app.dew.ui.store[dc.app.dew.focused].focusKey == "settings:global-search",
            "Clicking Find all settings box must focus settings:global-search");
        dc.app.frame(0);
        // Settle transient click ink/hover/scroll animations so we verify the steady-state blinking caret alone.
        dc.app.snapAnimations();
        static if (__traits(hasMember, DuiApp, "needsVBlankPacer"))
        {
            assert(!dc.app.needsVBlankPacer(),
                format("Plain blinking caret must not enable VBlank frame pacer (theme=%s anims=%s ink=%s sb=%s auto=%s pending=%s live=%s)",
                    dc.app.theme.animating, dc.app.anims.hasActive(), dc.app.ink.hasActive(),
                    dc.app.scrollbars.hasActiveAnimations(), dc.app.scrollbars.isAutoScrolling(),
                    dc.app.scrollbars.hasPendingScrollTo(), dc.app.paintHints.hasLiveAnimations));
            assert(!dc.app.tickAnimations(), "Plain blinking caret must not force repaint immediately after frame()");
        }

        dc.settingsDocked = false;
        dc.nav.selectBranch(DevHomeNavNode(NavNodeKind.page, Page.home), "Home");
    }

    // 4. Small-window layout: scrollable sidebar, pinned Settings, on-screen footer, clipped hit-testing
    NodeId findNodeByKeyOrAnchor(string key)
    {
        foreach (i, ref n; dc.app.dew.ui.store.nodes)
            if (n.anchorId == key || n.focusKey == key)
                return NodeId(cast(uint) i);
        return NodeId.init;
    }

    void layoutAt(float w, float h)
    {
        host.width = w;
        host.height = h;
        dc.app.dew.resize(w, h);
        dc.app.rebuild();
        fixIntrinsicSizes(dc.app.dew.ui.store, dc.app.dew.root);
        layoutTree(dc.app.dew.ui.store, dc.app.dew.root, w, h);
        if (clampScrollAreas(dc.app.dew.ui.store))
            layoutTree(dc.app.dew.ui.store, dc.app.dew.root, w, h);
        dc.app.markLayoutValid();
        dc.app.frame(0);
    }

    import dew.inspect : auditLayout;

    foreach (sz; [[720f, 480f], [900f, 480f]])
    {
        const float w = sz[0];
        const float h = sz[1];
        dc.showPage(Page.home);
        resetScroll("sidebar");
        layoutAt(w, h);

        auto issues = auditLayout(dc.app.dew.ui.store, dc.app.dew.root, dc.app.dew.list);
        if (issues.length)
        {
            string msg = format("auditLayout reported %s issue(s) at %.0fx%.0f:\n", issues.length, w, h);
            foreach (ref iss; issues)
            {
                const pId = iss.node.valid ? dc.app.dew.ui.store[iss.node].parent : NodeId.init;
                string pInfo = pId.valid
                    ? format("parent=%s(%.1f,%.1f,%.1fx%.1f,anchor=%s)", pId.index,
                        dc.app.dew.ui.store[pId].x, dc.app.dew.ui.store[pId].y,
                        dc.app.dew.ui.store[pId].w, dc.app.dew.ui.store[pId].h,
                        dc.app.dew.ui.store[pId].anchorId)
                    : "parent=none";
                msg ~= format("  [%s] node=%s(%s,%.1f,%.1f,%.1fx%.1f,anchor=%s) %s %s text=\"%s\"\n",
                    iss.kind, iss.node.index, iss.nodeKind, iss.x, iss.y, iss.w, iss.h,
                    iss.node.valid ? dc.app.dew.ui.store[iss.node].anchorId : "",
                    pInfo, iss.detail, iss.text);
            }
            assert(false, msg);
        }

        const footerId = findNodeByKeyOrAnchor("status:footer");
        const codeRootId = findNodeByKeyOrAnchor("status:code_root");
        const updId = findNodeByKeyOrAnchor("status:updates");
        const sbId = findNodeByKeyOrAnchor("sidebar:scroll");
        const uniConfigId = findNodeByKeyOrAnchor("nav:uniconfig");
        const settingsId = findNodeByKeyOrAnchor("nav:settings");
        const toggleId = findNodeByKeyOrAnchor("sidebar:toggle");
        const brandId = findNodeByKeyOrAnchor("title:brand");
        assert(footerId.valid, "Missing status:footer");
        assert(codeRootId.valid, "Missing status:code_root");
        assert(updId.valid, "Missing status:updates");
        assert(sbId.valid, "Missing sidebar:scroll");
        assert(!uniConfigId.valid, "UniConfig must NOT appear in main sidebar (belongs inside Settings)");
        assert(settingsId.valid, "Missing nav:settings");
        assert(toggleId.valid, "Missing sidebar:toggle");
        assert(brandId.valid, "Missing title:brand");
        assert(!findNodeByKeyOrAnchor("top:sidebar-toggle").valid,
            "Left-panel hider must not live in the title bar");
        version (Windows)
        {
            const installId = findNodeByKeyOrAnchor("nav:install");
            if (!dc.installed)
            {
                assert(installId.valid, "Missing nav:install when DevHome is not installed");
                const installNode = dc.app.dew.ui.store[installId];
                const settingsAfter = dc.app.dew.ui.store[settingsId];
                assert(installNode.y + installNode.h <= settingsAfter.y + 0.5f,
                    format("Install must sit above Settings in the chin (install y=%.1f settings y=%.1f)",
                        installNode.y, settingsAfter.y));
            }
            else
                assert(!installId.valid, "Installed DevHome must hide nav:install");
        }

        const footer = dc.app.dew.ui.store[footerId];
        const codeRootNode = dc.app.dew.ui.store[codeRootId];
        const upd = dc.app.dew.ui.store[updId];
        const settingsNode = dc.app.dew.ui.store[settingsId];

        assert(footer.y >= 447.0f && footer.y + footer.h <= h + 0.5f && footer.h >= 31.0f && footer.x + footer.w <= w + 0.5f,
            format("Footer off screen at %.0fx%.0f: (%.1f, %.1f, %.1fx%.1f)", w, h, footer.x, footer.y, footer.w, footer.h));
        assert(upd.x + upd.w <= footer.x + footer.w + 0.5f,
            format("status:updates overflows footer at %.0fx%.0f: %.1f > %.1f", w, h, upd.x + upd.w, footer.x + footer.w));
        assert(settingsNode.y >= topBarHeightPx && settingsNode.y + settingsNode.h <= footer.y + 0.5f,
            format("nav:settings off screen at %.0fx%.0f: y=%.1f..%.1f footer.y=%.1f", w, h, settingsNode.y, settingsNode.y + settingsNode.h, footer.y));
        const toggleNode = dc.app.dew.ui.store[toggleId];
        const brandNode = dc.app.dew.ui.store[brandId];
        assert(toggleNode.y >= topBarHeightPx,
            format("sidebar:toggle must sit in the left panel, not the title bar (y=%.1f)", toggleNode.y));
        assert(brandNode.x <= toggleNode.x + 0.5f || brandNode.y + 0.5f < toggleNode.y,
            "Title-bar brand icon must lead the title bar; the hider stays in the left panel");
        assert(brandNode.y + brandNode.h <= topBarHeightPx + 0.5f,
            format("title:brand left the title bar at %.0fx%.0f: y=%.1f h=%.1f", w, h, brandNode.y, brandNode.h));

        // Clipped hit-testing: Settings and Code root are clickable.
        const sx = settingsNode.x + settingsNode.w * 0.5f;
        const sy = settingsNode.y + settingsNode.h * 0.5f;
        const hitSettings = hitInteractive(dc.app.dew.ui.store, dc.app.dew.root, sx, sy, mouseDown(sx, sy));
        assert(hitSettings.valid && dc.app.dew.ui.store[hitSettings].focusKey == "nav:settings",
            format("Expected click on Settings at (%.1f, %.1f) to hit nav:settings, got node=%s", sx, sy, hitSettings.index));

        const crx = codeRootNode.x + codeRootNode.w * 0.5f;
        const cry = codeRootNode.y + codeRootNode.h * 0.5f;
        const hitCr = hitInteractive(dc.app.dew.ui.store, dc.app.dew.root, crx, cry, mouseDown(crx, cry));
        assert(hitCr == codeRootId,
            format("Expected click on Code root at (%.1f, %.1f) to hit status:code_root, got node=%s", crx, cry, hitCr.index));

        // Collapsible sidebar toggle works cleanly at small window sizes with 0 layout issues.
        dc.sidebarCollapsed = true;
        layoutAt(w, h);
        auto collapsedIss = auditLayout(dc.app.dew.ui.store, dc.app.dew.root, dc.app.dew.list);
        assert(collapsedIss.length == 0, format("Collapsed sidebar produced %s layout issue(s) at %.0fx%.0f", collapsedIss.length, w, h));
        const collapsedToggleId = findNodeByKeyOrAnchor("sidebar:toggle");
        assert(collapsedToggleId.valid, "Collapsed rail must keep the left-panel hider");
        const collapsedToggle = dc.app.dew.ui.store[collapsedToggleId];
        assert(collapsedToggle.y >= topBarHeightPx,
            format("Collapsed hider must stay out of the title bar (y=%.1f)", collapsedToggle.y));
        version (Windows)
        {
            if (!dc.installed)
                assert(findNodeByKeyOrAnchor("nav:install").valid,
                    "Collapsed rail must keep Install reachable");
        }
        dc.sidebarCollapsed = false;
        layoutAt(w, h);
    }

    // 5. Large window (1280x820): all 5 nested nav rows + footer fit cleanly without scrolling.
    dc.showPage(Page.home);
    resetScroll("sidebar");
    layoutAt(1280f, 820f);
    {
        const sbId = findNodeByKeyOrAnchor("sidebar:scroll");
        const settingsId = findNodeByKeyOrAnchor("nav:settings");
        const footerId = findNodeByKeyOrAnchor("status:footer");
        assert(sbId.valid && settingsId.valid && footerId.valid);
        assert(maxScrollYFor(dc.app.dew.ui.store, sbId) <= 1.0f,
            format("Expected no sidebar scroll at 1280x820, maxScrollY=%.1f", maxScrollYFor(dc.app.dew.ui.store, sbId)));
        const settingsNode = dc.app.dew.ui.store[settingsId];
        const footer = dc.app.dew.ui.store[footerId];
        assert(settingsNode.y + settingsNode.h <= footer.y + 0.5f);
        assert(footer.y + footer.h <= 820.5f);

        // Hovering unselected sidebar items paints hoverBackground distinct from sidebarBackground.
        {
            foreach (mode; [ThemeMode.light, ThemeMode.dark])
            {
                dc.app.theme.reset(mode);
                layoutAt(1280f, 820f);
                const cols = dc.app.theme.current.colors;
                const int dr = cast(int) abs(cast(int) cols.hoverBackground.r - cast(int) cols.sidebarBackground.r);
                const int dg = cast(int) abs(cast(int) cols.hoverBackground.g - cast(int) cols.sidebarBackground.g);
                const int db = cast(int) abs(cast(int) cols.hoverBackground.b - cast(int) cols.sidebarBackground.b);
                assert(dr >= 10 || dg >= 10 || db >= 10);

                foreach (key; ["nav:tools", "nav:settings"])
                {
                    const rowId = findNodeByKeyOrAnchor(key);
                    assert(rowId.valid, "Missing " ~ key);
                    const rn = dc.app.dew.ui.store[rowId];
                    dc.app.pointer(mouseMove(rn.x + rn.w * 0.5f, rn.y + rn.h * 0.5f));
                    dc.app.frame(0);
                    assert(dc.app.hoveredNode == rowId, "Expected hover on " ~ key);
                    bool sawHover = false;
                    foreach (ref cmd; dc.app.dew.list.cmds)
                        if (cmd.op == DrawOp.FillRoundedRect && cmd.color == cols.hoverBackground
                            && abs(cmd.x - rn.x) < 1f && abs(cmd.y - rn.y) < 1f)
                            sawHover = true;
                    assert(sawHover, "Expected hoverBackground fill on " ~ key);
                    dc.app.clearHover();
                    dc.app.frame(0);
                    bool sawAfterClear = false;
                    foreach (ref cmd; dc.app.dew.list.cmds)
                        if (cmd.op == DrawOp.FillRoundedRect && cmd.color == cols.hoverBackground
                            && abs(cmd.x - rn.x) < 1f && abs(cmd.y - rn.y) < 1f)
                            sawAfterClear = true;
                    assert(!sawAfterClear, "Expected hover cleared on " ~ key);
                }
            }
            dc.app.theme.reset(ThemeMode.light);
            layoutAt(1280f, 820f);
        }
        // Verify Home launcher cards are square / near-square (aspect ratio between 0.65 and 1.55).
        const tileId = findNodeByKeyOrAnchor("home:card:tools");
        assert(tileId.valid, "Missing home:card:tools");
        const tile = dc.app.dew.ui.store[tileId];
        const ratio = tile.h > 0 ? tile.w / tile.h : 99f;
        assert(ratio >= 0.65f && ratio <= 1.55f,
            format("Home tile should be near-square, got %.1fx%.1f (ratio=%.2f)", tile.w, tile.h, ratio));
    }

    // 6. Storage, Flutter, and Settings › Workspace layout audit (0 issues required).
    void assertZeroLayoutIssues(string screen, float w, float h)
    {
        layoutAt(w, h);
        auto iss = auditLayout(dc.app.dew.ui.store, dc.app.dew.root, dc.app.dew.list);
        if (iss.length)
        {
            string msg = format("auditLayout reported %s issue(s) on %s (%.0fx%.0f):\n", iss.length, screen, w, h);
            foreach (ref x; iss)
                msg ~= format("  [%s] %s text=\"%s\"\n", x.kind, x.detail, x.text);
            assert(false, msg);
        }
    }

    dc.showPage(Page.storage);
    assertZeroLayoutIssues("Storage (unscanned)", 1280f, 820f);
    assertZeroLayoutIssues("Storage (unscanned)", 900f, 480f);

    version (unittest)
    {
        import modules.storage.model : ArtifactKind, DedupModel, recomputeSnapshotTotals, StorageSnapshot;
        StorageSnapshot synth;
        synth.scannedAtIso = "2026-12-20T20:00:00Z";
        synth.codeRoot = `Z:\code`;
        synth.volume.valid = true;
        synth.volume.volumeRoot = `Z:\`;
        synth.volume.label = "Code";
        synth.volume.fileSystem = "ReFS";
        synth.volume.totalBytes = 250UL * 1024 * 1024 * 1024;
        synth.volume.usedBytes = 248UL * 1024 * 1024 * 1024;
        synth.volume.freeBytes = 2UL * 1024 * 1024 * 1024;
        synth.volume.usedPercent = 99.2;
        synth.volume.severity = StorageSeverity.critical;

        StorageFinding f1;
        f1.profileId = "rust";
        f1.profileName = "Rust / Cargo";
        f1.label = "Cargo build artifacts (target/)";
        f1.kind = ArtifactKind.buildCache;
        f1.dedupModel = DedupModel.isolated;
        f1.path = `Z:\code\github.com\AMDphreak\.forks\zed\target`;
        f1.logicalBytes = 27UL * 1024 * 1024 * 1024;
        f1.fileCount = 46349;
        f1.ageDays = 19;
        f1.reclaimable = true;
        f1.cleanCommand = "cargo clean";
        f1.severity = StorageSeverity.critical;
        f1.triggerReason = "27.0 GiB (>= 2.0 GiB) on critical drive (99.2% full)";

        StorageFinding f2;
        f2.profileId = "pnpm";
        f2.profileName = "pnpm";
        f2.label = "pnpm node_modules (hardlinked)";
        f2.kind = ArtifactKind.dependencyTree;
        f2.dedupModel = DedupModel.hardlinkStore;
        f2.path = `Z:\code\github.com\AMDphreak\.forks\t3code\node_modules`;
        f2.logicalBytes = 4UL * 1024 * 1024 * 1024;
        f2.fileCount = 220345;
        f2.ageDays = 40;
        f2.deduped = true;
        f2.severity = StorageSeverity.ok;
        f2.triggerReason = "Hardlinked to shared store (4.00 GiB logical; not unique disk space)";

        synth.findings = [f1, f2];
        recomputeSnapshotTotals(synth, null);
        dc.storagePanel.loadSnapshotForTest(synth);
        assertZeroLayoutIssues("Storage (populated)", 1280f, 820f);
        assertZeroLayoutIssues("Storage (populated)", 900f, 480f);
    }

    dc.mountFlutter();
    dc.envTab = 2;
    dc.showPage(Page.environments);
    assertZeroLayoutIssues("Environments › Flutter", 1280f, 820f);
    dc.envTab = 0;

    dc.ensureSettingsController();
    auto swCheck = dc.settingsWin;
    swCheck.testForceRimlessChrome = true;
    swCheck.globalSearch = "";
    swCheck.selectTopic(SettingsTopic.workspace);
    swCheck.app.dew.resize(1040f, 720f);
    host.width = 1040f;
    host.height = 720f;
    swCheck.app.rebuild();
    fixIntrinsicSizes(swCheck.app.dew.ui.store, swCheck.app.dew.root);
    layoutTree(swCheck.app.dew.ui.store, swCheck.app.dew.root, 1040f, 720f);
    clampScrollAreas(swCheck.app.dew.ui.store);
    layoutTree(swCheck.app.dew.ui.store, swCheck.app.dew.root, 1040f, 720f);
    swCheck.app.frame(0);
    auto swIss = auditLayout(swCheck.app.dew.ui.store, swCheck.app.dew.root, swCheck.app.dew.list);
    if (swIss.length)
    {
        string msg = format("auditLayout reported %s issue(s) on Settings › Workspace (1040x720):\n", swIss.length);
        foreach (ref x; swIss)
            msg ~= format("  [%s] %s text=\"%s\"\n", x.kind, x.detail, x.text);
        assert(false, msg);
    }

    // 7. App Icon path resolution + Settings › Appearance layout audit (idle, working, success).
    {
        const curIco = dc.resolveAppIconIcoPath("current");
        const legIco = dc.resolveAppIconIcoPath("legacy");
        assert(curIco.length && exists(curIco), "Expected current devhome.ico to resolve");
        assert(legIco.length && exists(legIco), "Expected legacy devhome.ico to resolve");
        assert(devHomeBrandIconFor("current") is &appIconDevHome);
        assert(devHomeBrandIconFor("legacy") is &appIconDevHomeLegacy);

        void assertSettingsAppearanceClean(string phase)
        {
            swCheck.selectTopic(SettingsTopic.appearance);
            swCheck.app.rebuild();
            fixIntrinsicSizes(swCheck.app.dew.ui.store, swCheck.app.dew.root);
            layoutTree(swCheck.app.dew.ui.store, swCheck.app.dew.root, 1040f, 720f);
            clampScrollAreas(swCheck.app.dew.ui.store);
            layoutTree(swCheck.app.dew.ui.store, swCheck.app.dew.root, 1040f, 720f);
            swCheck.app.frame(0);
            auto iss = auditLayout(swCheck.app.dew.ui.store, swCheck.app.dew.root, swCheck.app.dew.list);
            if (iss.length)
            {
                string msg = format("auditLayout reported %s issue(s) on Settings › Appearance (%s):\n", iss.length, phase);
                foreach (ref x; iss)
                    msg ~= format("  [%s] %s text=\"%s\"\n", x.kind, x.detail, x.text);
                assert(false, msg);
            }
        }

        dc.appIconApplying = false;
        dc.appIconStatusKind = "";
        assertSettingsAppearanceClean("idle");

        dc.appIconApplying = true;
        dc.appIconPendingId = "legacy";
        dc.appIconStatusKind = "working";
        dc.appIconStatusTitle = "Applying icon & refreshing Windows shortcuts…";
        dc.appIconStatusMessage = "Titlebar and live taskbar icon updated immediately. Updating Start Menu, Desktop, and pinned shortcuts…";
        assertSettingsAppearanceClean("working");

        dc.appIconApplying = false;
        dc.appIconPendingId = null;
        dc.appIconStatusKind = "success";
        dc.appIconStatusTitle = "App icon updated — no restart required";
        dc.appIconStatusMessage = "Updated live titlebar, taskbar, and Alt+Tab icon, 1 Start Menu shortcut(s).";
        assertSettingsAppearanceClean("success");

        dc.appIconStatusKind = "";
    }

    runProbeRegressionChecks();
}

private VibratoProbeBridge* makeVibratoProbeBridge(DevCenterApp dc, bool marshalToUiThread) @trusted
{
    auto bridge = new VibratoProbeBridge();
    bridge.app = &dc.app;
    bridge.appTitle = "DevHome";
    bridge.appVersion = vibratoVersion;
    bridge.marshalToUiThread = marshalToUiThread;
    bridge.getThemeMode = () @safe => dc.isDark ? "dark" : "light";
    bridge.setDarkMode = (bool dark) @trusted { dc.applyTheme(dark, false); };
    bridge.onNavigate = (string target) @trusted {
        const key = target.toLower.strip;
        foreach (i, label; pageLabels)
        {
            if (label.toLower == key || to!string(cast(Page) i).toLower == key
                || ("nav." ~ to!string(cast(Page) i).toLower) == key
                || ("nav:" ~ to!string(cast(Page) i).toLower) == key)
            {
                dc.showPage(i);
                return true;
            }
        }
        return false;
    };
    bridge.renderFrame = () @trusted {
        dc.app.rebuild();
        fixIntrinsicSizes(dc.app.dew.ui.store, dc.app.dew.root);
        layoutTree(dc.app.dew.ui.store, dc.app.dew.root, dc.app.dew.width, dc.app.dew.height);
        dc.app.frame(0);
    };
    return bridge;
}

private void runProbeRegressionChecks() @trusted
{
    import protorpc.probe : AuditLayoutResponse, ProbePingResponse, UiCommand, UiCommandKind,
        UiCommandResult, UiProbeClient, UiSnapshot;
    import protorpc.router : connect;
    import std.process : thisProcessID;
    import ui.host.headless : HeadlessHost;

    auto host = new HeadlessHost();
    host.width = 1280;
    host.height = 720;
    setUiHost(host);
    setTextMeasure(&defaultTextMeasure);
    auto dc = new DevCenterApp();
    dc.testForceRimlessChrome = true;
    dc.app.init((ref UiBuilder ui) @trusted => dc.buildRoot(ui));
    dc.wireHelpOverlay();
    dc.initNavigation();
    dc.app.dew.resize(1280, 720);
    dc.app.rebuild();
    fixIntrinsicSizes(dc.app.dew.ui.store, dc.app.dew.root);
    layoutTree(dc.app.dew.ui.store, dc.app.dew.root, 1280, 720);
    dc.app.frame(0);

    auto bridge = makeVibratoProbeBridge(dc, false);
    auto probeHost = new VibratoProbeHost(bridge.makeService());
    enum memUri = "mem://vibrato-probe-regression";
    probeHost.start(memUri);
    scope (exit)
        probeHost.stop();

    auto client = new UiProbeClient(connect(memUri));

    ProbePingResponse pingResp;
    assert(client.ping(pingResp).isOk);
    assert(pingResp.appTitle == "DevHome");
    static if (uiTestProbeEnabled)
        assert(pingResp.testProbeEnabled);

    UiSnapshot snap;
    assert(client.getSnapshot(snap).isOk);
    assert(snap.root.children.length > 0);

    UiCommandResult clickRes;
    assert(client.clickAnchor("nav:tools", clickRes).isOk);
    assert(clickRes.accepted);
    assert(dc.page == Page.tools);

    UiCommand navCmd;
    navCmd.kind = UiCommandKind.navigate;
    navCmd.text = "home";
    UiCommandResult navRes;
    assert(client.dispatch(navCmd, navRes).isOk);
    assert(navRes.accepted);
    assert(dc.page == Page.home);

    UiCommand themeCmd;
    themeCmd.kind = UiCommandKind.setTheme;
    themeCmd.text = "dark";
    UiCommandResult themeRes;
    assert(client.dispatch(themeCmd, themeRes).isOk);
    assert(themeRes.accepted);
    assert(dc.isDark);

    AuditLayoutResponse auditResp;
    assert(client.auditLayout(auditResp).isOk);

    static if (uiRemoteControlEnabled)
    {
        version (Windows)
        {
            import core.thread : Thread;
            import core.time : msecs;

            const pipeName = "vibrato-probe-regression-" ~ to!string(thisProcessID);
            auto pipeHost = new VibratoProbeHost(bridge.makeService());
            pipeHost.start("pipe://" ~ pipeName);
            scope (exit)
                pipeHost.stop();
            Thread.sleep(50.msecs);

            auto tr = connect("auto://" ~ pipeName);
            scope (exit)
                tr.close();
            assert(tr.isLocal());
            auto pipeClient = new UiProbeClient(tr);
            ProbePingResponse pp;
            auto ppRes = pipeClient.ping(pp);
            assert(ppRes.isOk, "DevHome pipe ping failed: " ~ ppRes.message);
            assert(pp.appTitle == "DevHome");
        }
    }
}

unittest
{
    runInteractionRegressionChecks();
}

unittest
{
    setTextMeasure(&defaultTextMeasure);
    // Short text unchanged
    assert(elideRightText("v0.3.3", 200f, 11f) == "v0.3.3");
    assert(elideMiddlePath(`Z:\code`, 200f, 11f) == `Z:\code`);

    // Long Windows path elided cleanly with UTF-8 ellipsis
    const longPath = `Z:\code\github.com\dev-centr\vibrato\app\src\modules\infra`;
    const elided = elideMiddlePath(longPath, 160f, 11f);
    assert(elided.canFind("…"), "Expected ellipsis in elided path: " ~ elided);
    assert(measureText(elided, 11f, false) <= 160f + 0.5f, "Elided path exceeds budget: " ~ elided);

    // Non-ASCII UTF-8 strings never corrupt code points
    const utf8Text = "DevCentr — Vérification résumé 日本語テスト status";
    const elidedUtf8 = elideRightText(utf8Text, 140f, 11f);
    assert(elidedUtf8.canFind("…"));
    assert(measureText(elidedUtf8, 11f, false) <= 140f + 0.5f);
    import std.utf : validate;
    validate(elidedUtf8);

    const utf8Path = `Z:\code\日本語\プロジェクト\vibrato\app`;
    const elidedUtf8Path = elideMiddlePath(utf8Path, 140f, 11f);
    assert(elidedUtf8Path.canFind("…"));
    assert(measureText(elidedUtf8Path, 11f, false) <= 140f + 0.5f);
    validate(elidedUtf8Path);
}
