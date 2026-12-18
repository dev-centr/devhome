module modules.toolchain_advisor.ui;

import dui;
import ui.kit;
import ui.context;
import modules.toolchain_advisor.model;
import modules.toolchain_advisor.sdl_parser : loadAdvisorCatalogFromKdl;
import modules.infra.ui : openUrlInBrowser;
import std.algorithm : canFind;
import std.conv : to;
import std.path : buildPath, dirName;
import std.file : exists, getcwd, thisExePath;
import std.string : toLower;

/// Decision flow (steps) + context panel (history, alternates, ranked guidance).
class ToolchainAdvisorPanel
{
    AdvisorCatalog _catalog;
    string[string] _selections;
    string _focusStepId;
    State!string[] _filters;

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
    }

    static AdvisorCatalog loadCatalog(string kdlPath, string jsonFallbackPath)
    {
        auto catalog = loadAdvisorCatalogFromKdl(kdlPath);
        if (catalog.steps.length > 0)
            return catalog;
        return loadAdvisorCatalog(jsonFallbackPath);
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
        const wide = contentWidth() >= 860;
        const stepW = wide ? 320f : contentWidth();
        Widget[] steps;
        foreach (i, step; _catalog.steps)
        {
            if (i > 0)
                steps ~= Label("↓", LabelStyle.tertiary);
            steps ~= stepBox(i, step, stepW);
        }
        auto flow = VStack(steps).spacing(6).alignItems(AlignItems.Stretch);
        auto ctx = Card(contextPanel(wide ? contentWidth() - stepW - 60 : contentWidth() - 40));
        Widget intro = Muted("Pick options in each step. History, comparisons, and guidance appear in the context panel.");
        if (wide)
            return Col(intro, HStack(flow.width(stepW), VStack(ctx).flexGrow(1).alignItems(AlignItems.Stretch))
                .spacing(16).alignItems(AlignItems.Start).width(Length.percent(100)));
        return Col(intro, flow, ctx);
    }

    private ClickHandler makeOptionPick(string sid, string oid) @trusted
    {
        return () @trusted {
            _selections[sid] = oid;
            _focusStepId = sid;
            uiRebuild();
        };
    }

    private Widget stepBox(size_t i, AdvisorStep step, float w)
    {
        Widget[] kids = [Label(step.title, LabelStyle.headline)];
        if (step.hint.length)
            kids ~= Muted(step.hint, w - 30);
        if (step.options.length > 6)
            kids ~= Field(&_filters[i], "Filter…");
        const q = toLower(_filters[i].value);
        Widget[] rows;
        const selected = _selections.get(step.id, "");
        foreach (opt; step.options)
        {
            if (q.length && !toLower(opt.label).canFind(q) && !toLower(opt.id).canFind(q))
                continue;
            rows ~= TextRow(opt.label, opt.id == selected, makeOptionPick(step.id, opt.id));
        }
        if (!rows.length)
            rows ~= Muted("No options match.");
        kids ~= rows.length > 7 ? ScrollBox("advisor-step-" ~ step.id, 7 * 32, LongCol(rows, 2)) : LongCol(rows, 2);
        auto card = Card(kids);
        return step.id == _focusStepId ? hintSurface(VStack(card).padding(2).alignItems(AlignItems.Stretch),
            SurfaceRole.badgeAccent, false, 10) : card;
    }

    private Widget contextPanel(float w)
    {
        Widget[] k;
        if (_focusStepId.length == 0 || _focusStepId !in _selections)
            return Muted("Select an option in any step to see its history, comparisons, and how it relates to alternates.", w);
        auto opt = findOption(_catalog, _focusStepId, _selections[_focusStepId]);
        if (opt.id.length == 0)
            return Muted("Select an option in any step to see its history, comparisons, and how it relates to alternates.", w);
        k ~= Label(opt.label, LabelStyle.title2);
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
