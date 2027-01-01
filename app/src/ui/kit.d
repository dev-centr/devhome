/**
 * DevCentr UI kit on top of dui/dew.
 *
 * - Layout fix-up pass so nested auto-sized stacks get intrinsic sizes
 *   (dew 0.1.9 measures auto containers as 0 inside a parent stack).
 * - Scroll areas driven by the host mouse wheel.
 * - Text wrapping, chunked lists (dew lays out at most 128 children per node),
 *   and small composition helpers used by every page.
 */
module ui.kit;

import dui;
import std.algorithm : canFind, max, min;
import std.array : appender, split;
import std.string : splitLines, strip;

// ---------------------------------------------------------------------------
// Build-scoped state (UI thread only)
// ---------------------------------------------------------------------------

/// Per-window build-scoped UI kit state (keeps scroll offsets and registries isolated across windows).
struct KitState
{
    ThemeTokens tokens;
    float contentWidth = 900;
    bool[uint] keepAuto;
    ScrollArea[] scrollAreas;
    float[string] scrollOffsets;
}

private __gshared KitState gDefaultKit;
private __gshared KitState* gKit = &gDefaultKit;

/// Return the currently active per-window `KitState`.
KitState* activeKitState() @trusted nothrow
{
    return gKit;
}

/// Swap the active per-window `KitState` and return the previous pointer (use with `scope (exit)`).
KitState* setActiveKitState(KitState* ks) @trusted nothrow
{
    auto prev = gKit;
    gKit = ks !is null ? ks : &gDefaultKit;
    return prev;
}

/// Shared layout metrics (logical px). Keep chrome and wrap math in one place.
enum float pagePaddingPx = 24f;
enum float sidebarWidthPx = 228f;
enum float sidebarRailWidthPx = 48f;
enum float chromeHorizontalInsetPx = 56f;
enum float modalHorizontalInsetPx = 48f;
enum float masterDetailBreakpointPx = 900f;
enum float masterDetailGapPx = 16f;
public import dui.layout.chrome : topBarHeightPx;
enum float statusBarHeightPx = 32f;
enum float fieldHeightPx = 32f;

/// Wrap width inside a master/detail pane of known pixel width.
float wrapInPane(float paneWidth, float innerPad = 40f) @safe @nogc pure nothrow
{
    const w = paneWidth - innerPad;
    return w > 80f ? w : 80f;
}

/// Wrap width for the detail column beside a fixed-width list.
float wrapBesideList(float listWidth, float gap = masterDetailGapPx, float innerPad = 40f) @trusted nothrow
{
    return wrapInPane(contentWidth() - listWidth - gap, innerPad);
}

/// One wheel-scrollable region registered during the current build.
struct ScrollArea
{
    string key;
    NodeId id;
}

/// Reset per-build registries. Call at the start of every root build.
void beginKitBuild(ThemeTokens tokens, float contentWidth) @trusted nothrow
{
    gKit.tokens = tokens;
    gKit.contentWidth = contentWidth > 120 ? contentWidth : 120;
    gKit.scrollAreas.length = 0;
    gKit.keepAuto = null;
}

ThemeTokens kitTokens() @trusted nothrow
{
    return gKit.tokens;
}

/// Logical width available to page content (used for wrapping).
float contentWidth() @trusted nothrow
{
    return gKit.contentWidth;
}

ScrollArea[] scrollAreas() @trusted nothrow
{
    return gKit.scrollAreas;
}

float scrollOffset(string key) @trusted nothrow
{
    try
        return gKit.scrollOffsets.get(key, 0f);
    catch (Exception)
        return 0;
}

void setScrollOffset(string key, float v) @trusted nothrow
{
    try
        gKit.scrollOffsets[key] = v < 0 ? 0 : v;
    catch (Exception)
    {
    }
}

void resetScroll(string key) @trusted nothrow
{
    setScrollOffset(key, 0);
}

/// Persist live scroll offsets from `store` back into `gKit.scrollOffsets` before rebuilds.
void syncScrollOffsetsFromStore(ref NodeStore store) @trusted nothrow
{
    foreach (area; gKit.scrollAreas)
    {
        if (area.id.valid && area.id.index < store.length)
            setScrollOffset(area.key, store[area.id].scrollY);
    }
}

