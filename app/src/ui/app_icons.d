/// Full-color rounded-square app-tile icons for DevHome and sibling apps.
/// Every glyph uses `IconColorSlot.custom` so icons render in full color consistently
/// across Win32 ClearType GDI, Vello GPU, and headless SoftwareBackend.
module ui.app_icons;

import dew.icon;
import dew.display_list : ColorRgba;

private enum tileDark = ColorRgba(0x16, 0x1B, 0x26, 255);
private enum rimDark = ColorRgba(0x2B, 0x33, 0x45, 255);

/// DevHome: Orbital Core — bold open C-orbit, satellite node, and 45° diamond hub.
static immutable IconGlyph appIconDevHome = IconGlyph("devhome-app", 128f, [
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x0B, 0x16, 0x1C, 255), [
        IconPrim.rect(0f, 0f, 128f, 128f, 28f),
    ]),
    IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x1E, 0x3A, 0x42, 255), [
        IconPrim.rect(1f, 1f, 126f, 126f, 27f),
    ]),
    IconLayer(IconColorSlot.custom, false, 14.4f, true, ColorRgba(0x14, 0xB8, 0xA6, 255), [
        IconPrim.moveTo(90.75f, 88.09f),
        IconPrim.cubicTo(77.12f, 103.23f, 53.65f, 104.05f, 38.99f, 89.90f),
        IconPrim.cubicTo(24.34f, 75.74f, 24.34f, 52.26f, 38.99f, 38.10f),
        IconPrim.cubicTo(53.65f, 23.95f, 77.12f, 24.77f, 90.75f, 39.91f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x2D, 0xD4, 0xBF, 255), [
        IconPrim.circle(100f, 64f, 7.2f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x2D, 0xD4, 0xBF, 255), [
        IconPrim.moveTo(61.5f, 47.27f),
        IconPrim.quadTo(64f, 44.77f, 66.5f, 47.27f),
        IconPrim.lineTo(80.73f, 61.5f),
        IconPrim.quadTo(83.23f, 64f, 80.73f, 66.5f),
        IconPrim.lineTo(66.5f, 80.73f),
        IconPrim.quadTo(64f, 83.23f, 61.5f, 80.73f),
        IconPrim.lineTo(47.27f, 66.5f),
        IconPrim.quadTo(44.77f, 64f, 47.27f, 61.5f),
        IconPrim.close(),
    ]),
]);

/// UniConfig Config Panel: dark slate tile, warm off-white interlocking cards, teal slider key.
static immutable IconGlyph appIconUniConfig = IconGlyph("uniconfig-app", 128f, [
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x18, 0x1A, 0x1F, 255), [
        IconPrim.rect(0f, 0f, 128f, 128f, 28f),
    ]),
    IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x2A, 0x2F, 0x3A, 255), [
        IconPrim.rect(1f, 1f, 126f, 126f, 27f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xF4, 0xF4, 0xF5, 255), [
        IconPrim.rect(22f, 24f, 84f, 22f, 6f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x14, 0xB8, 0xA6, 255), [
        IconPrim.rect(22f, 53f, 84f, 22f, 6f),
        IconPrim.rect(68f, 44f, 18f, 12f, 3f),
        IconPrim.rect(42f, 72f, 18f, 12f, 3f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xE4, 0xE4, 0xE7, 255), [
        IconPrim.rect(22f, 82f, 84f, 22f, 6f),
    ]),
]);

/// DevCentr Projects: three-column layout tile (nav tree, teal active pane, context rail).
static immutable IconGlyph appIconProjects = IconGlyph("projects-app", 128f, [
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x14, 0x1C, 0x2B, 255), [
        IconPrim.rect(0f, 0f, 128f, 128f, 28f),
    ]),
    IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x28, 0x35, 0x4A, 255), [
        IconPrim.rect(1f, 1f, 126f, 126f, 27f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x33, 0x41, 0x55, 255), [
        IconPrim.rect(18f, 24f, 26f, 80f, 7f),
        IconPrim.rect(94f, 24f, 16f, 80f, 7f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x2D, 0xD4, 0xBF, 255), [
        IconPrim.rect(50f, 24f, 38f, 80f, 7f),
    ]),
    IconLayer(IconColorSlot.custom, false, 5f, true, ColorRgba(0xE8, 0xEE, 0xF7, 255), [
        IconPrim.line(24f, 40f, 38f, 40f),
        IconPrim.line(28f, 56f, 38f, 56f),
        IconPrim.line(28f, 72f, 38f, 72f),
        IconPrim.line(24f, 88f, 38f, 88f),
    ]),
    IconLayer(IconColorSlot.custom, false, 5f, true, ColorRgba(0x0F, 0x17, 0x2A, 255), [
        IconPrim.line(58f, 42f, 80f, 42f),
        IconPrim.line(58f, 58f, 80f, 58f),
        IconPrim.line(58f, 74f, 72f, 74f),
    ]),
]);

