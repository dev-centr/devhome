module modules.content_create.loader;

import modules.content_create.model;
import modules.infra.kdl_util;
import std.algorithm : canFind;
import std.file : exists, getcwd, thisExePath;
import std.path : buildPath, dirName;
import std.string : toLower;

string resolveContentTypesKdlPath()
{
    string fileName = "content-types.kdl";
    string[] candidates = [
        buildPath(getcwd(), "src", "modules", "content_create", fileName),
        buildPath(getcwd(), "app", "src", "modules", "content_create", fileName),
        buildPath(dirName(thisExePath()), "src", "modules", "content_create", fileName),
        buildPath(dirName(thisExePath()), fileName),
    ];
    foreach (c; candidates)
        if (exists(c))
            return c;
    return candidates[0];
}

alias resolveContentTypesSdlPath = resolveContentTypesKdlPath;

/// Default ecosystems when KDL omits them (by type id, then classification).
string[] defaultEcosystemsFor(string typeId, string classificationId, string[] parentEco)
{
    string id = typeId.toLower();
    switch (id)
    {
    case "typescript", "javascript", "mdx", "toon":
        return ["general", "js"];
    case "java":
        return ["general", "jvm", "java"];
    case "csharp", "cs":
        return ["general", "dotnet"];
    case "python":
        return ["general", "python"];
    case "rust":
        return ["general", "rust"];
    case "go":
        return ["general", "go"];
    case "d":
        return ["general", "d"];
    case "c", "cpp":
        return ["general", "cpp"];
    case "openapi", "protobuf", "json-schema", "avro", "yaml", "dotenv":
        return ["general", "devops"];
    case "csv", "tsv", "jsonl":
        return ["general", "data"];
    case "centrmark", "asciidoc", "markdown", "djot", "rst", "orgmode", "typst":
        return ["general", "docs"];
    default:
        break;
    }
    if (parentEco.length)
        return parentEco.dup;
    switch (classificationId)
    {
    case "docs":
        return ["general", "docs"];
    case "data":
        return ["general", "data"];
    case "schema":
        return ["general", "devops"];
    case "code":
        return ["general"];
    default:
        return ["general"];
    }
}

private void applyEcosystems(ref ContentTypeNode n, string classificationId, string[] parentEco)
{
    if (n.ecosystems.length == 0)
        n.ecosystems = defaultEcosystemsFor(n.id, classificationId, parentEco);
    foreach (ref ch; n.children)
        applyEcosystems(ch, classificationId, n.ecosystems);
}

private string[] uniqueKdlStrList(const(KdlNode)* parent, string name)
{
    string[] result;
    foreach (s; kdlStrList(parent, name))
        if (s.length && !result.canFind(s))
            result ~= s;
    return result;
}

private ContentTypeNode parseType(const(KdlNode)* t)
{
    ContentTypeNode n;
    n.id = kdlStr(t, "id");
    n.label = kdlStr(t, "label");
    n.role = kdlStr(t, "role");
    n.description = kdlStr(t, "description");
    n.extension = kdlStr(t, "extension");
    n.suggestedName = kdlStr(t, "suggestedName");
    n.templateBody = kdlStr(t, "template");
    n.inventedYear = kdlInt(t, "inventedYear", 0);
    n.lastUpdated = kdlStr(t, "lastUpdated");
    n.repoUrl = kdlStr(t, "repo");
    if (n.repoUrl.length == 0)
        n.repoUrl = kdlStr(t, "repoUrl");
    n.specUrl = kdlStr(t, "spec");
    if (n.specUrl.length == 0)
        n.specUrl = kdlStr(t, "specUrl");
    n.homepage = kdlStr(t, "homepage");
    n.vitality = kdlStr(t, "vitality");
    n.ecosystems = uniqueKdlStrList(t, "ecosystem");
    bool hasCreatable = kdlHasChild(t, "creatable");
    if (hasCreatable)
        n.creatable = kdlBool(t, "creatable", true);
    else
        n.creatable = n.extension.length > 0;

    foreach (ref child; t.children)
    {
        if (child.name == "type")
            n.children ~= parseType(&child);
    }
    if (n.children.length > 0 && !hasCreatable && n.extension.length == 0)
        n.creatable = false;
    if (n.vitality.length == 0)
        n.vitality = n.creatable ? "mature" : "reference";
    return n;
}

private ContentClassification parseClassification(const(KdlNode)* t)
{
    ContentClassification c;
    c.id = kdlStr(t, "id");
    c.label = kdlStr(t, "label");
    c.summary = kdlStr(t, "summary");
    foreach (ref child; t.children)
    {
        if (child.name == "type")
            c.types ~= parseType(&child);
    }
    foreach (ref n; c.types)
        applyEcosystems(n, c.id, null);
    return c;
}

private LineageScope parseLineage(const(KdlNode)* t)
{
    LineageScope lin;
    lin.scopeId = kdlStr(t, "scope");
    foreach (ref child; t.children)
    {
        if (child.name != "edge")
            continue;
        LineageEdge e;
        e.fromId = kdlStr(&child, "from");
        e.toId = kdlStr(&child, "to");
        e.kind = kdlStr(&child, "kind");
        e.note = kdlStr(&child, "note");
        lin.edges ~= e;
    }
    return lin;
}

ContentTypesCatalog loadContentTypesCatalog(string path = "")
{
    ContentTypesCatalog cat;
    auto p = path.length == 0 ? resolveContentTypesKdlPath() : path;
    KdlDocument doc;
    if (!tryParseKdlFile(p, doc))
        return cat;

    auto ct = doc.node("contentTypes");
    if (ct is null)
        return cat;

    cat.version_ = kdlInt(ct, "version", 1);
    foreach (ref child; ct.children)
    {
        if (child.name == "classification")
            cat.classifications ~= parseClassification(&child);
        else if (child.name == "lineage")
            cat.lineages ~= parseLineage(&child);
    }
    return cat;
}