/// Keep `w` auto-sized (skip the intrinsic fix-up pass for this node).
Widget keepAuto(Widget w) @trusted nothrow
{
    try
        gKit.keepAuto[w.id.index] = true;
    catch (Exception)
    {
    }
    return w;
}

// ---------------------------------------------------------------------------
// Layout fix-up
// ---------------------------------------------------------------------------

private struct Sz
{
    float w = 0;
    float h = 0;
    bool dynamicH = false;
}

private bool isStackKind(NodeKind k) @safe @nogc pure nothrow
{
    return k == NodeKind.VStack || k == NodeKind.HStack || k == NodeKind.Container;
}

private bool isVerticalKind(NodeKind k) @safe @nogc pure nothrow
{
    return k == NodeKind.VStack || k == NodeKind.Container || k == NodeKind.ScrollView
        || k == NodeKind.Canvas || k == NodeKind.Custom;
}

/// Find the NodeId of a registered ScrollArea by key.
NodeId scrollAreaNodeId(string key) @trusted nothrow
{
    foreach (a; gKit.scrollAreas)
        if (a.key == key)
            return a.id;
    return NodeId.init;
}

/// Give auto-sized stacks their intrinsic size so dew stacks them correctly.
void fixIntrinsicSizes(ref NodeStore store, NodeId root) @trusted
{
    if (!root.valid)
        return;
    fixNode(store, root, NodeKind.Container, false, true);
}

private Sz fixNode(ref NodeStore s, NodeId id, NodeKind parentKind, bool parentStretch, bool isRoot) @trusted
{
    ref Node n = s[id];
    float sumW = 0, sumH = 0, maxW = 0, maxH = 0;
    float prevEndW = 0, prevEndH = 0;
    bool anyDynamicH = false;
    size_t count;
    for (auto c = n.firstChild; c.valid && count < 128; c = s[c].nextSibling)
    {
        const cs = fixNode(s, c, n.kind, n.alignItems == AlignItems.Stretch, false);
        const ml = s[c].marginLeft;
        const mr = s[c].marginRight;
        const mt = s[c].marginTop;
        const mb = s[c].marginBottom;
        if (count == 0)
        {
            sumW += ml;
            sumH += mt;
        }
        else
        {
            sumW += max(n.spacing, max(prevEndW, ml));
            sumH += max(n.spacing, max(prevEndH, mt));
        }
        sumW += cs.w;
        sumH += cs.h;
        prevEndW = mr;
        prevEndH = mb;
        maxW = max(maxW, cs.w + ml + mr);
        maxH = max(maxH, cs.h + mt + mb);
        if (cs.dynamicH)
            anyDynamicH = true;
        count++;
    }
    if (count > 0)
    {
        sumW += prevEndW;
        sumH += prevEndH;
    }
    const gaps = 0f;
    Sz r;
    final switch (n.kind)
    {
    case NodeKind.Text:
    case NodeKind.Button:
    case NodeKind.TextField:
    case NodeKind.CheckBox:
        {
            auto label = n.text.length ? n.text : n.placeholder;
            const reserve = n.kind == NodeKind.Button || (n.reserveBoldWidth && !n.wrap);
            const tw = reserve
                ? max(measureText(label, n.fontSize, false, n.fontFamily),
                    measureText(label, n.fontSize, true, n.fontFamily))
                : measureText(label, n.fontSize, n.bold, n.fontFamily);
            r.w = tw + n.padX * 2;
            if (n.kind == NodeKind.Button || n.kind == NodeKind.TextField)
                r.w += 16;
            if (n.kind == NodeKind.CheckBox)
                r.w += n.fontSize + 8;
            if (n.kind == NodeKind.TextField && n.multiline)
            {
                size_t lines = 1;
                foreach (ch; n.text)
                    if (ch == '\n')
                        lines++;
                if (!n.text.length)
                    lines = 3;
                r.h = lines * n.fontSize * 1.35f + n.padY * 2;
            }
            else
                r.h = n.fontSize * ((n.bold || (n.reserveBoldWidth && !n.wrap)) ? 1.4f : 1.25f) + n.padY * 2;
        }
        break;
    case NodeKind.Icon:
        r.w = n.iconSize + n.padX * 2;
        r.h = n.iconSize + n.padY * 2;
        break;
    case NodeKind.Spacer:
        break;
    case NodeKind.MeshView:
        r.w = 160;
        r.h = 120;
        break;
    case NodeKind.HStack:
        r.w = sumW + gaps + n.padX * 2;
        r.h = maxH + n.padY * 2;
        break;
    case NodeKind.VStack:
    case NodeKind.Container:
    case NodeKind.ScrollView:
    case NodeKind.Canvas:
    case NodeKind.Custom:
        r.w = maxW + n.padX * 2;
        r.h = sumH + gaps + n.padY * 2;
        if (n.kind == NodeKind.ScrollView)
            r.h = 0; // viewport, sized by its parent
        break;
    }

    r.dynamicH = anyDynamicH
        || (n.kind == NodeKind.Text && n.wrap)
        || (n.kind == NodeKind.HStack && n.flexWrap == FlexWrap.Wrap);

    if (n.width.kind == Length.Kind.Px)
        r.w = n.width.value;
    if (n.height.kind == Length.Kind.Px)
    {
        r.h = n.height.value;
        r.dynamicH = false;
    }
    if (n.minWidth.kind == Length.Kind.Px && n.minWidth.value > r.w)
        r.w = n.minWidth.value;
    if (n.minHeight.kind == Length.Kind.Px && n.minHeight.value > r.h)
        r.h = n.minHeight.value;

    if (!isRoot && isStackKind(n.kind) && (id.index !in gKit.keepAuto))
    {
        const parentVertical = isVerticalKind(parentKind);
        if (n.height.kind == Length.Kind.Auto
            && !r.dynamicH
            && !(n.kind == NodeKind.HStack && n.flexWrap == FlexWrap.Wrap)
            && !(n.flexGrow > 0 && parentVertical)
            && !(parentKind == NodeKind.HStack && parentStretch))
            n.height = Length.px(r.h);
        if (n.width.kind == Length.Kind.Auto && parentKind == NodeKind.HStack && n.flexGrow <= 0)
            n.width = Length.px(r.w);
    }
    return r;
}

