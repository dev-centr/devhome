module modules.toolchain_advisor.ui;

import dui;
import dui.listbox : ListBoxSurface, ListBoxStyle, StepFlowArrow, StepArrowAlign;
import ui.kit;
import ui.context;
import modules.toolchain_advisor.model;
import modules.toolchain_advisor.icons;
import modules.toolchain_advisor.png_decode : DecodedImage;
import modules.toolchain_advisor.sdl_parser : loadAdvisorCatalogFromKdl;
import modules.infra.ui : openUrlInBrowser;
import std.algorithm : canFind;
import std.conv : to;
import std.path : buildPath, dirName;
import std.file : exists, getcwd, thisExePath;
import std.string : toLower, split;
import std.process : environment;

/// Preview shown to the right of each step's list.
enum AdvisorPreviewVariant
{
    screenshot, /// (b) example-app screenshot, list icons fully opaque. Default.
    largeIcon,  /// (a) large color icon of the selected item, list icons 60% transparent.
}

/// Decision flow (steps) + context panel (history, alternates, ranked guidance).
class ToolchainAdvisorPanel
{
    AdvisorCatalog _catalog;
    string[string] _selections;
    string _focusStepId;
    State!string[] _filters;
    AdvisorPreviewVariant _preview = AdvisorPreviewVariant.screenshot;
    /// Called when the user picks a preview variant, so the app can persist it.
    void delegate(AdvisorPreviewVariant) onPreviewChanged;
    string _pendingJump;
    NodeStore* _store;

    this(AdvisorCatalog catalog)
    {
        _catalog = catalog;
        _filters.length = catalog.steps.length;
        // Default: first option of every step (matches the old list behaviour).
        foreach (step; _catalog.steps)
            if (step.options.length)
                _selections[step.id] = step.options[0].id;
        if (_catalog.steps.length)
            _focusStepId = _catalog.steps[0].id;
        try
        {
            if (environment.get("DEVCENTR_ADVISOR_PREVIEW", "") == "icon")
                _preview = AdvisorPreviewVariant.largeIcon;
        }
        catch (Exception)
        {
        }
    }

    AdvisorPreviewVariant previewVariant() const { return _preview; }

    void setPreviewVariant(AdvisorPreviewVariant v)
    {
        _preview = v;
    }

    private void choosePreview(AdvisorPreviewVariant v) @trusted
    {
        if (_preview == v)
            return;
        _preview = v;
        if (onPreviewChanged !is null)
            onPreviewChanged(v);
        uiRebuild();
    }

    static AdvisorCatalog loadCatalog(string kdlPath, string jsonFallbackPath)
    {
        auto catalog = loadAdvisorCatalogFromKdl(kdlPath);
        if (catalog.steps.length > 0)
            return catalog;
        return loadAdvisorCatalog(jsonFallbackPath);
    }

    /// Add options and recommendations from the bundled catalog that the synced
    /// definitions do not have yet (matched by id), so newly shipped options show
    /// before the definitions repository publishes them.
    static AdvisorCatalog mergeMissingFromBundled(AdvisorCatalog catalog, AdvisorCatalog bundled)
    {
        foreach (bStep; bundled.steps)
        {
            ptrdiff_t si = -1;
            foreach (i, ref s; catalog.steps)
                if (s.id == bStep.id)
                    si = cast(ptrdiff_t) i;
            if (si < 0)
            {
                catalog.steps ~= bStep;
                continue;
            }
            foreach (bOpt; bStep.options)
            {
                bool found = false;
                foreach (o; catalog.steps[si].options)
                    if (o.id == bOpt.id)
                        found = true;
                if (!found)
                    catalog.steps[si].options ~= bOpt;
            }
        }
        foreach (bRec; bundled.recommendations)
        {
            bool found = false;
            foreach (r; catalog.recommendations)
                if (r.id == bRec.id)
                    found = true;
            if (!found)
            {
                // Keep the fallback recommendation last.
                ptrdiff_t fb = -1;
                foreach (i, r; catalog.recommendations)
                    if (r.id == "fallback")
                        fb = cast(ptrdiff_t) i;
                if (fb >= 0)
                    catalog.recommendations = catalog.recommendations[0 .. fb] ~ bRec ~ catalog.recommendations[fb .. $];
                else
                    catalog.recommendations ~= bRec;
            }
        }
        return catalog;
    }