/// Vibrato (#11): slate tile with exact 1.00-period (360°) trough-centered RGB Prism wave.
static immutable IconGlyph appIconVibrato = IconGlyph("vibrato-app", 128f, [
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x16, 0x20, 0x32, 255), [
        IconPrim.rect(0f, 0f, 128f, 128f, 28.0f),
    ]),
    IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x2A, 0x39, 0x52, 255), [
        IconPrim.rect(1f, 1f, 126f, 126f, 27.0f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0x2E, 0x3B, 255), [
        IconPrim.moveTo(9.00f, 41.44f),
        IconPrim.cubicTo(19.05f, 41.44f, 27.78f, 52.76f, 36.50f, 64.00f),
        IconPrim.cubicTo(27.78f, 54.44f, 19.05f, 44.80f, 9.00f, 44.80f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0x2E, 0x3B, 255), [
        IconPrim.moveTo(36.50f, 64.00f),
        IconPrim.cubicTo(45.22f, 75.24f, 53.95f, 86.56f, 64.00f, 86.56f),
        IconPrim.cubicTo(74.05f, 86.56f, 82.78f, 75.24f, 91.50f, 64.00f),
        IconPrim.cubicTo(82.78f, 73.56f, 74.05f, 83.20f, 64.00f, 83.20f),
        IconPrim.cubicTo(53.95f, 83.20f, 45.22f, 73.56f, 36.50f, 64.00f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0x2E, 0x3B, 255), [
        IconPrim.moveTo(91.50f, 64.00f),
        IconPrim.cubicTo(100.22f, 52.76f, 108.95f, 41.44f, 119.00f, 41.44f),
        IconPrim.lineTo(119.00f, 44.80f),
        IconPrim.cubicTo(108.95f, 44.80f, 100.22f, 54.44f, 91.50f, 64.00f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xE4, 0x5E, 255), [
        IconPrim.moveTo(9.00f, 38.08f),
        IconPrim.cubicTo(19.05f, 38.08f, 27.78f, 51.09f, 36.50f, 64.00f),
        IconPrim.cubicTo(27.78f, 52.76f, 19.05f, 41.44f, 9.00f, 41.44f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xE4, 0x5E, 255), [
        IconPrim.moveTo(36.50f, 64.00f),
        IconPrim.cubicTo(45.22f, 76.91f, 53.95f, 89.92f, 64.00f, 89.92f),
        IconPrim.cubicTo(74.05f, 89.92f, 82.78f, 76.91f, 91.50f, 64.00f),
        IconPrim.cubicTo(82.78f, 75.24f, 74.05f, 86.56f, 64.00f, 86.56f),
        IconPrim.cubicTo(53.95f, 86.56f, 45.22f, 75.24f, 36.50f, 64.00f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xE4, 0x5E, 255), [
        IconPrim.moveTo(91.50f, 64.00f),
        IconPrim.cubicTo(100.22f, 51.09f, 108.95f, 38.08f, 119.00f, 38.08f),
        IconPrim.lineTo(119.00f, 41.44f),
        IconPrim.cubicTo(108.95f, 41.44f, 100.22f, 52.76f, 91.50f, 64.00f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xFF, 0xFF, 255), [
        IconPrim.moveTo(9.00f, 22.72f),
        IconPrim.cubicTo(19.05f, 22.72f, 27.78f, 43.44f, 36.50f, 64.00f),
        IconPrim.cubicTo(27.78f, 51.09f, 19.05f, 38.08f, 9.00f, 38.08f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xFF, 0xFF, 255), [
        IconPrim.moveTo(36.50f, 64.00f),
        IconPrim.cubicTo(45.22f, 84.56f, 53.95f, 105.28f, 64.00f, 105.28f),
        IconPrim.cubicTo(74.05f, 105.28f, 82.78f, 84.56f, 91.50f, 64.00f),
        IconPrim.cubicTo(82.78f, 76.91f, 74.05f, 89.92f, 64.00f, 89.92f),
        IconPrim.cubicTo(53.95f, 89.92f, 45.22f, 76.91f, 36.50f, 64.00f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xFF, 0xFF, 255), [
        IconPrim.moveTo(91.50f, 64.00f),
        IconPrim.cubicTo(100.22f, 43.44f, 108.95f, 22.72f, 119.00f, 22.72f),
        IconPrim.lineTo(119.00f, 38.08f),
        IconPrim.cubicTo(108.95f, 38.08f, 100.22f, 51.09f, 91.50f, 64.00f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x22, 0xEE, 0xFF, 255), [
        IconPrim.moveTo(9.00f, 19.36f),
        IconPrim.cubicTo(19.05f, 19.36f, 27.78f, 41.76f, 36.50f, 64.00f),
        IconPrim.cubicTo(27.78f, 43.44f, 19.05f, 22.72f, 9.00f, 22.72f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x22, 0xEE, 0xFF, 255), [
        IconPrim.moveTo(36.50f, 64.00f),
        IconPrim.cubicTo(45.22f, 86.24f, 53.95f, 108.64f, 64.00f, 108.64f),
        IconPrim.cubicTo(74.05f, 108.64f, 82.78f, 86.24f, 91.50f, 64.00f),
        IconPrim.cubicTo(82.78f, 84.56f, 74.05f, 105.28f, 64.00f, 105.28f),
        IconPrim.cubicTo(53.95f, 105.28f, 45.22f, 84.56f, 36.50f, 64.00f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x22, 0xEE, 0xFF, 255), [
        IconPrim.moveTo(91.50f, 64.00f),
        IconPrim.cubicTo(100.22f, 41.76f, 108.95f, 19.36f, 119.00f, 19.36f),
        IconPrim.lineTo(119.00f, 22.72f),
        IconPrim.cubicTo(108.95f, 22.72f, 100.22f, 43.44f, 91.50f, 64.00f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x2D, 0x7B, 0xFF, 255), [
        IconPrim.moveTo(9.00f, 16.00f),
        IconPrim.cubicTo(19.05f, 16.00f, 27.78f, 40.09f, 36.50f, 64.00f),
        IconPrim.cubicTo(27.78f, 41.76f, 19.05f, 19.36f, 9.00f, 19.36f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x2D, 0x7B, 0xFF, 255), [
        IconPrim.moveTo(36.50f, 64.00f),
        IconPrim.cubicTo(45.22f, 87.91f, 53.95f, 112.00f, 64.00f, 112.00f),
        IconPrim.cubicTo(74.05f, 112.00f, 82.78f, 87.91f, 91.50f, 64.00f),
        IconPrim.cubicTo(82.78f, 86.24f, 74.05f, 108.64f, 64.00f, 108.64f),
        IconPrim.cubicTo(53.95f, 108.64f, 45.22f, 86.24f, 36.50f, 64.00f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x2D, 0x7B, 0xFF, 255), [
        IconPrim.moveTo(91.50f, 64.00f),
        IconPrim.cubicTo(100.22f, 40.09f, 108.95f, 16.00f, 119.00f, 16.00f),
        IconPrim.lineTo(119.00f, 19.36f),
        IconPrim.cubicTo(108.95f, 19.36f, 100.22f, 41.76f, 91.50f, 64.00f),
        IconPrim.close(),
    ]),
]);

/// Meditation code editor: deep charcoal-indigo tile, ice-cyan brackets, sage-mint beam.
static immutable IconGlyph appIconMeditation = IconGlyph("meditation-app", 128f, [
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x13, 0x17, 0x22, 255), [
        IconPrim.rect(0f, 0f, 128f, 128f, 28f),
    ]),
    IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x26, 0x2D, 0x40, 255), [
        IconPrim.rect(1f, 1f, 126f, 126f, 27f),
    ]),
    IconLayer(IconColorSlot.custom, false, 10f, true, ColorRgba(0x38, 0xBD, 0xF8, 255), [
        IconPrim.moveTo(46f, 34f),
        IconPrim.lineTo(24f, 64f),
        IconPrim.lineTo(46f, 94f),
        IconPrim.moveTo(82f, 34f),
        IconPrim.lineTo(104f, 64f),
        IconPrim.lineTo(82f, 94f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x34, 0xD3, 0x99, 255), [
        IconPrim.rect(58f, 28f, 12f, 72f, 6f),
    ]),
]);

/// Font Browser: deep obsidian tile, specimen brackets, white serif A & amber lowercase accent.
static immutable IconGlyph appIconFontBrowser = IconGlyph("font-browser-app", 128f, [
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x16, 0x17, 0x1C, 255), [
        IconPrim.rect(0f, 0f, 128f, 128f, 28f),
    ]),
    IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x3C, 0x41, 0x4E, 255), [
        IconPrim.rect(1f, 1f, 126f, 126f, 27f),
    ]),
    IconLayer(IconColorSlot.custom, false, 8f, true, ColorRgba(0xF8, 0xFA, 0xFC, 255), [
        IconPrim.moveTo(26f, 88f),
        IconPrim.lineTo(45f, 34f),
        IconPrim.lineTo(64f, 88f),
        IconPrim.line(33f, 69f, 57f, 69f),
    ]),
    IconLayer(IconColorSlot.custom, false, 8f, true, ColorRgba(0xF5, 0x9E, 0x0B, 255), [
        IconPrim.circle(86f, 70f, 15f),
        IconPrim.line(101f, 52f, 101f, 88f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xF5, 0x9E, 0x0B, 255), [
        IconPrim.rect(70f, 96f, 36f, 5f, 2.5f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x64, 0x6C, 0x7E, 255), [
        IconPrim.rect(22f, 96f, 44f, 5f, 2.5f),
    ]),
]);

/// Chat Atlas: deep navy tile with layered sky/indigo search lens & chat bubble.
static immutable IconGlyph appIconChatAtlas = IconGlyph("chat-atlas-app", 128f, [
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x0F, 0x17, 0x2A, 255), [
        IconPrim.rect(0f, 0f, 128f, 128f, 28f),
    ]),
    IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x28, 0x35, 0x4E, 255), [
        IconPrim.rect(1f, 1f, 126f, 126f, 27f),
    ]),
    IconLayer(IconColorSlot.custom, false, 9f, true, ColorRgba(0x38, 0xBD, 0xF8, 255), [
        IconPrim.circle(56f, 56f, 26f),
    ]),
    IconLayer(IconColorSlot.custom, false, 10f, true, ColorRgba(0x81, 0x8C, 0xF8, 255), [
        IconPrim.line(76f, 76f, 100f, 100f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x34, 0xD3, 0x99, 255), [
        IconPrim.circle(56f, 56f, 9f),
    ]),
]);

/// Rundock: vivid cyan-indigo tile with white play triangle & dock tray.
static immutable IconGlyph appIconRundock = IconGlyph("rundock-app", 128f, [
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x4F, 0x46, 0xE5, 255), [
        IconPrim.rect(0f, 0f, 128f, 128f, 28f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x06, 0xB6, 0xD4, 255), [
        IconPrim.rect(0f, 0f, 128f, 48f, 28f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xFF, 0xFF, 255), [
        IconPrim.moveTo(52f, 34f),
        IconPrim.lineTo(84f, 53f),
        IconPrim.lineTo(52f, 72f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.custom, false, 9f, true, ColorRgba(0xFF, 0xFF, 0xFF, 255), [
        IconPrim.moveTo(30f, 72f),
        IconPrim.lineTo(30f, 90f),
        IconPrim.lineTo(98f, 90f),
        IconPrim.lineTo(98f, 72f),
    ]),
]);

/// Pathman: deep slate tile with vibrant emerald & cyan PATH lanes.
static immutable IconGlyph appIconPathman = IconGlyph("pathman-app", 128f, [
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x14, 0x1E, 0x2E, 255), [
        IconPrim.rect(0f, 0f, 128f, 128f, 28f),
    ]),
    IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x28, 0x39, 0x52, 255), [
        IconPrim.rect(1f, 1f, 126f, 126f, 27f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x10, 0xB9, 0x81, 255), [
        IconPrim.rect(22f, 30f, 58f, 18f, 9f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x22, 0xD3, 0xEE, 255), [
        IconPrim.rect(22f, 56f, 84f, 18f, 9f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x81, 0x8C, 0xF8, 255), [
        IconPrim.rect(48f, 82f, 58f, 18f, 9f),
    ]),
]);

/// Library Toolbox: deep teal tile with stacked bright cyan & ivory volumes.
static immutable IconGlyph appIconLibraryToolbox = IconGlyph("library-toolbox-app", 128f, [
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x09, 0x5F, 0x68, 255), [
        IconPrim.rect(0f, 0f, 128f, 128f, 28f),
    ]),
    IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x2D, 0xB8, 0xC6, 255), [
        IconPrim.rect(1f, 1f, 126f, 126f, 27f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x66, 0xE2, 0xEC, 255), [
        IconPrim.rect(22f, 26f, 84f, 20f, 6f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xF7, 0xFB, 0xFB, 255), [
        IconPrim.rect(28f, 54f, 76f, 20f, 6f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x2F, 0xC6, 0xD1, 255), [
        IconPrim.rect(20f, 82f, 86f, 20f, 6f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x9F, 0xF2, 0xF8, 255), [
        IconPrim.rect(80f, 44f, 12f, 28f, 2f),
    ]),
]);

/// Themed SVG Studio: split light/dark artboard with indigo-teal bezier & swatches.
static immutable IconGlyph appIconThemedSvgStudio = IconGlyph("themed-svg-studio-app", 128f, [
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x2B, 0x33, 0x4A, 255), [
        IconPrim.rect(0f, 0f, 128f, 128f, 28f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xF8, 0xFA, 0xFD, 255), [
        IconPrim.rect(20f, 20f, 44f, 88f, 10f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x0E, 0x13, 0x1E, 255), [
        IconPrim.rect(64f, 20f, 44f, 88f, 10f),
    ]),
    IconLayer(IconColorSlot.custom, false, 7f, true, ColorRgba(0x6C, 0x72, 0xD8, 255), [
        IconPrim.moveTo(86f, 24f),
        IconPrim.cubicTo(94f, 48f, 34f, 80f, 42f, 104f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x6C, 0x72, 0xD8, 255), [
        IconPrim.rect(74f, 30f, 22f, 22f, 5f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x35, 0xAB, 0xA4, 255), [
        IconPrim.rect(32f, 76f, 22f, 22f, 5f),
    ]),
]);

/// Agent Rules Manager: walnut charcoal tile, copper rail, cream/copper/verdigris rule plates.
static immutable IconGlyph appIconAgentRulesManager = IconGlyph("agent-rules-manager-app", 128f, [
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x26, 0x1E, 0x18, 255), [
        IconPrim.rect(0f, 0f, 128f, 128f, 28f),
    ]),
    IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x45, 0x36, 0x2B, 255), [
        IconPrim.rect(1f, 1f, 126f, 126f, 27f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xC4, 0x68, 0x38, 255), [
        IconPrim.rect(20f, 24f, 16f, 80f, 5f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFA, 0xF6, 0xEE, 255), [
        IconPrim.rect(44f, 26f, 64f, 18f, 5f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xCC, 0x70, 0x40, 255), [
        IconPrim.rect(44f, 55f, 64f, 18f, 5f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x31, 0x91, 0x79, 255), [
        IconPrim.rect(44f, 84f, 64f, 18f, 5f),
    ]),
]);

/// Core built-in DevHome: Project Browser (royal blue folder tile).
static immutable IconGlyph appIconProjectBrowser = IconGlyph("project-browser-app", 128f, [
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x17, 0x22, 0x38, 255), [
        IconPrim.rect(0f, 0f, 128f, 128f, 28f),
    ]),
    IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x2B, 0x3F, 0x66, 255), [
        IconPrim.rect(1f, 1f, 126f, 126f, 27f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x25, 0x63, 0xEB, 255), [
        IconPrim.rect(22f, 44f, 84f, 56f, 10f),
        IconPrim.rect(22f, 32f, 38f, 20f, 6f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x93, 0xC5, 0xFD, 255), [
        IconPrim.rect(34f, 60f, 60f, 10f, 5f),
        IconPrim.rect(34f, 78f, 40f, 8f, 4f),
    ]),
]);

/// Core built-in DevHome: Tools (warm amber wrench/module tile).
static immutable IconGlyph appIconTools = IconGlyph("tools-app", 128f, [
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x22, 0x1E, 0x18, 255), [
        IconPrim.rect(0f, 0f, 128f, 128f, 28f),
    ]),
    IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x4A, 0x3D, 0x28, 255), [
        IconPrim.rect(1f, 1f, 126f, 126f, 27f),
    ]),
    IconLayer(IconColorSlot.custom, false, 12f, true, ColorRgba(0xF5, 0x9E, 0x0B, 255), [
        IconPrim.line(34f, 94f, 74f, 54f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFB, 0xBF, 0x24, 255), [
        IconPrim.circle(84f, 44f, 22f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x22, 0x1E, 0x18, 255), [
        IconPrim.circle(84f, 44f, 8f),
    ]),
]);

/// Core built-in DevHome: Environments (indigo layered runtime stack).
static immutable IconGlyph appIconEnvironments = IconGlyph("environments-app", 128f, [
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x1B, 0x1D, 0x34, 255), [
        IconPrim.rect(0f, 0f, 128f, 128f, 28f),
    ]),
    IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x36, 0x3A, 0x63, 255), [
        IconPrim.rect(1f, 1f, 126f, 126f, 27f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x81, 0x8C, 0xF8, 255), [
        IconPrim.moveTo(64f, 24f),
        IconPrim.lineTo(104f, 46f),
        IconPrim.lineTo(64f, 68f),
        IconPrim.lineTo(24f, 46f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.custom, false, 8f, true, ColorRgba(0x38, 0xBD, 0xF8, 255), [
        IconPrim.moveTo(28f, 68f),
        IconPrim.lineTo(64f, 88f),
        IconPrim.lineTo(100f, 68f),
    ]),
    IconLayer(IconColorSlot.custom, false, 8f, true, ColorRgba(0x34, 0xD3, 0x99, 255), [
        IconPrim.moveTo(28f, 86f),
        IconPrim.lineTo(64f, 106f),
        IconPrim.lineTo(100f, 86f),
    ]),
]);

/// Core built-in DevHome: Storage (rose/teal dual drive monitor tile).
static immutable IconGlyph appIconStorage = IconGlyph("storage-app", 128f, [
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x1C, 0x1E, 0x28, 255), [
        IconPrim.rect(0f, 0f, 128f, 128f, 28f),
    ]),
    IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x35, 0x39, 0x4A, 255), [
        IconPrim.rect(1f, 1f, 126f, 126f, 27f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x33, 0x41, 0x55, 255), [
        IconPrim.rect(22f, 28f, 84f, 30f, 9f),
        IconPrim.rect(22f, 70f, 84f, 30f, 9f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xF4, 0x3F, 0x5E, 255), [
        IconPrim.rect(32f, 38f, 44f, 10f, 5f),
        IconPrim.circle(90f, 43f, 5f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x2D, 0xD4, 0xBF, 255), [
        IconPrim.rect(32f, 80f, 30f, 10f, 5f),
        IconPrim.circle(90f, 85f, 5f),
    ]),
]);

/// Proper neutral Settings icon (gear, never Vibrato mark).
static immutable IconGlyph appIconSettings = IconGlyph("settings-app", 128f, [
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x20, 0x24, 0x2E, 255), [
        IconPrim.rect(0f, 0f, 128f, 128f, 28f),
    ]),
    IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x3A, 0x41, 0x52, 255), [
        IconPrim.rect(1f, 1f, 126f, 126f, 27f),
    ]),
    IconLayer(IconColorSlot.custom, false, 12f, true, ColorRgba(0xE2, 0xE8, 0xF0, 255), [
        IconPrim.circle(64f, 64f, 22f),
        IconPrim.line(64f, 24f, 64f, 36f),
        IconPrim.line(64f, 92f, 64f, 104f),
        IconPrim.line(24f, 64f, 36f, 64f),
        IconPrim.line(92f, 64f, 104f, 64f),
        IconPrim.line(36f, 36f, 45f, 45f),
        IconPrim.line(83f, 83f, 92f, 92f),
        IconPrim.line(92f, 36f, 83f, 45f),
        IconPrim.line(45f, 83f, 36f, 92f),
    ]),
]);