// ---------------------------------------------------------------------------
// Composition helpers
// ---------------------------------------------------------------------------

// Col, Row, WideRow, LongCol, ClickRow, PageHeader, ButtonWrap are unified in `dui.kit` (publicly imported by `dui`).
public import dui.controls.button : ClickRow;
public import dui.display.text : PageHeader;
public import dui.layout.stack : ButtonWrap, Col, LongCol, Row, WideRow;

/// Button with a click handler (secondary variant by default).
Widget Btn(const(char)[] label, ClickHandler onClick, ButtonVariant v = ButtonVariant.secondary,
    bool disabled = false) @safe
{
    return StyledButton(label, v, onClick, disabled);
}

Widget PrimaryBtn(const(char)[] label, ClickHandler onClick, bool disabled = false) @safe
{
    return StyledButton(label, ButtonVariant.accent, onClick, disabled);
}

Widget LinkBtn(const(char)[] label, ClickHandler onClick) @safe
{
    return StyledButton(label, ButtonVariant.plain, onClick);
}

/// Wrap `text` to `width` logical px using the host text measure.
string[] wrapText(const(char)[] text, float width, float fontSize = 13, bool bold = false) @trusted
{
    return wrapTextLines(text, width, fontSize, bold);
}

private float styleFontSize(LabelStyle style) @safe @nogc pure nothrow
{
    final switch (style)
    {
    case LabelStyle.largeTitle:
        return 24;
    case LabelStyle.title1:
        return 20;
    case LabelStyle.title2:
        return 16;
    case LabelStyle.title3:
        return 14;
    case LabelStyle.headline:
    case LabelStyle.body:
        return 13;
    case LabelStyle.secondary:
        return 12;
    case LabelStyle.tertiary:
        return 11;
    case LabelStyle.caption:
        return 10;
    }
}

private bool styleBold(LabelStyle style) @safe @nogc pure nothrow
{
    return style == LabelStyle.largeTitle || style == LabelStyle.title1 || style == LabelStyle.title2
        || style == LabelStyle.title3 || style == LabelStyle.headline;
}

/// Wrapped paragraph. When `width <= 0`, wraps dynamically to the enclosing container width.
Widget Para(const(char)[] text, LabelStyle style = LabelStyle.body, float width = 0) @trusted
{
    if (width <= 0)
        return Label(text, style).wrap(true);
    auto lines = wrapText(text, width, styleFontSize(style), styleBold(style));
    Widget[] rows;
    foreach (l; lines)
        rows ~= Label(l.length ? l : " ", style);
    if (rows.length == 1)
        return rows[0];
    return LongCol(rows, 2);
}