    static AdvisorCatalog loadBundledCatalog()
    {
        auto k = loadAdvisorCatalogFromKdl(bundledFallbackKdlPath());
        if (k.steps.length)
            return k;
        return loadAdvisorCatalog(bundledFallbackJsonPath());
    }

    static string bundledFallbackKdlPath()
    {
        string p = buildPath(getcwd(), "src", "modules", "toolchain_advisor", "fallback-advisor.kdl");
        if (exists(p))
            return p;
        return buildPath(dirName(thisExePath()), "fallback-advisor.kdl");
    }

    alias bundledFallbackSdlPath = bundledFallbackKdlPath;

    static string bundledFallbackJsonPath()
    {
        string p = buildPath(getcwd(), "src", "modules", "toolchain_advisor", "fallback-advisor.json");
        if (exists(p))
            return p;
        return buildPath(dirName(thisExePath()), "fallback-advisor.json");
    }

    Widget build() @trusted
    {
        if (_catalog.steps.length == 0)
            return Muted("Toolchain advisor definitions not found.");
        applyPendingJump();
        const cw = contentWidth();
        const wide = cw >= 860;
        // Narrower list, with a large preview to its right.
        const listW = wide ? 300f : cw;
        const previewW = wide ? 380f : cw;
        const stepW = wide ? listW + previewW + 12 + 28 : cw;
        Widget[] steps;
        foreach (i, step; _catalog.steps)
        {
            if (i > 0)
                steps ~= downArrow();
            steps ~= stepBox(i, step, listW, previewW, wide);
        }
        auto flow = VStack(steps).spacing(6).alignItems(AlignItems.Stretch);
        auto ctx = Card(contextPanel(wide ? cw - stepW - 60 : cw - 40));
        Widget intro = Muted("Pick options in each step. History, comparisons, and guidance appear in the context panel.");
        Widget[] head = [hierarchyView(), previewSwitch(), intro];
        if (wide)
            return Col(head[0], head[1], head[2],
                HStack(flow.width(stepW), VStack(ctx).flexGrow(1).alignItems(AlignItems.Stretch))
                .spacing(16).alignItems(AlignItems.Start).width(Length.percent(100)));
        return Col(head[0], head[1], head[2], flow, ctx);
    }

    private struct HierItem
    {
        Widget w;
        float width;
    }

    // --- hierarchy view -----------------------------------------------------------

    private Widget hierarchyView() @trusted
    {
        HierItem[] items;
        foreach (i, step; _catalog.steps)
        {
            auto hi = hierarchyItem(step);
            if (i > 0)
            {
                // Keep the arrow attached to the step that follows it when wrapping.
                hi = HierItem(HStack(VectorIcon(lucideChevronRight(), 16), hi.w).spacing(6).alignItems(AlignItems.Center), hi.width + 22);
            }
            items ~= hi;
        }
        const avail = contentWidth() - 24;
        Widget[] lines;
        Widget[] cur;
        float used = 0;
        foreach (it; items)
        {
            if (cur.length && used + it.width > avail)
            {
                lines ~= HStack(cur).spacing(6).alignItems(AlignItems.Center);
                cur = null;
                used = 0;
            }
            cur ~= it.w;
            used += it.width + 6;
        }
        if (cur.length)
            lines ~= HStack(cur).spacing(6).alignItems(AlignItems.Center);
        auto flow = VStack(lines).spacing(4).alignItems(AlignItems.Start).width(Length.percent(100));
        return hintSurface(flow.paddingXY(10, 8), SurfaceRole.muted, true, 8);
    }

    private ClickHandler makeJump(string sid) @trusted
    {
        return () @trusted {
            _focusStepId = sid;
            _pendingJump = sid;
            uiRebuild();
        };
    }

