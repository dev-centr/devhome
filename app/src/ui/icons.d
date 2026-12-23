/**
 * Chrome & sidebar vector icons for Vibrato (built on `dew.icon`).
 *
 * Replaces single-color Unicode symbol fallbacks with crisp multi-slot
 * vector geometry that recolors dynamically with Light / Dark themes.
 */
module ui.icons;

import dui;
import dui.icons_lucide;

/// Toolbar / status icons.
enum ChromeIcon
{
    sun,
    moon,
    settings,
    feedback,
    home,
    refresh,
    inspect,
}

// Sidebar / Vibrato-specific multi-slot vector glyphs (24x24 viewBox)
static immutable IconGlyph iconProjects = IconGlyph("projects", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.75f, true, ColorRgba.init, [
        IconPrim.moveTo(3f, 6.5f),
        IconPrim.lineTo(9.2f, 6.5f),
        IconPrim.lineTo(11.2f, 8.8f),
        IconPrim.lineTo(20.5f, 8.8f),
        IconPrim.lineTo(20.5f, 19f),
        IconPrim.lineTo(3f, 19f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.accent, false, 1.6f, true, ColorRgba.init, [
        IconPrim.line(7f, 13.8f, 17f, 13.8f),
    ]),
]);

static immutable IconGlyph iconAnalysis = IconGlyph("analysis", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.75f, true, ColorRgba.init, [
        IconPrim.moveTo(12f, 3.5f),
        IconPrim.lineTo(20f, 12f),
        IconPrim.lineTo(12f, 20.5f),
        IconPrim.lineTo(4f, 12f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.accent, true, 0f, true, ColorRgba.init, [
        IconPrim.circle(12f, 12f, 2.4f),
    ]),
]);

static immutable IconGlyph iconTools = IconGlyph("tools", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.75f, true, ColorRgba.init, [
        IconPrim.line(5f, 19f, 14f, 10f),
        IconPrim.moveTo(13.5f, 6.5f),
        IconPrim.lineTo(17.5f, 10.5f),
        IconPrim.lineTo(19.5f, 8.5f),
        IconPrim.lineTo(15.5f, 4.5f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.accent, false, 1.7f, true, ColorRgba.init, [
        IconPrim.line(16.5f, 13.5f, 19.5f, 19f),
    ]),
]);

static immutable IconGlyph iconWorkflows = IconGlyph("workflows", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.75f, true, ColorRgba.init, [
        IconPrim.rect(3.5f, 4.5f, 6.5f, 5.5f, 1f),
        IconPrim.rect(14f, 14f, 6.5f, 5.5f, 1f),
    ]),
    IconLayer(IconColorSlot.accent, false, 1.75f, true, ColorRgba.init, [
        IconPrim.moveTo(10f, 7.2f),
        IconPrim.lineTo(17.2f, 7.2f),
        IconPrim.lineTo(17.2f, 14f),
    ]),
]);

static immutable IconGlyph iconInfra = IconGlyph("infra", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.75f, true, ColorRgba.init, [
        IconPrim.rect(4f, 4f, 16f, 5.5f, 1.5f),
        IconPrim.rect(4f, 14.5f, 16f, 5.5f, 1.5f),
    ]),
    IconLayer(IconColorSlot.accent, true, 0f, true, ColorRgba.init, [
        IconPrim.circle(7.2f, 6.75f, 1.1f),
        IconPrim.circle(7.2f, 17.25f, 1.1f),
    ]),
]);

static immutable IconGlyph iconInstall = IconGlyph("install", 24f, [
    IconLayer(IconColorSlot.accent, false, 1.85f, true, ColorRgba.init, [
        IconPrim.circle(12f, 12f, 8.5f),
        IconPrim.line(12f, 8f, 12f, 16f),
        IconPrim.line(8f, 12f, 16f, 12f),
    ]),
]);

static immutable IconGlyph iconAdvisor = IconGlyph("advisor", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.75f, true, ColorRgba.init, [
        IconPrim.circle(12f, 12f, 8.5f),
    ]),
    IconLayer(IconColorSlot.accent, false, 1.75f, true, ColorRgba.init, [
        IconPrim.moveTo(10f, 14f),
        IconPrim.lineTo(15.5f, 8.5f),
        IconPrim.lineTo(14f, 14f),
        IconPrim.close(),
    ]),
]);

static immutable IconGlyph iconWsl = IconGlyph("wsl", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.75f, true, ColorRgba.init, [
        IconPrim.rect(3.5f, 4.5f, 17f, 15f, 2f),
    ]),
    IconLayer(IconColorSlot.accent, false, 1.75f, true, ColorRgba.init, [
        IconPrim.moveTo(7.5f, 9.5f),
        IconPrim.lineTo(10.5f, 12f),
        IconPrim.lineTo(7.5f, 14.5f),
        IconPrim.line(12f, 14.5f, 16.5f, 14.5f),
    ]),
]);