/// Archived DevHome mark (indigo/amber gable) kept for the Icon & Brand Archive card.
static immutable IconGlyph appIconDevHomeLegacy = IconGlyph("devhome-legacy-app", 128f, [
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x16, 0x1B, 0x26, 255), [
        IconPrim.rect(0f, 0f, 128f, 128f, 28f),
    ]),
    IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x2B, 0x33, 0x45, 255), [
        IconPrim.rect(1f, 1f, 126f, 126f, 27f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x63, 0x66, 0xF1, 255), [
        IconPrim.moveTo(24f, 44f),
        IconPrim.lineTo(58f, 26f),
        IconPrim.lineTo(58f, 60f),
        IconPrim.lineTo(24f, 60f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xF5, 0x9E, 0x0B, 255), [
        IconPrim.moveTo(70f, 26f),
        IconPrim.lineTo(104f, 44f),
        IconPrim.lineTo(104f, 60f),
        IconPrim.lineTo(70f, 60f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xE2, 0xE8, 0xF0, 255), [
        IconPrim.rect(24f, 70f, 34f, 34f, 8f),
        IconPrim.rect(70f, 70f, 34f, 34f, 8f),
    ]),
]);

/// FreeCLI Plus Shell: deep slate tile with amber prompt chevron and plus glyph.
static immutable IconGlyph appIconPlush = IconGlyph("plush-app", 128f, [
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x11, 0x18, 0x27, 255), [
        IconPrim.rect(0f, 0f, 128f, 128f, 28f),
    ]),
    IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x37, 0x41, 0x51, 255), [
        IconPrim.rect(1f, 1f, 126f, 126f, 27f),
    ]),
    IconLayer(IconColorSlot.custom, false, 11f, true, ColorRgba(0x38, 0xBD, 0xF8, 255), [
        IconPrim.moveTo(28f, 40f),
        IconPrim.lineTo(54f, 64f),
        IconPrim.lineTo(28f, 88f),
    ]),
    IconLayer(IconColorSlot.custom, false, 10f, true, ColorRgba(0xFB, 0xBF, 0x24, 255), [
        IconPrim.line(68f, 64f, 100f, 64f),
        IconPrim.line(84f, 48f, 84f, 80f),
    ]),
]);