    private HierItem hierarchyItem(AdvisorStep step) @trusted
    {
        const selId = _selections.get(step.id, "");
        auto opt = findOption(_catalog, step.id, selId);
        Widget[] kids;
        kids ~= Label(step.title, LabelStyle.headline); // bold titles
        auto g = brandGlyph(primaryIconForOption(selId));
        if (g is null)
        {
            auto terms = splitLabelTerms(opt.label);
            foreach (t; terms)
                if (t.icon.length && g is null)
                    g = brandGlyph(t.icon);
        }
        if (g !is null)
            kids ~= paintedIcon(g, 18, 1f);
        kids ~= Label(opt.label.length ? opt.label : "Not chosen", LabelStyle.tertiary);
        auto item = HStack(kids).spacing(6).alignItems(AlignItems.Center)
            .paddingXY(8, 4).focusable().onClick(makeJump(step.id));
        float iw = 16 + 6;
        iw += measureText(step.title, 13, true) + 6;
        if (g !is null) iw += 18 + 6;
        iw += measureText(opt.label.length ? opt.label : "Not chosen", 12, false);
        return HierItem(hintSurface(item, step.id == _focusStepId ? SurfaceRole.listRowSelected : SurfaceRole.listRow, false, 6), iw);
    }

    /// Scroll the page so the pending step card is visible.
    private void applyPendingJump() @trusted nothrow
    {
        if (!_pendingJump.length || _store is null)
            return;
        const target = "advisor-step-" ~ _pendingJump;
        _pendingJump = null;
        try
        {
            auto store = _store;
            NodeId found;
            foreach (i, ref n; store.nodes)
                if (n.anchorId == target)
                    found = NodeId(cast(uint) i);
            if (!found.valid)
                return;
            // Find the enclosing page scroll view.
            NodeId sv;
            for (auto p = (*store)[found].parent; p.valid; p = (*store)[p].parent)
                if ((*store)[p].kind == NodeKind.ScrollView)
                {
                    sv = p;
                    break;
                }
            if (!sv.valid)
                return;
            const y = (*store)[found].y - (*store)[sv].y + (*store)[sv].scrollY - 12;
            setScrollOffset("page", y < 0 ? 0 : y);
        }
        catch (Exception)
        {
        }
    }

    // --- preview variant switch ---------------------------------------------------

    private Widget previewSwitch() @trusted
    {
        auto a = StyledButton("Example screenshot", _preview == AdvisorPreviewVariant.screenshot
            ? ButtonVariant.accent : ButtonVariant.bordered, () @trusted {
                choosePreview(AdvisorPreviewVariant.screenshot);
            });
        auto b = StyledButton("Large icon", _preview == AdvisorPreviewVariant.largeIcon
            ? ButtonVariant.accent : ButtonVariant.bordered, () @trusted {
                choosePreview(AdvisorPreviewVariant.largeIcon);
            });
        return HStack(Label("Preview:", LabelStyle.secondary), a, b).spacing(6).alignItems(AlignItems.Center);
    }

    // --- arrows -------------------------------------------------------------------

    /// Beefy, centered down arrow between steps, about twice the old height.
    private Widget downArrow() @trusted
    {
        // DUI step-flow arrow: centered, bold stroke, ~2x the height of a text arrow.
        return StepFlowArrow(StepArrowAlign.centered, 32f, 16f, 3.2f);
    }

    // --- icons --------------------------------------------------------------------