static immutable IconGlyph iconFlutter = IconGlyph("flutter", 24f, [
    IconLayer(IconColorSlot.accent, false, 1.8f, true, ColorRgba.init, [
        IconPrim.moveTo(13.5f, 3.5f),
        IconPrim.lineTo(5.5f, 11.5f),
        IconPrim.lineTo(8.5f, 14.5f),
        IconPrim.lineTo(19.5f, 3.5f),
        IconPrim.moveTo(14f, 11.5f),
        IconPrim.lineTo(10f, 15.5f),
        IconPrim.lineTo(14f, 19.5f),
        IconPrim.lineTo(19.5f, 19.5f),
    ]),
]);

static immutable IconGlyph iconTasks = IconGlyph("tasks", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.75f, true, ColorRgba.init, [
        IconPrim.rect(4f, 4f, 16f, 16f, 2.5f),
    ]),
    IconLayer(IconColorSlot.success, false, 1.9f, true, ColorRgba.init, [
        IconPrim.moveTo(8f, 12.2f),
        IconPrim.lineTo(10.8f, 15f),
        IconPrim.lineTo(16.2f, 9f),
    ]),
]);

static immutable IconGlyph iconRules = IconGlyph("rules", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.75f, true, ColorRgba.init, [
        IconPrim.line(4.5f, 7f, 19.5f, 7f),
        IconPrim.line(4.5f, 12f, 19.5f, 12f),
        IconPrim.line(4.5f, 17f, 15f, 17f),
    ]),
    IconLayer(IconColorSlot.accent, true, 0f, true, ColorRgba.init, [
        IconPrim.circle(18f, 17f, 2f),
    ]),
]);

static immutable IconGlyph iconExtensions = IconGlyph("extensions", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.75f, true, ColorRgba.init, [
        IconPrim.rect(4f, 10.5f, 9.5f, 9.5f, 1.5f),
        IconPrim.rect(4f, 4f, 6.5f, 4.5f, 1f),
    ]),
    IconLayer(IconColorSlot.accent, false, 1.75f, true, ColorRgba.init, [
        IconPrim.rect(13.5f, 4f, 6.5f, 6.5f, 1.5f),
    ]),
]);

static immutable IconGlyph iconHelpers = IconGlyph("helpers", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.75f, true, ColorRgba.init, [
        IconPrim.circle(12f, 12f, 8.5f),
    ]),
    IconLayer(IconColorSlot.warning, false, 1.85f, true, ColorRgba.init, [
        IconPrim.moveTo(13f, 6.5f),
        IconPrim.lineTo(9f, 12.5f),
        IconPrim.lineTo(12.5f, 12.5f),
        IconPrim.lineTo(11f, 17.5f),
    ]),
]);

static immutable IconGlyph iconFonts = IconGlyph("fonts", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.85f, true, ColorRgba.init, [
        IconPrim.moveTo(5f, 19f),
        IconPrim.lineTo(10.5f, 5f),
        IconPrim.lineTo(16f, 19f),
        IconPrim.line(7f, 14.2f, 14f, 14.2f),
    ]),
    IconLayer(IconColorSlot.accent, false, 1.75f, true, ColorRgba.init, [
        IconPrim.line(17f, 11f, 21f, 11f),
        IconPrim.line(19f, 11f, 19f, 19f),
    ]),
]);

static immutable IconGlyph iconStorage = IconGlyph("storage", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.75f, true, ColorRgba.init, [
        IconPrim.rect(4f, 4.5f, 16f, 6f, 2f),
        IconPrim.rect(4f, 13.5f, 16f, 6f, 2f),
    ]),
    IconLayer(IconColorSlot.accent, true, 0f, true, ColorRgba.init, [
        IconPrim.circle(16.5f, 7.5f, 1.2f),
        IconPrim.circle(16.5f, 16.5f, 1.2f),
    ]),
]);

static immutable IconGlyph iconVibratoMark = IconGlyph("vibrato-mark", 24f, [
    IconLayer(IconColorSlot.accent, false, 2.1f, true, ColorRgba.init, [
        IconPrim.moveTo(3f, 7f),
        IconPrim.cubicTo(6f, 7f, 8.5f, 18f, 12f, 18f),
        IconPrim.cubicTo(15.5f, 18f, 18f, 7f, 21f, 7f),
    ]),
]);

const(IconGlyph)* chromeGlyphPtr(ChromeIcon icon) @trusted
{
    final switch (icon)
    {
    case ChromeIcon.sun:
        return lucideSun();
    case ChromeIcon.moon:
        return lucideMoon();
    case ChromeIcon.settings:
        return lucideSettings();
    case ChromeIcon.feedback:
        return &iconFeedback;
    case ChromeIcon.home:
        return &iconHome;
    case ChromeIcon.refresh:
        return &iconRefresh;
    case ChromeIcon.inspect:
        return &iconInspect;
    }
}