/// DevCentr PkgPublish: teal isometric cube with a rising publish arrow, no tile.
static immutable IconGlyph appIconPkgPublish = IconGlyph("pkgpublish-app", 128f, [
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x2D, 0xD4, 0xBF, 255), [
        IconPrim.moveTo(64f, 34f),
        IconPrim.lineTo(108f, 57f),
        IconPrim.lineTo(64f, 80f),
        IconPrim.lineTo(20f, 57f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x0F, 0x76, 0x6E, 255), [
        IconPrim.moveTo(20f, 57f),
        IconPrim.lineTo(64f, 80f),
        IconPrim.lineTo(64f, 118f),
        IconPrim.lineTo(20f, 95f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x14, 0xB8, 0xA6, 255), [
        IconPrim.moveTo(108f, 57f),
        IconPrim.lineTo(64f, 80f),
        IconPrim.lineTo(64f, 118f),
        IconPrim.lineTo(108f, 95f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.custom, false, 10f, true, ColorRgba(0xF0, 0xFD, 0xFB, 255), [
        IconPrim.moveTo(44f, 32f),
        IconPrim.lineTo(64f, 13f),
        IconPrim.lineTo(84f, 32f),
        IconPrim.moveTo(64f, 13f),
        IconPrim.lineTo(64f, 60f),
    ]),
]);

/// GentMail: obsidian-slate tile with cool-mist envelope whose side folds form a tuxedo bowtie and cobalt center knot.
static immutable IconGlyph appIconGentMail = IconGlyph("gent-mail-app", 128f, [
    // Obsidian-slate tile & subtle rim
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x13, 0x1D, 0x33, 255), [
        IconPrim.rect(0f, 0f, 128f, 128f, 28f),
    ]),
    IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x23, 0x30, 0x44, 255), [
        IconPrim.rect(1f, 1f, 126f, 126f, 27f),
    ]),
    // Cool-mist rounded envelope body
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xF1, 0xF5, 0xF9, 255), [
        IconPrim.rect(17.6f, 30.4f, 92.8f, 67.2f, 11.2f),
    ]),
    // Subtle lower pocket fold shade (inset cleanly inside bottom flat edge)
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xD8, 0xE1, 0xEC, 255), [
        IconPrim.moveTo(28.8f, 97.6f),
        IconPrim.lineTo(64.0f, 64.0f),
        IconPrim.lineTo(99.2f, 97.6f),
        IconPrim.close(),
    ]),
    // Subtle upper V-flap crease
    IconLayer(IconColorSlot.custom, false, 1.4f, true, ColorRgba(0xCB, 0xD5, 0xE1, 255), [
        IconPrim.moveTo(24.0f, 35.2f),
        IconPrim.lineTo(64.0f, 64.0f),
        IconPrim.lineTo(104.0f, 35.2f),
    ]),
    // Left dark tuxedo bowtie wing
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x17, 0x22, 0x3B, 255), [
        IconPrim.moveTo(24.0f, 44.0f),
        IconPrim.quadTo(24.0f, 39.2f, 28.2f, 41.5f),
        IconPrim.lineTo(55.6f, 56.5f),
        IconPrim.quadTo(57.6f, 57.6f, 57.6f, 59.8f),
        IconPrim.lineTo(57.6f, 68.2f),
        IconPrim.quadTo(57.6f, 70.4f, 55.6f, 71.5f),
        IconPrim.lineTo(28.2f, 86.5f),
        IconPrim.quadTo(24.0f, 88.8f, 24.0f, 84.0f),
        IconPrim.close(),
    ]),
    // Right dark tuxedo bowtie wing
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x1E, 0x29, 0x3B, 255), [
        IconPrim.moveTo(104.0f, 44.0f),
        IconPrim.quadTo(104.0f, 39.2f, 99.8f, 41.5f),
        IconPrim.lineTo(72.4f, 56.5f),
        IconPrim.quadTo(70.4f, 57.6f, 70.4f, 59.8f),
        IconPrim.lineTo(70.4f, 68.2f),
        IconPrim.quadTo(70.4f, 70.4f, 72.4f, 71.5f),
        IconPrim.lineTo(99.8f, 86.5f),
        IconPrim.quadTo(104.0f, 88.8f, 104.0f, 84.0f),
        IconPrim.close(),
    ]),
    // Cobalt center knot & top sheen hairline
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x25, 0x63, 0xEB, 255), [
        IconPrim.rect(56.0f, 53.6f, 16.0f, 20.8f, 4.8f),
    ]),
    IconLayer(IconColorSlot.custom, false, 1.4f, true, ColorRgba(0x93, 0xC5, 0xFD, 150), [
        IconPrim.line(60.0f, 56.0f, 68.0f, 56.0f),
    ]),
]);