    /// Draw a glyph through custom paint so alpha and stroke weight can be controlled.
    private Widget paintedIcon(const(IconGlyph)* g, float size, float alpha, float strokeBoost = 0f) @trusted
    {
        auto box = Container().width(size).height(size);
        return hintCustomPaint(box, (ref DisplayList list, const ref ThemeTokens tokens,
            float x, float y, float w, float h) @trusted {
            if (g is null)
                return;
            IconGlyph copy;
            if (strokeBoost > 0f)
            {
                IconLayer[] layers;
                foreach (l; g.layers)
                {
                    auto lc = IconLayer(l.slot, l.fill, strokeBoost, l.roundCap, l.customColor, l.prims);
                    layers ~= lc;
                }
                copy = IconGlyph(g.name, g.viewBox, layers.idup);
            }
            IconPalette pal;
            const c = tokens.colors;
            pal.fg = c.label;
            pal.muted = c.secondaryLabel;
            pal.accent = c.focusRing;
            pal.danger = c.destructive;
            pal.success = c.success;
            pal.warning = c.warning;
            if (alpha < 0.999f)
            {
                foreach (p; [&pal.fg, &pal.muted, &pal.accent, &pal.danger, &pal.success, &pal.warning])
                    p.a = cast(ubyte)(p.a * alpha);
            }
            emitIcon(list, strokeBoost > 0f ? &copy : g, x, y, w, h, pal);
        });
    }

    /// Colored brand icon; alpha fades colors. Near-black brand colors (Apple, GitHub)
    /// switch to the theme label color on dark themes, and near-white parts switch to
    /// the label color on light themes, so monochrome marks stay visible.
    private Widget brandIcon(const(IconGlyph)* g, float size, float alpha) @trusted
    {
        if (g is null)
            return Container().width(size).height(size);
        auto box = Container().width(size).height(size);
        return hintCustomPaint(box, (ref DisplayList list, const ref ThemeTokens tokens,
            float x, float y, float w, float h) @trusted {
            if (g is null)
                return;
            const c = tokens.colors;
            const darkTheme = (cast(int) c.windowBackground.r + c.windowBackground.g + c.windowBackground.b) < 360;
            IconLayer[] layers;
            foreach (l; g.layers)
            {
                IconLayer lc = l;
                ColorRgba col = lc.customColor;
                if (lc.slot == IconColorSlot.custom)
                {
                    const lum = (cast(int) col.r * 299 + col.g * 587 + col.b * 114) / 1000;
                    if (darkTheme && lum < 40)
                        col = c.label;
                    else if (!darkTheme && lum > 235)
                        col = c.label;
                    col.a = cast(ubyte)(col.a * alpha);
                    lc.customColor = col;
                }
                layers ~= lc;
            }
            auto copy = IconGlyph(g.name, g.viewBox, layers.idup);
            IconPalette pal;
            pal.fg = c.label;
            pal.muted = c.secondaryLabel;
            pal.accent = c.focusRing;
            pal.danger = c.destructive;
            pal.success = c.success;
            pal.warning = c.warning;
            if (alpha < 0.999f)
            {
                foreach (pp; [&pal.fg, &pal.muted, &pal.accent, &pal.danger, &pal.success, &pal.warning])
                    pp.a = cast(ubyte)(pp.a * alpha);
            }
            emitIcon(list, &copy, x, y, w, h, pal);
        });
    }
    private struct Piece
    {
        const(IconGlyph)* icon;
        string text;
        float w;
    }