/// Vector icon for a sidebar page index (matches `Page` / `pageLabels` in app.d).
const(IconGlyph)* pageIcon(size_t pageIndex) @trusted
{
    static immutable const(IconGlyph)*[] icons = [
        &iconHome,       // home
        &iconProjects,   // browse
        &iconAnalysis,   // project
        &iconTools,      // tools
        &iconHelpers,    // helpers
        &iconWorkflows,  // workflows
        &iconInfra,      // infra
        &iconInstall,    // install
        &iconAdvisor,    // advisor
        &iconWsl,        // wsl
        &iconFlutter,    // flutter
        &iconTasks,      // tasks
        &iconRules,      // rules
        &iconExtensions, // extensions
        &iconFonts,      // fonts
        &iconAnalysis,   // chatSearch
        null,            // scripting
        &iconStorage,    // storage
        &iconSettingsCog,// settings
    ];
    if (pageIndex == 16)
        return lucideCpu();
    if (pageIndex >= icons.length || icons[pageIndex] is null)
        return &iconVibratoMark;
    return icons[pageIndex];
}

/// Large feature glyph for Home page cards (Lucide vector set + Vibrato multi-slot icons).
const(IconGlyph)* pageFeatureIcon(size_t pageIndex) @trusted
{
    switch (pageIndex)
    {
    case 1: return lucideLayers();
    case 2: return lucideBookOpen();
    case 3: return lucideWrench();
    case 4: return lucideBug();
    case 5: return lucideTerminal();
    case 6: return lucideGlobe();
    case 7: return lucidePlus();
    case 8: return lucideSlidersHorizontal();
    case 9: return lucideTerminal();
    case 10: return lucideCode();
    case 11: return lucideListTodo();
    case 12: return lucideShield();
    case 13: return lucideLayers();
    case 14: return lucideType();
    case 15: return lucideMessageSquare();
    case 16: return lucideCpu();
    case 17: return &iconStorage;
    case 18: return lucideSettings();
    default: return pageIcon(pageIndex);
    }
}

/// Compact themed vector icon button for the top bar and toolbars.
Widget themedIconButton(ChromeIcon icon, ClickHandler onClick,
    ButtonVariant variant = ButtonVariant.plain, bool disabled = false) @safe
{
    return VectorIconButton(chromeGlyphPtr(icon), onClick, variant, disabled, 30, 16);
}

string sidebarFocusKey(size_t pageIndex) @safe @nogc pure nothrow
{
    static immutable string[20] keys = [
        "nav:home",
        "nav:browse",
        "nav:project",
        "nav:tools",
        "nav:helpers",
        "nav:workflows",
        "nav:infra",
        "nav:install",
        "nav:advisor",
        "nav:wsl",
        "nav:flutter",
        "nav:tasks",
        "nav:rules",
        "nav:extensions",
        "nav:fonts",
        "nav:chatSearch",
        "nav:scripting",
        "nav:storage",
        "nav:settings",
        "nav:uniconfig",
    ];
    return pageIndex < keys.length ? keys[pageIndex] : "nav:unknown";
}

/// Sidebar row: crisp multi-slot vector icon + label + optional external-link glyph.
Widget sidebarNavRow(size_t pageIndex, const(char)[] label, bool selected, ClickHandler onClick,
    bool isExternal = false) @trusted
{
    Widget[] children = [
        VectorIcon(pageIcon(pageIndex), 16),
        Label(label, LabelStyle.secondary).flexGrow(1),
    ];
    if (isExternal)
        children ~= VectorIcon(lucideExternalLink(), 13);
    auto row = HStack(children).spacing(8).paddingXY(8, 6).alignItems(AlignItems.Center)
        .width(Length.percent(100)).focusable().focusKey(sidebarFocusKey(pageIndex)).onClick(onClick);
    return hintSurface(row, selected ? SurfaceRole.listRowSelected : SurfaceRole.listRow, false, 6);
}

unittest
{
    bool[string] seen;
    foreach (idx; 0 .. 20)
    {
        const k = sidebarFocusKey(idx);
        assert(k.length > 4 && k[0 .. 4] == "nav:");
        assert((k in seen) is null, "Duplicate sidebarFocusKey");
        seen[k] = true;
    }
    assert(sidebarFocusKey(4) == "nav:helpers");
    assert(sidebarFocusKey(6) == "nav:infra");
    assert(sidebarFocusKey(3) == "nav:tools");
    assert(sidebarFocusKey(17) == "nav:storage");
    assert(sidebarFocusKey(18) == "nav:settings");
    assert(sidebarFocusKey(99) == "nav:unknown");
}