/// RepoDrive: dark slate tile, emerald tabbed drive-folder, silver body, branch fork.
static immutable IconGlyph appIconRepoDrive = IconGlyph("repodrive-app", 128f, [
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x12, 0x18, 0x21, 255), [
        IconPrim.rect(1f, 1f, 126f, 126f, 28f),
    ]),
    IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x24, 0x32, 0x44, 255), [
        IconPrim.rect(1f, 1f, 126f, 126f, 28f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x10, 0xB9, 0x81, 255), [
        IconPrim.moveTo(29f, 28f),
        IconPrim.lineTo(48f, 28f),
        IconPrim.lineTo(59f, 40f),
        IconPrim.lineTo(98f, 40f),
        IconPrim.quadTo(107f, 40f, 107f, 49f),
        IconPrim.lineTo(107f, 60f),
        IconPrim.lineTo(21f, 60f),
        IconPrim.lineTo(21f, 37f),
        IconPrim.quadTo(21f, 28f, 29f, 28f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xCB, 0xD5, 0xE1, 255), [
        IconPrim.rect(21f, 48f, 86f, 52f, 9f),
    ]),
    IconLayer(IconColorSlot.custom, false, 7f, true, ColorRgba(0x0F, 0x76, 0x6E, 255), [
        IconPrim.line(50f, 99f, 50f, 67f),
        IconPrim.moveTo(50f, 84f),
        IconPrim.cubicTo(62f, 84f, 78f, 82f, 78f, 67f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x0F, 0x76, 0x6E, 255), [
        IconPrim.circle(50f, 63f, 8f),
        IconPrim.circle(78f, 63f, 8f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xEC, 0xFD, 0xF5, 255), [
        IconPrim.circle(50f, 63f, 3.2f),
        IconPrim.circle(78f, 63f, 3.2f),
    ]),
]);

/// Look up the full-color app icon for an `equivalence-rules-cli` DevCentr tool id.
const(IconGlyph)* suiteAppIcon(string toolId) @trusted pure nothrow
{
    switch (toolId)
    {
    case "devcentr-projects": return &appIconProjects;
    case "devcentr-vibrato": return &appIconVibrato;
    case "devcentr-meditation": return &appIconMeditation;
    case "devcentr-uniconfig": return &appIconUniConfig;
    case "devcentr-font-browser": return &appIconFontBrowser;
    case "devcentr-chat-atlas": return &appIconChatAtlas;
    case "devcentr-rundock": return &appIconRundock;
    case "devcentr-pathman": return &appIconPathman;
    case "devcentr-library-toolbox": return &appIconLibraryToolbox;
    case "devcentr-themed-svg-studio": return &appIconThemedSvgStudio;
    case "rules-manager": return &appIconAgentRulesManager;
    case "freecli-plush": return &appIconPlush;
    case "devcentr-pkgpublish": return &appIconPkgPublish;
    case "devcentr-gent-mail": return &appIconGentMail;
    case "devcentr-repodrive": return &appIconRepoDrive;
    default: return &appIconTools;
    }
}