    /// Label with a colored icon in front of each distinct term. Pieces wrap onto
    /// further lines when they do not fit in maxW.
    private Widget termLabel(string label, float alpha, float maxW, LabelStyle style = LabelStyle.body) @trusted
    {
        auto terms = splitLabelTerms(label);
        Piece[] pieces;
        bool anyIcon = false;
        foreach (t; terms)
        {
            const(IconGlyph)* g = null;
            if (t.icon.length)
            {
                g = brandGlyph(t.icon);
                if (g !is null)
                    anyIcon = true;
            }
            // Split into words, remembering leading/trailing spaces so text stays readable.
            string txt = t.text;
            bool leadSpace = txt.length && txt[0] == ' ';
            auto words = txt.split(" ");
            string[] clean;
            foreach (wd; words)
                if (wd.length)
                    clean ~= wd;
            if (clean.length == 0)
            {
                if (g !is null)
                {
                    Piece pc;
                    pc.icon = g;
                    pc.w = 20f;
                    pieces ~= pc;
                }
                else if (txt.length)
                {
                    Piece pc;
                    pc.text = txt;
                    pc.w = measureText(txt, 13, false);
                    pieces ~= pc;
                }
                continue;
            }
            foreach (wi, wd; clean)
            {
                Piece pc;
                pc.icon = wi == 0 ? g : null;
                string word = wd;
                const isLast = wi + 1 == clean.length;
                const trailSpace = isLast && txt.length && txt[$ - 1] == ' ';
                const prefixSpace = wi > 0 || (wi == 0 && leadSpace && g is null);
                if (prefixSpace)
                    word = " " ~ word;
                if (trailSpace)
                    word ~= " ";
                pc.text = word;
                pc.w = (pc.icon !is null ? 20f : 0f) + measureText(word, 13, false) + 4f;
                pieces ~= pc;
            }
        }
        if (!anyIcon)
        {
            Piece pc;
            pc.icon = brandGlyph("git");
            pc.w = 20f;
            pieces = pc ~ pieces;
        }
        Widget[] lines;
        Widget[] cur;
        float used = 0;
        foreach (pc; pieces)
        {
            if (cur.length && maxW > 0 && used + pc.w > maxW)
            {
                lines ~= HStack(cur).spacing(3).alignItems(AlignItems.Center);
                cur = null;
                used = 0;
            }
            if (pc.icon !is null)
                cur ~= brandIcon(pc.icon, 16, alpha);
            if (pc.text.length)
                cur ~= Label(pc.text, style);
            used += pc.w;
        }
        if (cur.length)
            lines ~= HStack(cur).spacing(3).alignItems(AlignItems.Center);
        if (lines.length == 1)
            return lines[0];
        return VStack(lines).spacing(2).alignItems(AlignItems.Start);
    }
    private ClickHandler makeOptionPick(string sid, string oid) @trusted
    {
        return () @trusted {
            _selections[sid] = oid;
            _focusStepId = sid;
            uiRebuild();
        };
    }

    private Widget stepBox(size_t i, AdvisorStep step, float listW, float previewW, bool wide)
    {
        // Section header: monochrome section icon + title.
        Widget[] kids = [
            HStack(VectorIcon(sectionGlyph(step.id), 18), Label(step.title, LabelStyle.headline))
                .spacing(8).alignItems(AlignItems.Center)
        ];
        if (step.hint.length)
            kids ~= Muted(step.hint, (wide ? listW + previewW : listW) - 10);
        if (step.options.length > 6)
            kids ~= Field(&_filters[i], "Filter…").width(listW);
        const q = toLower(_filters[i].value);
        const iconAlpha = _preview == AdvisorPreviewVariant.largeIcon ? 0.4f : 1f;
        Widget[] rows;
        const selected = _selections.get(step.id, "");
        foreach (opt; step.options)
        {
            if (q.length && !toLower(opt.label).canFind(q) && !toLower(opt.id).canFind(q))
                continue;
            rows ~= ClickRow(termLabel(opt.label, iconAlpha, listW - 36), opt.id == selected,
                makeOptionPick(step.id, opt.id), 8, 6, 6, 5);
        }
        if (!rows.length)
            rows ~= Muted("No options match.");
        Widget list = rows.length > 7 ? ScrollBox("advisor-step-" ~ step.id, 7 * 32, LongCol(rows, 2)) : LongCol(rows, 2);
        // Distinct inner style per step (DUI list box styles) so each list box
        // stands apart from its card and from the neighbouring steps' lists.
        ListBoxStyle listStyle;
        switch (i % 3)
        {
        case 0: listStyle = ListBoxStyle.themeHardcoded; break;
        case 1: listStyle = ListBoxStyle.themeBlendedRuntime; break;
        default: listStyle = ListBoxStyle.themeDerivedCompileTime; break;
        }
        auto listBox = ListBoxSurface(list, listStyle, 6, 8).width(listW);
        auto preview = previewPane(step, selected, previewW);
        Widget body;
        if (wide)
            body = HStack(listBox, preview).spacing(12).alignItems(AlignItems.Start);
        else
            body = VStack(listBox, preview).spacing(10).alignItems(AlignItems.Stretch);
        kids ~= body;
        auto card = Card(kids).anchorId("advisor-step-" ~ step.id);
        if (_store is null)
            _store = card.store;
        return step.id == _focusStepId ? hintSurface(VStack(card).padding(2).alignItems(AlignItems.Stretch),
            SurfaceRole.badgeAccent, false, 10) : card;
    }