/// Muted wrapped paragraph.
Widget Muted(const(char)[] text, float width = 0) @trusted
{
    return Para(text, LabelStyle.secondary, width);
}

// PageHeader is unified in `dui.kit` (re-exported above via public import).

/// `Label: value` row.
Widget KeyValue(const(char)[] key, const(char)[] value) @trusted
{
    return Row(Label(key, LabelStyle.headline), Label(value.length ? value : "—", LabelStyle.body));
}

/// Card with a header and wrapped body text.
Widget InfoCard(const(char)[] title, const(char)[] body, Widget[] actions...) @trusted
{
    return InfoCardWrapped(title, body, 0, actions);
}

/// Card with explicit wrap width (`0` uses `contentWidth() - 40`).
Widget InfoCardWrapped(const(char)[] title, const(char)[] body, float wrapW, Widget[] actions...) @trusted
{
    Widget[] kids = [Label(title, LabelStyle.title3)];
    if (body.length)
    {
        const w = wrapW > 0 ? wrapW : contentWidth() - 40;
        kids ~= Muted(body, w);
    }
    if (actions.length)
        kids ~= ButtonWrap(actions, null, 0f);
    return Card(kids);
}

/// Read-only monospace-ish block of text (one row per line, capped).
Widget CodeBlock(const(char)[] text, size_t maxLines = 400) @trusted
{
    Widget[] rows;
    size_t n;
    foreach (line; text.idup.splitLines())
    {
        if (n++ >= maxLines)
        {
            rows ~= Label("…", LabelStyle.tertiary);
            break;
        }
        rows ~= Text(line.length ? line : " ").fontSize(12);
    }
    if (!rows.length)
        rows ~= Label("(empty)", LabelStyle.tertiary);
    return hintSurface(LongCol(rows, 1).padding(8), SurfaceRole.muted, true);
}

/// Wheel-scrollable region that fills the remaining height of its parent.
Widget ScrollArea_(string key, Widget content, bool enableMiddleClickScroll = false) @trusted
{
    if ((*content.store)[content.id].width.kind == Length.Kind.Auto)
        content.width(Length.percent(100));
    // AlignItems.Start avoids dew 0.1.15 clamping a single stretched VStack child to viewport height.
    auto sv = ScrollView(content)
        .scrollOffset(0, scrollOffset(key))
        .clipContent(true)
        .middleClickScroll(enableMiddleClickScroll)
        .flexGrow(1)
        .width(Length.percent(100))
        .alignItems(AlignItems.Start);
    gKit.scrollAreas ~= ScrollArea(key, sv.id);
    return sv;
}

/// Fixed-height wheel-scrollable region (for side lists inside a page).
Widget ScrollBox(string key, float height, Widget content) @trusted
{
    if ((*content.store)[content.id].width.kind == Length.Kind.Auto)
        content.width(Length.percent(100));
    auto sv = ScrollView(content)
        .scrollOffset(0, scrollOffset(key))
        .clipContent(true)
        .height(height)
        .width(Length.percent(100))
        .alignItems(AlignItems.Start);
    gKit.scrollAreas ~= ScrollArea(key, sv.id);
    return sv;
}

/// Scroll the innermost registered area under (x, y). Returns true when consumed.
bool wheelScroll(ref NodeStore store, float x, float y, float deltaY) @trusted
{
    ScrollArea best;
    float bestArea = float.max;
    foreach (a; gKit.scrollAreas)
    {
        if (!a.id.valid || a.id.index >= store.length)
            continue;
        ref Node n = store[a.id];
        if (x < n.x || y < n.y || x > n.x + n.w || y > n.y + n.h)
            continue;
        const area = n.w * n.h;
        if (area < bestArea)
        {
            bestArea = area;
            best = a;
        }
    }
    if (!best.id.valid)
        return false;
    ref Node sv = store[best.id];
    const cur = scrollOffset(best.key);
    const maxOff = max(0f, contentExtent(store, best.id) - sv.h);
    float next = cur + deltaY;
    if (next < 0)
        next = 0;
    if (next > maxOff)
        next = maxOff;
    if (next == cur)
        return false;
    setScrollOffset(best.key, next);
    return true;
}

