/**
 * Chrome, sidebar, and full-color launcher icon helpers for DevHome.
 *
 * Uses explicit `IconGlyph*` bindings for pinned footer entries (UniConfig,
 * Settings) so out-of-range page indices can never fall back to the wrong mark.
 */
module ui.icons;

import dui;
import dui.icons_lucide;
public import ui.app_icons;

/// Toolbar / status icons.
enum ChromeIcon
{
    sun,
    moon,
    settings,
    feedback,
    help,
    home,
    refresh,
    inspect,
}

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

static immutable IconGlyph iconEnvironments = IconGlyph("environments", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.75f, true, ColorRgba.init, [
        IconPrim.moveTo(12f, 4f),
        IconPrim.lineTo(20f, 8.5f),
        IconPrim.lineTo(12f, 13f),
        IconPrim.lineTo(4f, 8.5f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.accent, false, 1.75f, true, ColorRgba.init, [
        IconPrim.moveTo(4f, 13.5f),
        IconPrim.lineTo(12f, 18f),
        IconPrim.lineTo(20f, 13.5f),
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

static immutable IconGlyph iconDependencies = IconGlyph("dependencies", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.75f, true, ColorRgba.init, [
        IconPrim.circle(6f, 6.5f, 2.5f),
        IconPrim.circle(18f, 6.5f, 2.5f),
        IconPrim.circle(12f, 17.5f, 2.5f),
    ]),
    IconLayer(IconColorSlot.accent, false, 1.6f, true, ColorRgba.init, [
        IconPrim.line(8.2f, 7.6f, 10.6f, 15.2f),
        IconPrim.line(15.8f, 7.6f, 13.4f, 15.2f),
        IconPrim.line(8.5f, 6.5f, 15.5f, 6.5f),
    ]),
]);

/// Vibrato mark (#11, exact 1.00p cosine silhouette) — strictly for referencing Vibrato itself, never DevHome/UniConfig/Settings.
static immutable IconGlyph iconVibratoMark = IconGlyph("vibrato-mark", 24f, [
    IconLayer(IconColorSlot.accent, true, 0f, true, ColorRgba.init, [
        IconPrim.moveTo(1.69f, 3.00f),
        IconPrim.cubicTo(3.57f, 3.00f, 5.21f, 7.52f, 6.84f, 12.00f),
        IconPrim.cubicTo(5.21f, 10.21f, 3.57f, 8.40f, 1.69f, 8.40f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.accent, true, 0f, true, ColorRgba.init, [
        IconPrim.moveTo(6.84f, 12.00f),
        IconPrim.cubicTo(8.48f, 16.48f, 10.12f, 21.00f, 12.00f, 21.00f),
        IconPrim.cubicTo(13.88f, 21.00f, 15.52f, 16.48f, 17.15f, 12.00f),
        IconPrim.cubicTo(15.52f, 13.79f, 13.88f, 15.60f, 12.00f, 15.60f),
        IconPrim.cubicTo(10.12f, 15.60f, 8.48f, 13.79f, 6.84f, 12.00f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.accent, true, 0f, true, ColorRgba.init, [
        IconPrim.moveTo(17.15f, 12.00f),
        IconPrim.cubicTo(18.79f, 7.52f, 20.43f, 3.00f, 22.31f, 3.00f),
        IconPrim.lineTo(22.31f, 8.40f),
        IconPrim.cubicTo(20.43f, 8.40f, 18.79f, 10.21f, 17.15f, 12.00f),
        IconPrim.close(),
    ]),
]);

/// Circled question mark for the Help dropdown.
static immutable IconGlyph iconHelp = IconGlyph("help", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.75f, true, ColorRgba.init, [
        IconPrim.circle(12f, 12f, 9f),
        IconPrim.moveTo(9.15f, 9.35f),
        IconPrim.cubicTo(9.15f, 7.35f, 10.55f, 6.25f, 12.05f, 6.25f),
        IconPrim.cubicTo(13.75f, 6.25f, 15.15f, 7.45f, 15.15f, 9.25f),
        IconPrim.cubicTo(15.15f, 11.05f, 12.35f, 11.45f, 12.15f, 13.55f),
        IconPrim.line(12.15f, 13.55f, 12.15f, 14.55f),
    ]),
    IconLayer(IconColorSlot.fg, true, 0f, true, ColorRgba.init, [
        IconPrim.circle(12.15f, 17.15f, 0.85f),
    ]),
]);

/// Sidebar toggle glyph (simple panel rail icon).
static immutable IconGlyph iconSidebarToggle = IconGlyph("sidebar-toggle", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.75f, true, ColorRgba.init, [
        IconPrim.rect(3.5f, 4.5f, 17f, 15f, 2f),
        IconPrim.line(9f, 4.5f, 9f, 19.5f),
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
    case ChromeIcon.help:
        return &iconHelp;
    case ChromeIcon.home:
        return &iconHome;
    case ChromeIcon.refresh:
        return &iconRefresh;
    case ChromeIcon.inspect:
        return &iconInspect;
    }
}

/// Vector icon for the 6 top-level DevHome pages (`Page` in app.d):
/// 0=home, 1=browse, 2=tools, 3=environments, 4=storage, 5=dependencies.
const(IconGlyph)* pageIcon(size_t pageIndex) @trusted
{
    switch (pageIndex)
    {
    case 0: return &iconHome;
    case 1: return &iconProjects;
    case 2: return &iconTools;
    case 3: return &iconEnvironments;
    case 4: return &iconStorage;
    case 5: return &iconDependencies;
    default: return &appIconDevHome;
    }
}

/// Full-color rounded app-tile icon for core DevHome views on the Home launcher grid.
const(IconGlyph)* pageFeatureIcon(size_t pageIndex) @trusted
{
    switch (pageIndex)
    {
    case 0: return &appIconDevHome;
    case 1: return &appIconProjectBrowser;
    case 2: return &appIconTools;
    case 3: return &appIconEnvironments;
    case 4: return &appIconStorage;
    case 5: return &iconDependencies;
    default: return &appIconDevHome;
    }
}

/// Dedicated icon pointers for pinned footer items (never out-of-range pageIndex fallback).
const(IconGlyph)* uniConfigIconPtr() @trusted @nogc pure nothrow
{
    return &appIconUniConfig;
}

const(IconGlyph)* settingsIconPtr() @trusted
{
    return lucideSettings();
}

const(IconGlyph)* devHomeBrandIconPtr() @trusted @nogc pure nothrow
{
    return &appIconDevHome;
}

/// Active DevHome brand mark matching `uiSettings.appIconId` (`"current"` or `"legacy"`).
const(IconGlyph)* devHomeBrandIconFor(string iconId) @trusted @nogc pure nothrow
{
    return iconId == "legacy" ? &appIconDevHomeLegacy : &appIconDevHome;
}

/// Compact themed vector icon button for the top bar and toolbars.
Widget themedIconButton(ChromeIcon icon, ClickHandler onClick,
    ButtonVariant variant = ButtonVariant.plain, bool disabled = false) @safe
{
    return VectorIconButton(chromeGlyphPtr(icon), onClick, variant, disabled, 30, 16);
}

string sidebarFocusKey(size_t pageIndex) @safe @nogc pure nothrow
{
    static immutable string[6] keys = [
        "nav:home",
        "nav:browse",
        "nav:tools",
        "nav:environments",
        "nav:storage",
        "nav:dependencies",
    ];
    return pageIndex < keys.length ? keys[pageIndex] : "nav:unknown";
}

/// Sidebar row taking an explicit icon glyph — delegates to zero-jitter `dui.NavRow`.
Widget sidebarNavRowWithIcon(const(IconGlyph)* icon, const(char)[] label, bool selected,
    ClickHandler onClick, string focusKeyStr, bool isExternal = false) @trusted
{
    return NavRow(icon, label, selected, onClick, focusKeyStr,
        isExternal ? lucideExternalLink() : null);
}

/// Sidebar row for a top-level `Page` index.
Widget sidebarNavRow(size_t pageIndex, const(char)[] label, bool selected, ClickHandler onClick,
    bool isExternal = false, string focusKeyOverride = null) @trusted
{
    return sidebarNavRowWithIcon(
        pageIcon(pageIndex),
        label,
        selected,
        onClick,
        focusKeyOverride.length ? focusKeyOverride : sidebarFocusKey(pageIndex),
        isExternal
    );
}

unittest
{
    bool[string] seen;
    foreach (idx; 0 .. 6)
    {
        const k = sidebarFocusKey(idx);
        assert(k.length > 4 && k[0 .. 4] == "nav:");
        assert((k in seen) is null, "Duplicate sidebarFocusKey");
        seen[k] = true;
    }
    assert(sidebarFocusKey(0) == "nav:home");
    assert(sidebarFocusKey(1) == "nav:browse");
    assert(sidebarFocusKey(2) == "nav:tools");
    assert(sidebarFocusKey(3) == "nav:environments");
    assert(sidebarFocusKey(4) == "nav:storage");
    assert(sidebarFocusKey(5) == "nav:dependencies");
    assert(sidebarFocusKey(99) == "nav:unknown");

    // Guarantee UniConfig, Settings, and DevHome NEVER fall back to the Vibrato wave mark.
    assert(uniConfigIconPtr() !is &iconVibratoMark);
    assert(settingsIconPtr() !is &iconVibratoMark);
    assert(devHomeBrandIconPtr() !is &iconVibratoMark);
    assert(chromeGlyphPtr(ChromeIcon.help) is &iconHelp);
    assert(iconHelp.layers.length >= 2);
    assert(devHomeBrandIconFor("current") is &appIconDevHome);
    assert(devHomeBrandIconFor("legacy") is &appIconDevHomeLegacy);
    assert(devHomeBrandIconFor("unknown") is &appIconDevHome);
    assert(pageIcon(99) !is &iconVibratoMark);
}