    private Widget previewPane(AdvisorStep step, string selected, float w) @trusted
    {
        auto opt = findOption(_catalog, step.id, selected);
        const h = w * 300f / 480f;
        Widget inner; bool hasInner = false;
        string caption;
        if (_preview == AdvisorPreviewVariant.screenshot)
        {
            DecodedImage img;
            if (previewImage(opt.id, img))
            {
                hasInner = true; inner = MeshView(img.rgba, img.width, img.height).width(w - 16).height((w - 16) * 300f / 480f);
                caption = "Example: " ~ opt.label;
            }
        }
        if (!hasInner)
        {
            auto g = brandGlyph(primaryIconForOption(opt.id));
            if (g is null)
            {
                foreach (t; splitLabelTerms(opt.label))
                    if (t.icon.length && g is null)
                        g = brandGlyph(t.icon);
            }
            const sz = w * 0.55f;
            hasInner = true; inner = VStack(brandIcon(g, sz, 1f)).width(w - 16).height((w - 16) * 300f / 480f)
                .alignItems(AlignItems.Center).justifyContent(JustifyContent.Center);
            caption = opt.label;
        }
        auto box = VStack(inner, Label(caption, LabelStyle.tertiary)).spacing(6).padding(8)
            .width(w).alignItems(AlignItems.Center);
        return hintSurface(box, SurfaceRole.muted, true, 8);
    }

    private Widget contextPanel(float w)
    {
        Widget[] k;
        if (_focusStepId.length == 0 || _focusStepId !in _selections)
            return Muted("Select an option in any step to see its history, comparisons, and how it relates to alternates.", w);
        auto opt = findOption(_catalog, _focusStepId, _selections[_focusStepId]);
        if (opt.id.length == 0)
            return Muted("Select an option in any step to see its history, comparisons, and how it relates to alternates.", w);
        k ~= termLabel(opt.label, 1f, w, LabelStyle.title2);
        if (opt.era.length)
            k ~= Label("Era: " ~ opt.era, LabelStyle.tertiary);
        if (opt.overview.length)
        {
            k ~= Label("Overview", LabelStyle.headline);
            k ~= Para(opt.overview, LabelStyle.body, w);
        }
        if (opt.timeline.length)
        {
            k ~= Label("Timeline", LabelStyle.headline);
            foreach (m; opt.timeline)
            {
                k ~= Label(m.period ~ " — " ~ m.title, LabelStyle.body);
                k ~= Muted(m.summary, w);
            }
        }
        if (opt.alternates.length)
        {
            k ~= Label("Compare alternates", LabelStyle.headline);
            foreach (alt; opt.alternates)
            {
                Widget[] b = [Label(alt.title.length ? alt.title : ("vs " ~ alt.versus), LabelStyle.headline)];
                if (alt.summary.length)
                    b ~= Muted(alt.summary, w - 30);
                if (alt.preferWhen.length)
                    b ~= Muted("Prefer when: " ~ alt.preferWhen, w - 30);
                if (alt.problemsSolved.length)
                    b ~= Muted("Addresses: " ~ alt.problemsSolved, w - 30);
                k ~= hintSurface(VStack(b).spacing(4).padding(8).alignItems(AlignItems.Stretch).width(Length.percent(100)),
                    SurfaceRole.muted, false, 8);
            }
        }
        auto ranked = rankRecommendations(_catalog.recommendations, _selections);
        auto best = pickBestRecommendation(ranked);
        k ~= Separator();
        k ~= Label("Guidance for full selection", LabelStyle.secondary);
        k ~= Label(best.title, LabelStyle.title3);
        k ~= Para(best.summary, LabelStyle.body, w);
        if (best.docs.length)
        {
            const docs = best.docs;
            k ~= Row(Btn("Read docs", () @trusted { openUrlInBrowser(docs); }));
        }
        return LongCol(k, 6);
    }
}