/// Clamp every registered scroll area's offset to its laid-out content (callers may
/// request "scroll to end" with a huge offset). Returns true when a node changed and
/// the tree needs another layout pass.
bool clampScrollAreas(ref NodeStore store) @trusted
{
    bool changed;
    foreach (a; gKit.scrollAreas)
    {
        if (!a.id.valid || a.id.index >= store.length)
            continue;
        ref Node sv = store[a.id];
        const maxOff = max(0f, contentExtent(store, a.id) - sv.h);
        if (sv.scrollY > maxOff)
        {
            sv.scrollY = maxOff;
            setScrollOffset(a.key, maxOff);
            changed = true;
        }
    }
    return changed;
}

/// Content height of a scroll view (unscrolled), from laid-out children.
float contentExtent(ref NodeStore store, NodeId id) @trusted
{
    ref Node sv = store[id];
    float bottom = sv.y;
    for (auto c = sv.firstChild; c.valid; c = store[c].nextSibling)
        bottom = max(bottom, store[c].y + store[c].h);
    return bottom + sv.scrollY - sv.y + sv.padding;
}

/// Thumb rectangles (logical px) for every scroll area that overflows.
struct ThumbRect
{
    float x, y, w, h;
}

ThumbRect[] scrollThumbs(ref NodeStore store) @trusted
{
    ThumbRect[] r;
    foreach (a; gKit.scrollAreas)
    {
        if (!a.id.valid || a.id.index >= store.length)
            continue;
        ref Node n = store[a.id];
        const total = contentExtent(store, a.id);
        if (total <= n.h + 1 || n.h <= 0)
            continue;
        const frac = n.h / total;
        const th = max(24f, n.h * frac);
        const off = scrollOffset(a.key);
        const ty = n.y + (n.h - th) * (off / (total - n.h));
        r ~= ThumbRect(n.x + n.w - 6, ty, 4, th);
    }
    return r;
}

// ---------------------------------------------------------------------------
// Inputs and rows
// ---------------------------------------------------------------------------

/// Single-line text field bound to a `State!string` (pointer keeps it stable).
/// `onEnter` runs when Enter is pressed while focused.
Widget Field(State!string* text, const(char)[] placeholder = "", void delegate() @safe onEnter = null) @trusted
{
    return boundTextField(*text, placeholder, onEnter);
}

/// Single-line search field with a leading search icon inside the text box.
Widget SearchField_(State!string* text, const(char)[] placeholder = "Search…", void delegate() @safe onEnter = null) @trusted
{
    return SearchField(*text, placeholder, onEnter);
}

/// Multi-line text editor bound to a `State!string`.
Widget MultiField(State!string* text, float height = 160, const(char)[] placeholder = "") @trusted
{
    return boundTextArea(*text, placeholder, height);
}

// ClickRow is unified in `dui.kit` (re-exported above via public import).

/// Simple text row (selectable).
Widget TextRow(const(char)[] text, bool selected, ClickHandler onClick, LabelStyle style = LabelStyle.body) @trusted
{
    return ClickRow(Label(text, style), selected, onClick);
}

/// Toggle row (checkbox + label) bound to a plain bool via handler.
Widget Toggle(const(char)[] label, bool on, void delegate(bool) @safe onChange) @trusted
{
    return CheckBox(label, on).onClick(() @safe { onChange(!on); });
}

private ClickHandler makeChipClick(size_t idx, void delegate(size_t) @safe onPick) @safe
{
    return () @safe {
        if (onPick !is null)
            onPick(idx);
    };
}

/// Choice chips (segmented-like buttons) wrapped to the content width; `onPick(i)`.
Widget Chips(const(char)[][] options, size_t selected, void delegate(size_t) @safe onPick, float maxWidth = 0) @trusted
{
    const limit = maxWidth > 0 ? maxWidth : contentWidth() - 24;
    Widget[] rows;
    Widget[] cur;
    float used = 0;
    foreach (i, o; options)
    {
        const w = measureText(o, 13, i == selected) + 36;
        if (cur.length && used + w > limit)
        {
            rows ~= HStack(cur).spacing(6).alignItems(AlignItems.Center);
            cur = null;
            used = 0;
        }
        cur ~= StyledButton(o, i == selected ? ButtonVariant.accent : ButtonVariant.bordered,
            makeChipClick(i, onPick));
        used += w + 6;
    }
    if (cur.length)
        rows ~= HStack(cur).spacing(6).alignItems(AlignItems.Center);
    if (rows.length == 1)
        return rows[0];
    return VStack(rows).spacing(6).alignItems(AlignItems.Start);
}

