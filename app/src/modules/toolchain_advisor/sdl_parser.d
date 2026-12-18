module modules.toolchain_advisor.sdl_parser;

import modules.infra.kdl_util;
import modules.toolchain_advisor.model;
import std.json;

private AdvisorTimelineEntry[] parseTimeline(const(KdlNode)* optionNode)
{
    AdvisorTimelineEntry[] entries;
    auto tl = kdlChild(optionNode, "timeline");
    if (tl is null)
        return entries;
    foreach (ref m; tl.children)
    {
        if (m.name != "milestone")
            continue;
        AdvisorTimelineEntry e;
        e.period = kdlStr(&m, "period");
        e.title = kdlStr(&m, "title");
        e.summary = kdlStr(&m, "summary");
        entries ~= e;
    }
    return entries;
}

private AdvisorAlternate[] parseAlternates(const(KdlNode)* optionNode)
{
    AdvisorAlternate[] alts;
    foreach (ref altNode; optionNode.children)
    {
        if (altNode.name != "alternate")
            continue;
        AdvisorAlternate a;
        a.versus = kdlStr(&altNode, "versus");
        a.title = kdlStr(&altNode, "title");
        a.summary = kdlStr(&altNode, "summary");
        a.preferWhen = kdlStr(&altNode, "preferWhen");
        a.problemsSolved = kdlStr(&altNode, "problemsSolved");
        alts ~= a;
    }
    return alts;
}

private AdvisorOption parseOption(const(KdlNode)* optionNode)
{
    AdvisorOption opt;
    opt.id = kdlStr(optionNode, "id");
    opt.label = kdlStr(optionNode, "label");
    opt.era = kdlStr(optionNode, "era");
    opt.overview = kdlStr(optionNode, "overview");
    opt.timeline = parseTimeline(optionNode);
    opt.alternates = parseAlternates(optionNode);
    return opt;
}

private AdvisorStep parseStep(const(KdlNode)* stepNode)
{
    AdvisorStep step;
    step.id = kdlStr(stepNode, "id");
    step.title = kdlStr(stepNode, "title");
    step.hint = kdlStr(stepNode, "hint");
    auto optionsNode = kdlChild(stepNode, "options");
    if (optionsNode !is null)
    {
        foreach (ref optNode; optionsNode.children)
        {
            if (optNode.name == "option")
                step.options ~= parseOption(&optNode);
        }
    }
    foreach (ref optNode; stepNode.children)
    {
        if (optNode.name == "option")
            step.options ~= parseOption(&optNode);
    }
    return step;
}

private string[][string] parseMatch(const(KdlNode)* recNode)
{
    string[][string] rules;
    auto matchNode = kdlChild(recNode, "match");
    if (matchNode is null)
        return rules;
    foreach (ref dimNode; matchNode.children)
    {
        string[] allowed;
        foreach (ref v; dimNode.arguments)
            allowed ~= kdlValueStr(v);
        rules[dimNode.name] = allowed;
    }
    return rules;
}

private AdvisorRecommendation parseRecommendation(const(KdlNode)* recNode)
{
    AdvisorRecommendation rec;
    rec.id = kdlStr(recNode, "id");
    rec.title = kdlStr(recNode, "title");
    rec.summary = kdlStr(recNode, "summary");
    rec.docs = kdlStr(recNode, "docs");
    rec.tooling = kdlStrList(recNode, "tooling");
    rec.caveats = kdlStrList(recNode, "caveats");
    rec.matchRules = parseMatch(recNode);
    return rec;
}

AdvisorCatalog loadAdvisorCatalogFromKdl(string kdlPath)
{
    auto catalog = AdvisorCatalog();
    KdlDocument doc;
    if (!tryParseKdlFile(kdlPath, doc))
        return catalog;

    auto ta = doc.node("toolchainAdvisor");
    if (ta is null)
        return catalog;

    catalog.version_ = kdlInt(ta, "version", 0);

    auto stepsRoot = kdlChild(ta, "steps");
    if (stepsRoot !is null)
    {
        foreach (ref stepNode; stepsRoot.children)
        {
            if (stepNode.name == "step")
                catalog.steps ~= parseStep(&stepNode);
        }
    }

    auto recRoot = kdlChild(ta, "recommendations");
    if (recRoot !is null)
    {
        foreach (ref recNode; recRoot.children)
        {
            if (recNode.name == "recommendation")
                catalog.recommendations ~= parseRecommendation(&recNode);
        }
    }

    return catalog;
}

alias loadAdvisorCatalogFromSdl = loadAdvisorCatalogFromKdl;

/// Serialize catalog to JSON for web bundle / compile step.
string advisorCatalogToJson(const AdvisorCatalog catalog)
{
    JSONValue root;
    root["version"] = JSONValue(catalog.version_);
    JSONValue steps = JSONValue.emptyArray;
    foreach (step; catalog.steps)
    {
        JSONValue s;
        s["id"] = JSONValue(step.id);
        s["title"] = JSONValue(step.title);
        s["hint"] = JSONValue(step.hint);
        JSONValue opts = JSONValue.emptyArray;
        foreach (opt; step.options)
        {
            JSONValue o;
            o["id"] = JSONValue(opt.id);
            o["label"] = JSONValue(opt.label);
            o["era"] = JSONValue(opt.era);
            o["overview"] = JSONValue(opt.overview);
            JSONValue tl = JSONValue.emptyArray;
            foreach (m; opt.timeline)
            {
                JSONValue me;
                me["period"] = JSONValue(m.period);
                me["title"] = JSONValue(m.title);
                me["summary"] = JSONValue(m.summary);
                tl.array ~= me;
            }
            o["timeline"] = tl;
            JSONValue al = JSONValue.emptyArray;
            foreach (a; opt.alternates)
            {
                JSONValue ae;
                ae["versus"] = JSONValue(a.versus);
                ae["title"] = JSONValue(a.title);
                ae["summary"] = JSONValue(a.summary);
                ae["preferWhen"] = JSONValue(a.preferWhen);
                ae["problemsSolved"] = JSONValue(a.problemsSolved);
                al.array ~= ae;
            }
            o["alternates"] = al;
            opts.array ~= o;
        }
        s["options"] = opts;
        steps.array ~= s;
    }
    root["steps"] = steps;

    JSONValue recs = JSONValue.emptyArray;
    foreach (rec; catalog.recommendations)
    {
        JSONValue r;
        r["id"] = JSONValue(rec.id);
        r["title"] = JSONValue(rec.title);
        r["summary"] = JSONValue(rec.summary);
        r["docs"] = JSONValue(rec.docs);
        JSONValue tooling = JSONValue.emptyArray;
        foreach (t; rec.tooling)
            tooling.array ~= JSONValue(t);
        r["tooling"] = tooling;
        JSONValue caveats = JSONValue.emptyArray;
        foreach (c; rec.caveats)
            caveats.array ~= JSONValue(c);
        r["caveats"] = caveats;
        JSONValue match = JSONValue.emptyObject;
        foreach (stepId, allowed; rec.matchRules)
        {
            JSONValue arr = JSONValue.emptyArray;
            foreach (id; allowed)
                arr.array ~= JSONValue(id);
            match.object[stepId] = arr;
        }
        r["match"] = match;
        recs.array ~= r;
    }
    root["recommendations"] = recs;
    return root.toPrettyString();
}
