/// Structured in-app changelog highlights for DevHome ("What's new").
module modules.infra.changelog_data;

struct ChangelogHighlight
{
    string icon; /// "grid" | "layers" | "download" | "settings" | "code" | "shield"
    string title;
    string body;
    string settingTarget; /// optional Settings section/item ID
    string actionLabel;
}

struct ChangelogRelease
{
    string version_;
    string summary;
    string fullNotesHost;
    string fullNotesUrl;
    immutable(ChangelogHighlight)[] items;
}

static immutable ChangelogRelease[] devHomeChangelogReleases = [
    ChangelogRelease(
        "0.9.11",
        "Install DevHome now lives in the left-panel chin, and confirmation dialogs follow the app theme.",
        "GitHub",
        "https://github.com/dev-centr/devhome/releases/tag/v0.9.11",
        [
            ChangelogHighlight(
                "download",
                "Install sits above Settings",
                "When DevHome is not installed, Install DevHome appears above Settings in the left panel. The row shows a download icon, and an external-process mark when it will launch the bundled installer."
            ),
            ChangelogHighlight(
                "layers",
                "Themed confirmation dialogs",
                "Yes/No and OK prompts now open as DUI windows that follow the app theme, instead of the native Windows message box."
            ),
        ]
    ),
    ChangelogRelease(
        "0.9.10",
        "DevHome uses the native Windows caption again. Hovering maximize can open Snap Layouts, and the caption follows the app theme.",
        "GitHub",
        "https://github.com/dev-centr/devhome/releases/tag/v0.9.10",
        [
            ChangelogHighlight(
                "layers",
                "Native caption and Snap Layouts",
                "Minimize, maximize, and close are the Windows caption buttons. Hovering maximize can open Snap Layouts.",
                "",
                ""
            ),
            ChangelogHighlight(
                "layers",
                "Window stays movable during autoscroll",
                "Middle-click autoscroll no longer rebuilds the homepage on every frame, and caption drag and clicks keep working while the page is painting."
            ),
            ChangelogHighlight(
                "settings",
                "Ctrl+F in docked Settings",
                "When Settings is docked in the main window, Ctrl+F and Ctrl+Shift+F focus the live search fields instead of a hidden Settings tree."
            ),
            ChangelogHighlight(
                "grid",
                "Keyward on Home",
                "Keyward now appears in the DevCentr suite launcher on Home so you can open the SSH agent and keys app from the same tile grid as the other suite apps."
            ),
            ChangelogHighlight(
                "shield",
                "App borders stay untinted",
                "This build uses DUI 0.8.20 so window and control borders keep their own color instead of picking up the accent tint."
            ),
        ]
    ),
    ChangelogRelease(
        "0.9.9",
        "Switched DevHome navigation and breadcrumbs to DUI's hierarchical TreeNavigator (Up/parent traversal, sidebar switches without lateral history, repo drill-down with re-descent, unified docked Settings bar), wired UpdateStatusButton/UpdateNotificationBanner with periodic 30-min checks and cascade fallback reporting, and added singleton foreground raise with pulse glow.",
        "GitHub",
        "https://github.com/dev-centr/devhome/releases/tag/v0.9.9",

        [
            ChangelogHighlight(
                "layers",
                "Hierarchical TreeNavigator & controller-bound BreadcrumbBar",
                "Upgraded to dui ~>0.8.10 and replaced the flat temporal history tape with TreeNavigator so Back/Up ascends the parent path (e.g. repo -> Browse -> Home), sidebar clicks switch branches cleanly without piling lateral history, and docked Settings shares the same BreadcrumbBar."
            ),
            ChangelogHighlight(
                "download",
                "Live update status button, banner & cascade fallback",
                "Replaced the static top-bar badge and hand-rolled update banner with DUI's UpdateStatusButton and UpdateNotificationBanner, added 30-minute periodic update checks, and surfaced cascade trace and fallback repo URL in Settings via updated app-essentials."
            ),
            ChangelogHighlight(
                "shield",
                "Singleton foreground raise & aligned Vibrato icon",
                "Re-launching DevHome now raises the existing window to the foreground with a pulse glow and aligns the bundled Vibrato icon assets."
            ),
        ]
    ),
    ChangelogRelease(
        "0.9.7",
        "Restored visible hover and press color feedback on rimless Minimize/Maximize caption buttons and left-panel sidebar and Settings list items across light, dark, and DevCentr theme presets (dui 0.8.9 + devcentr-ui 0.4.2).",
        "GitHub",
        "https://github.com/dev-centr/devhome/releases/tag/v0.9.7",
        [
            ChangelogHighlight(
                "grid",
                "Visible hover & press feedback on rimless caption buttons",
                "Upgraded to dui ~>0.8.9 and forwarded non-client mouse press/leave/move transitions in Win32Host so Minimize and Maximize buttons highlight cleanly across their full cell and clear hover immediately when leaving."
            ),
            ChangelogHighlight(
                "layers",
                "Distinct left-panel hover colors across all themes",
                "Painted hoverBackground/pressedBackground directly on list rows and inactive tabs in dui 0.8.9, boosted light-mode hover contrast, added Pointer cursor on Settings topic rows, and upgraded devcentr-ui to 0.4.2 so every theme preset has distinct sidebar hover contrast."
            ),
        ]
    ),
    ChangelogRelease(
        "0.9.6",
        "Clipped alert left accent bars cleanly inside rounded corners via dew 0.1.28 and dui 0.8.8 (plus Win32 host rounded-clip, blur, and radial support), inset top notification banners with a compact single-row desktop layout, and aligned button/panel sizing across all pages.",
        "GitHub",
        "https://github.com/dev-centr/devhome/releases/tag/v0.9.6",
        [
            ChangelogHighlight(
                "shield",
                "Rounded-clip alert accent bars (dew 0.1.28 / dui 0.8.8)",
                "Upgraded to dew ~>0.1.28 and dui ~>0.8.8 and wired DrawOp.ClipPush cornerRadius, blurred rounded rects, and radial fills in the Win32 host backend so alert accent bars stay clipped inside rounded corners."
            ),
            ChangelogHighlight(
                "grid",
                "Compact inset top banners & layout polish",
                "Wrapped top banners (including WinGet Queue) inside a pagePaddingPx inset strip, stripped extra vertical button margins, restored a compact single-row HStack on desktop widths, and aligned fixNode bold-width button measurement across InfoCardWrapped, ToolchainAdvisorPanel, and ToolCard / WindowsPathHealthBanner."
            ),
        ]
    ),
    ChangelogRelease(
        "0.9.5",
        "Fixed PkgPublish banner and narrow-viewport status bar overflow (bold-width link measurement matching Hyperlink), added minWidth(0) containment on the main content pane, and updated Antora docs for the Vibrato split.",
        "GitHub",
        "https://github.com/dev-centr/devhome/releases/tag/v0.9.5",
        [
            ChangelogHighlight(
                "grid",
                "PkgPublish banner & status bar layout fixes",
                "Switched the PkgPublish queue banner to explicit labels in a clamped wrapped layout, added minWidth(0) on the main content VStack and storage banner, and matched buildStatusBar linkW() to Hyperlink's bold-width reservation so 720x480 and 1280x820 render without overflow."
            ),
            ChangelogHighlight(
                "layers",
                "Antora docs updates",
                "Updated DevHome Antora source-id, overview, and Platforms index for the Vibrato split."
            ),
        ]
    ),
    ChangelogRelease(
        "0.9.4",
        "Fixed crisp DPI-matched ICON_BIG taskbar/Alt+Tab icon rendering via dui v0.8.7 (dropped invalid WM_SETICON(ICON_SMALL2) call), surfaced the live PkgPublish WinGet PR queue banner, migrated folder picking to native COM dialogs, and wired the staggered cross-stack theme transition queue.",
        "GitHub",
        "https://github.com/dev-centr/devhome/releases/tag/v0.9.4",
        [
            ChangelogHighlight(
                "settings",
                "Crisp DPI-matched taskbar & Alt+Tab icon",
                "Upgraded to dui v0.8.7 to stop WM_SETICON(ICON_SMALL2) from overwriting the 32x32/48x48 ICON_BIG handle with the 16x16 small icon when applying the live app icon.",
                "appearance.icons",
                "Open this setting"
            ),
            ChangelogHighlight(
                "grid",
                "PkgPublish WinGet PR queue banner",
                "Home now surfaces live PkgPublish WinGet PR queue status with a banner and tile badge."
            ),
            ChangelogHighlight(
                "layers",
                "Native COM folder picker & staggered theme queue",
                "Migrated folder picking to dui.window.file_dialog (supporting shell dialog interceptors) and wired the cross-stack staggered theme transition queue."
            ),
        ]
    ),
    ChangelogRelease(
        "0.9.3",
        "Fixed the live App Icon switcher crash (COM vtable bug in dui 0.8.2), added instant restart-free titlebar/taskbar/shortcut icon switching with progress and status feedback, persisted the selected icon across restarts, and bundled devhome-legacy.ico.",
        "GitHub",
        "https://github.com/dev-centr/devhome/releases/tag/v0.9.3",
        [
            ChangelogHighlight(
                "settings",
                "Live App Icon switcher — fixed & restart-free",
                "Swapping between Orbital Core and Classic Gable no longer freezes or crashes DevHome. It updates the rimless titlebar, live taskbar, Alt+Tab, and class icon immediately, then refreshes Start Menu, Desktop, and pinned taskbar shortcuts asynchronously with clear progress and result alerts.",
                "appearance.icons",
                "Open this setting"
            ),
            ChangelogHighlight(
                "layers",
                "Upgraded to dui v0.8.3 & bundled legacy icon",
                "Fixed the COM interface crash in dui.window.icon_apply, upgraded IconBrandPicker with explicit Use This Icon / Active Icon / Applying… controls, applied the saved appIconId at startup, and shipped devhome-legacy.ico in installers."
            ),
            ChangelogHighlight(
                "grid",
                "Seamless extended native Windows title bar",
                "Switched DevHome's Win32 windows to DWM extended-frame title bar integration with native Windows 11 Snap Layouts, native drag/resize, theme-synced DWM chrome, and native arrow hover cursors on minimize/maximize/close buttons."
            ),
        ]
    ),
    ChangelogRelease(
        "0.9.2",
        "Rebuilt against published dui v0.8.0, dew v0.1.27, devcentr-ui v0.4.0, and configui-binders v0.5.0.",
        "GitHub",
        "https://github.com/dev-centr/devhome/releases/tag/v0.9.2",
        [
            ChangelogHighlight(
                "layers",
                "DUI 0.8.0 & ecosystem toolkit upgrade",
                "Upgraded to dui v0.8.0, dew v0.1.27, devcentr-ui v0.4.0, and configui-binders v0.5.0 from published registry and release commits."
            ),
        ]
    ),
    ChangelogRelease(
        "0.9.1",
        "Fixed ASCII Start Menu shortcut description encoding and published against dui v0.7.3 / dew v0.1.27.",
        "GitHub",
        "https://github.com/dev-centr/devhome/releases/tag/v0.9.1",
        [
            ChangelogHighlight(
                "settings",
                "Clean Start Menu shortcut description",
                "Replaced the UTF-8 em dash in the NSIS installer shortcut comment with ASCII so Windows displays the DevCentr search description cleanly."
            ),
            ChangelogHighlight(
                "layers",
                "Published dependency pins",
                "Released against published dui v0.7.3 and dew v0.1.27 on code.dlang.org."
            ),
        ]
    ),
    ChangelogRelease(
        "0.9.0",
        "Renamed to DevHome across the app while keeping DevCentr Start Menu searchability, added edgeless What's new window, UAC-gated Program Files installer option, RepoDrive suite entry, env-reload Helper with bundled reload.exe, and upgraded to DUI 0.7 / devcentr-ui v0.3.0.",
        "GitHub",
        "https://github.com/dev-centr/devhome/releases/tag/v0.9.0",
        [
            ChangelogHighlight(
                "grid",
                "Renamed to DevHome",
                "Window titles, title bar, dialogs, CLI, and Start Menu shortcut now match WinGet and devcentr.org/devhome while staying discoverable when searching DevCentr via Programs\\DevCentr\\DevHome.lnk and App Paths."
            ),
            ChangelogHighlight(
                "download",
                "Edgeless What's new & UAC Program Files install",
                "What's new now opens in the edgeless launch window, and the Ibex installer supports both per-user and UAC-elevated Program Files installs."
            ),
            ChangelogHighlight(
                "settings",
                "RepoDrive & env-reload Helper",
                "Registered RepoDrive in the suite launcher with icons and registered the env-reload Helper with bundled reload.exe."
            ),
            ChangelogHighlight(
                "layers",
                "DUI 0.7 & rendering upgrades",
                "Upgraded to dui ~>0.7.0, devcentr-ui v0.3.0, and configui-binders v0.4.1 with synchronized ThemeMode, GlassRegion support, normalized Win32 raster policy, and CODE_ROOT-only hive lookup."
            ),
        ]
    ),
    ChangelogRelease(
        "0.8.0",
        "3-tier fallback installer (package manager → torrent → git provider download) with live availability checks, status icons and tooltips, explanation above live streaming activity, and an Open project page fallback button.",
        "GitHub",
        "https://github.com/dev-centr/devhome/releases/tag/v0.8.0",
        [
            ChangelogHighlight(
                "download",
                "3-tier fallback install pipeline",
                "Installs now try your OS package manager first, then distributed download (torrent), then direct git provider download (with live GitHub Releases asset lookup when winget is unavailable)."
            ),
            ChangelogHighlight(
                "shield",
                "Availability status strip & tooltips",
                "Above the install script activity, a concise 'Install method:' row shows each source's live availability icon with tooltips and a short explanation of which option was chosen."
            ),
            ChangelogHighlight(
                "grid",
                "Live activity & project page fallback",
                "Installer output streams directly inside the install modal with audit logging, and an 'Open project page' button appears whenever all install methods fail or are unavailable."
            ),
        ]
    ),
    ChangelogRelease(
        "0.7.0",
        "Real Dock/Detach Settings inside the breadcrumb, keyboard-only :focus-visible rings, CSS margin collapsing, wrapping compound button groups with square-corner option, live IconBrandPicker, DevCentr teal accent, AccentColorSelector with color wheel, defensive zoom sync, and VBlank-paced smooth middle-click autoscroll.",
        "GitHub",
        "https://github.com/dev-centr/devhome/releases/tag/v0.7.0",
        [
            ChangelogHighlight(
                "settings",
                "Real Dock ↔ Detach Settings & new hotkeys",
                "Settings now embeds directly beneath the Breadcrumb (with Detach, Light/Dark, and Open in UniConfig) or pops out into a separate same-process Win32 window. Shortcuts are now Ctrl+F (global) and Ctrl+Shift+F (in-page).",
                "appearance.theme",
                "Open this setting"
            ),
            ChangelogHighlight(
                "layers",
                "Themes, Accent Color Wheel & live App Icon picker",
                "Switch System/Light/Dark via a cohesive wrapping compound button group, pick preset or custom color-wheel accents (defaulting to DevCentr teal), and switch the live window/Start Menu icon in Settings.",
                "appearance.icons",
                "Open this setting"
            ),
            ChangelogHighlight(
                "grid",
                "Keyboard focus rings, margin collapsing & smooth scroll",
                "Upgraded to dew v0.1.25 / dui v0.5.0: Overflow.auto_ default eliminates clipped outlines, focus rings appear only on Tab navigation, vertical margins collapse cleanly, and middle-click autoscroll runs on a VBlank frame pacer.",
                "settings.rendering",
                "Open this setting"
            ),
        ]
    ),
    ChangelogRelease(
        "0.6.0",
        "Frame-synced ecosystem theming, deduplicated Projects app launcher, fixed Tools Launch/Install actions, zero-jitter sidebar with bottom-left Settings only, and instant launch overlays.",
        "GitHub",
        "https://github.com/dev-centr/devhome/releases/tag/v0.6.0",
        [
            ChangelogHighlight(
                "settings",
                "Frame-synced ecosystem theme selector",
                "All DevCentr apps now default to System Light/Dark and flip on the same display VBlank frame via devcentr-ui, with Monitor/Sun/Moon icons and preset swatch cards.",
                "appearance.theme",
                "Open this setting"
            ),
            ChangelogHighlight(
                "grid",
                "Single Projects app & fixed Tools launchers",
                "Removed the duplicate Project Browser tile and sidebar entry so Projects is the single unified workspace app, fixed the Tools Launch loop-capture bug, and simplified Install copy."
            ),
            ChangelogHighlight(
                "layers",
                "Zero-jitter sidebar & instant launch overlays",
                "Sidebar rows now use DUI 0.4.0 NavRow with pointer cursors and zero layout jump. Settings sits bottom-left only (with Open in UniConfig… inside Settings), and launching apps shows their splash.kdl overlay until ready."
            ),
        ]
    ),
    ChangelogRelease(
        "0.5.0",
        "Default container clipping everywhere, instant pre-warmed Settings with Icon & Brand Archive, non-stretching square Home tiles with Install modal, and detachable embedded virtual terminal.",
        "GitHub",
        "https://github.com/dev-centr/devhome/releases/tag/v0.5.0",
        [
            ChangelogHighlight(
                "shield",
                "Default container clipping (dew v0.1.24 / dui v0.3.0)",
                "Every layout container and leaf text node now clips by default with explicit Overflow.visible opt-out, eliminating overflowing buttons and badges at narrow viewports."
            ),
            ChangelogHighlight(
                "grid",
                "Fixed-aspect Home tiles & Install modal",
                "Square app tiles keep a crisp 156x156 aspect ratio and add more columns as space grows. Clicking an uninstalled app opens a dedicated Install modal showing its icon and exact catalog script."
            ),
            ChangelogHighlight(
                "settings",
                "Instant warm-cached Settings & Icon Archive",
                "Settings pre-warms silently with the fast GDI backend, hides warm on close, supports Dock/Detach, and includes an Icon & Brand Archive comparing the new teal-green & white Home mark against history."
            ),
            ChangelogHighlight(
                "code",
                "Embedded virtual terminal & Plus Shell",
                "Repository Terminal adds a lazy ConPTY + VT100 Virtual Terminal view alongside Command Blocks, with Plus Shell support and a Detach to Window action for context-linked standalone shells.",
                "terminal.shell",
                "Open this setting"
            ),
        ]
    ),
    ChangelogRelease(
        "0.4.0",
        "DevCentr Home now uses a calm nested workspace, square full-color app cards with noun titles, and script-installed standalone tools.",
        "GitHub",
        "https://github.com/dev-centr/devhome/releases/tag/v0.4.0",
        [
            ChangelogHighlight(
                "grid",
                "Square full-color launcher cards",
                "Wide text-heavy home cards are replaced by a clean grid of square tiles featuring each app's full-color icon and crisp noun titles like Projects, Tools, and Storage."
            ),
            ChangelogHighlight(
                "layers",
                "Nested workspace instead of a flat sidebar maze",
                "14 flat sidebar entries are consolidated into five clear areas: Home, Project Browser, Tools, Environments, and Storage — with a collapsible sidebar toggle for pure launcher focus."
            ),
            ChangelogHighlight(
                "download",
                "Unbundled DevCentr tools",
                "Standalone apps including Projects, Vibrato, Meditation, UniConfig, Font Browser, Chat Atlas, Rundock, and Pathman install through the same equivalence-rules-cli scripting pipeline.",
                "workspace.sources",
                "Open this setting"
            ),
            ChangelogHighlight(
                "settings",
                "Real UniConfig and Settings icons",
                "Fixed the misplaced Vibrato mark on the UniConfig and Settings footer links. Settings now links directly to UniConfig for editing ui-settings.json and engine defaults.",
                "appearance.scrollbars",
                "Open this setting"
            ),
            ChangelogHighlight(
                "code",
                "Meditation editor integration",
                "Launch or install Meditation — DevCentr's fast native code editor with warm-resident launcher, memory-mapped open, and Alt+Z soft-wrap — directly from Home."
            ),
        ]
    ),
];