// ButtonWrap is unified in `dui.kit` (re-exported above via public import).

/// Labelled action button spec for `Actions`.
struct Act
{
    string label;
    ClickHandler onClick;
    ButtonVariant variant = ButtonVariant.secondary;
    bool disabled;
}

/// Row of buttons that wraps to the content width.
Widget Actions(Act[] acts...) @trusted
{
    Widget[] bs;
    const(char)[][] ls;
    foreach (a; acts)
    {
        bs ~= StyledButton(a.label, a.variant, a.onClick, a.disabled);
        ls ~= a.label;
    }
    return ButtonWrap(bs, ls, 0f);
}

/// DevHome in-app header. Native chrome leaves minimize, maximize, and close to
/// the Windows caption so the maximize button can open Snap Layouts. Rimless
/// chrome still draws `WindowCaptionButtons` for hosts that extend the client
/// into the caption.
Widget buildDevHomeTitleBar(WindowChromeMode chromeMode, Widget[] leftKids, Widget[] rightKids,
    WindowControlActions winActs = WindowControlActions.init,
    float barHeight = topBarHeightPx) @trusted
{
    if (chromeMode != WindowChromeMode.rimless)
        return WindowTitleBar(chromeMode, leftKids, rightKids, winActs, barHeight);

    Widget[] row;
    row ~= Container().width(10).height(1);
    foreach (k; leftKids)
        row ~= k;
    row ~= Spacer().windowDragRegion(true);
    foreach (k; rightKids)
        row ~= k;
    row ~= Container().width(4).height(1);
    row ~= WindowCaptionButtons(winActs.isMaximized,
        winActs.onMinimize, winActs.onMaximizeRestore, winActs.onClose,
        46f, barHeight);
    foreach (ref rw; row)
        rw.margin(0);
    return hintSurface(
        HStack(row)
            .spacing(6)
            .paddingXY(0, 0)
            .width(Length.percent(100))
            .height(barHeight)
            .alignItems(AlignItems.Center)
            .windowDragRegion(true),
        SurfaceRole.titleBar, false);
}

