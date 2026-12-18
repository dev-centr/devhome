/// Read and write .devcentr.kdl (falling back to legacy .devcentr.sdl) for per-repo settings such as gitignore suppressions.
module modules.repo_tools.devcentr_sdl;

import modules.infra.kdl_util;
import std.algorithm : canFind, filter, map;
import std.array : array;
import std.file : exists, readText, write;
import std.path : buildPath;
import std.string : indexOf, strip;

private string[] parseLegacySuppressions(string content)
{
    string[] arr;
    auto giIdx = content.indexOf("gitignore");
    if (giIdx < 0)
        return arr;
    auto smIdx = content.indexOf("suppressMissing", giIdx);
    if (smIdx < 0)
        return arr;
    auto openBr = content.indexOf('[', smIdx);
    auto closeBr = openBr >= 0 ? content.indexOf(']', openBr) : -1;
    if (openBr < 0 || closeBr < 0)
        return arr;
    auto slice = content[openBr + 1 .. closeBr];
    size_t i = 0;
    while (i < slice.length)
    {
        if (slice[i] == '"')
        {
            i++;
            string val;
            while (i < slice.length && slice[i] != '"')
            {
                if (slice[i] == '\\' && i + 1 < slice.length)
                {
                    i++;
                    val ~= slice[i];
                }
                else
                    val ~= slice[i];
                i++;
            }
            if (val.length > 0)
                arr ~= val;
        }
        i++;
    }
    return arr;
}

/// Load suppressed gitignore patterns from .devcentr.kdl (or .devcentr.sdl fallback). Returns empty array if missing.
string[] loadGitignoreSuppressions(string repoRoot)
{
    auto kdlPath = buildPath(repoRoot, ".devcentr.kdl");
    auto sdlPath = buildPath(repoRoot, ".devcentr.sdl");
    string path = exists(kdlPath) ? kdlPath : (exists(sdlPath) ? sdlPath : "");
    if (!path.length)
        return [];
    try
    {
        auto content = readText(path);
        try
        {
            auto doc = parseKdlText(content);
            auto gitignoreNode = doc.node("gitignore");
            if (gitignoreNode is null)
                return [];
            return kdlStrList(gitignoreNode, "suppressMissing").filter!(s => s.length > 0).array;
        }
        catch (Exception)
        {
            if (path == sdlPath)
                return parseLegacySuppressions(content);
            return [];
        }
    }
    catch (Exception)
    {
        return [];
    }
}

/// Add or ensure a suppression exists. Writes back to .devcentr.kdl.
void addGitignoreSuppression(string repoRoot, string pattern)
{
    string[] suppressions = loadGitignoreSuppressions(repoRoot);
    if (suppressions.canFind(pattern))
        return;
    suppressions ~= pattern;
    saveGitignoreSuppressions(repoRoot, suppressions);
}

/// Remove a suppression.
void removeGitignoreSuppression(string repoRoot, string pattern)
{
    auto suppressions = loadGitignoreSuppressions(repoRoot).filter!(p => p != pattern).array;
    saveGitignoreSuppressions(repoRoot, suppressions);
}

private KdlNode buildGitignoreNode(string[] suppressions)
{
    KdlNode gi;
    gi.name = "gitignore";
    KdlNode sm;
    sm.name = "suppressMissing";
    foreach (p; suppressions)
        sm.arguments ~= KdlValue.fromString(p);
    gi.children = [sm];
    return gi;
}

/// Save suppressions to .devcentr.kdl as valid KDL 2. Creates file if needed.
void saveGitignoreSuppressions(string repoRoot, string[] suppressions)
{
    auto path = buildPath(repoRoot, ".devcentr.kdl");
    KdlDocument doc;
    if (exists(path))
    {
        try
            doc = parseKdlFile(path);
        catch (Exception)
            doc = KdlDocument.init;
    }

    auto giNode = buildGitignoreNode(suppressions);
    bool replaced = false;
    foreach (ref n; doc.nodes)
    {
        if (n.name == "gitignore")
        {
            n = giNode;
            replaced = true;
            break;
        }
    }
    if (!replaced)
        doc.nodes ~= giNode;

    write(path, writeKdl(doc, KdlVersion.v2));
}

unittest
{
    import std.file : mkdirRecurse, rmdirRecurse, tempDir;
    import std.uuid : randomUUID;

    auto dir = buildPath(tempDir, "vibrato-devcentr-kdl-" ~ randomUUID().toString);
    mkdirRecurse(dir);
    scope (exit)
        rmdirRecurse(dir);

    // Legacy .devcentr.sdl fallback (including old bracketed syntax)
    write(buildPath(dir, ".devcentr.sdl"), "gitignore {\n  suppressMissing [\n    \"dist/\"\n  ]\n}\n");
    assert(loadGitignoreSuppressions(dir) == ["dist/"]);

    // Adding writes valid KDL 2 .devcentr.kdl without brackets
    addGitignoreSuppression(dir, "*.log");
    auto kdlText = readText(buildPath(dir, ".devcentr.kdl"));
    assert(!kdlText.canFind("["));
    assert(loadGitignoreSuppressions(dir) == ["dist/", "*.log"]);
    auto parsed = parseKdl(kdlText, KdlVersion.v2);
    assert(parsed.node("gitignore") !is null);
}