unittest
{
    DuiApp app;
    app.init((ref UiBuilder ui) @trusted {
        WindowControlActions wa;
        wa.onMinimize = () @safe {};
        wa.onMaximizeRestore = () @safe {};
        wa.onClose = () @safe {};
        return buildDevHomeTitleBar(
            WindowChromeMode.rimless,
            [Label("DevHome", LabelStyle.title3)],
            [StyledButton("Help", ButtonVariant.plain, () @safe {})],
            wa,
            topBarHeightPx
        );
    }, new SoftwareBackend(900, 80));
    app.dew.resize(900, 80);
    app.frame();

    const bar = app.dew.ui.store[app.dew.root];
    assert(bar.h == topBarHeightPx);
    // Last child is the flush-right WindowCaptionButtons HStack (3 * 46 = 138px wide).
    NodeId lastChild;
    for (NodeId c = bar.firstChild; c.valid; c = app.dew.ui.store[c].nextSibling)
        lastChild = c;
    assert(lastChild.valid);
    const capCluster = app.dew.ui.store[lastChild];
    assert(capCluster.x + capCluster.w == 900f);
    assert(capCluster.w == 138f);
    assert(capCluster.h == topBarHeightPx);

    static immutable HitTestRole[3] expectedRoles = [
        HitTestRole.minimizeButton,
        HitTestRole.maximizeButton,
        HitTestRole.closeButton,
    ];
    size_t idx = 0;
    for (NodeId b = capCluster.firstChild; b.valid; b = app.dew.ui.store[b].nextSibling)
    {
        const bn = app.dew.ui.store[b];
        assert(bn.w == 46f && bn.h == topBarHeightPx);
        assert(bn.hitRole == expectedRoles[idx++]);
        assert(app.hoveredCursor(bn.x + bn.w * 0.5f, bn.y + bn.h * 0.5f) == CursorShape.Default);
    }
    assert(idx == 3);

    // Hovering rimless Minimize & Maximize buttons paints hoverBackground distinct from toolbarBackground.
    {
        import std.math : abs;
        foreach (mode; [ThemeMode.light, ThemeMode.dark])
        {
            DuiApp hApp;
            hApp.theme.reset(mode);
            hApp.init((ref UiBuilder ui) @trusted {
                WindowControlActions wa;
                wa.onMinimize = () @safe {};
                wa.onMaximizeRestore = () @safe {};
                wa.onClose = () @safe {};
                return buildDevHomeTitleBar(
                    WindowChromeMode.rimless,
                    [Label("DevHome", LabelStyle.title3)],
                    [StyledButton("Help", ButtonVariant.plain, () @safe {})],
                    wa,
                    topBarHeightPx
                );
            }, new SoftwareBackend(900, 80));
            hApp.dew.resize(900, 80);
            hApp.frame();
            const cols = hApp.theme.current.colors;
            const int dr = cast(int) abs(cast(int) cols.hoverBackground.r - cast(int) cols.toolbarBackground.r);
            const int dg = cast(int) abs(cast(int) cols.hoverBackground.g - cast(int) cols.toolbarBackground.g);
            const int db = cast(int) abs(cast(int) cols.hoverBackground.b - cast(int) cols.toolbarBackground.b);
            assert((dr >= 10 || dg >= 10 || db >= 10));

            const hBar = hApp.dew.ui.store[hApp.dew.root];
            NodeId hLast;
            for (NodeId c = hBar.firstChild; c.valid; c = hApp.dew.ui.store[c].nextSibling)
                hLast = c;
            const hCluster = hApp.dew.ui.store[hLast];
            size_t checked = 0;
            for (NodeId b = hCluster.firstChild; b.valid; b = hApp.dew.ui.store[b].nextSibling)
            {
                const bn = hApp.dew.ui.store[b];
                if (bn.hitRole != HitTestRole.minimizeButton && bn.hitRole != HitTestRole.maximizeButton)
                    continue;
                hApp.pointer(mouseMove(bn.x + bn.w * 0.5f, bn.y + bn.h * 0.5f));
                hApp.frame();
                assert(hApp.hoveredNode == b);
                bool sawHover = false;
                foreach (ref cmd; hApp.dew.list.cmds)
                    if (cmd.op == DrawOp.FillRoundedRect && cmd.color == cols.hoverBackground
                        && abs(cmd.x - bn.x) < 1f && abs(cmd.y - bn.y) < 1f)
                        sawHover = true;
                assert(sawHover);
                hApp.clearHover();
                hApp.frame();
                bool sawAfterClear = false;
                foreach (ref cmd; hApp.dew.list.cmds)
                    if (cmd.op == DrawOp.FillRoundedRect && cmd.color == cols.hoverBackground
                        && abs(cmd.x - bn.x) < 1f && abs(cmd.y - bn.y) < 1f)
                        sawAfterClear = true;
                assert(!sawAfterClear);
                checked++;
            }
            assert(checked == 2);
        }
    }
}

unittest
{
    DuiApp app;
    app.init((ref UiBuilder ui) @trusted {
        WindowControlActions wa;
        wa.onMinimize = () @safe {};
        wa.onMaximizeRestore = () @safe {};
        wa.onClose = () @safe {};
        return buildDevHomeTitleBar(
            WindowChromeMode.native_,
            [Label("DevHome", LabelStyle.title3)],
            [StyledButton("Help", ButtonVariant.plain, () @safe {})],
            wa,
            topBarHeightPx
        );
    }, new SoftwareBackend(900, 80));
    app.dew.resize(900, 80);
    app.frame();

    const bar = app.dew.ui.store[app.dew.root];
    for (NodeId c = bar.firstChild; c.valid; c = app.dew.ui.store[c].nextSibling)
    {
        const role = app.dew.ui.store[c].hitRole;
        assert(role != HitTestRole.minimizeButton);
        assert(role != HitTestRole.maximizeButton);
        assert(role != HitTestRole.closeButton);
        for (NodeId b = app.dew.ui.store[c].firstChild; b.valid; b = app.dew.ui.store[b].nextSibling)
        {
            const childRole = app.dew.ui.store[b].hitRole;
            assert(childRole != HitTestRole.minimizeButton);
            assert(childRole != HitTestRole.maximizeButton);
            assert(childRole != HitTestRole.closeButton);
        }
    }
}
