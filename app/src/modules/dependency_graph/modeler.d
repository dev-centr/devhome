/**
 * Dependency Modeler — builds intra-project and external/cross-repo dependency
 * graphs spanning local checkouts under `CODE_ROOT`, owned/remote git pins,
 * Antora playbooks & content sources, compose packs (such as `facto-stack`),
 * and DUB / npm (pnpm) / Cargo manifests & lockfiles.
 *
 * Preserves edge depth classification (`direct` vs `transitive`) and dependency
 * kind, attaches upstream deprecation records from `.deprecations.kdl` /
 * `.devcentr.kdl`, and serializes a cache cleanly to disk.
 */
module modules.dependency_graph.modeler;

import modules.dependency_graph.deprecations : DeprecationEntry, loadRepoDeprecations, utcNowIso;
import modules.repo_tools.repo_browser : RepoNode, scanCodeRoot;
import std.algorithm : canFind, endsWith, startsWith;
import std.array : split;
import std.file : exists, isDir, mkdirRecurse, readText, write;
import std.json;
import std.path : baseName, buildNormalizedPath, buildPath, dirName;
import std.string : indexOf, lastIndexOf, splitLines, strip, toLower;

/// Distinguishes direct manifest edges from transitive / lockfile / pack-member edges.
enum EdgeDepthKind : ubyte
{
    direct,
    transitive,
}

/// Wire name for `EdgeDepthKind`.
string edgeDepthKindName(EdgeDepthKind k) @safe pure nothrow
{
    return k == EdgeDepthKind.direct ? "direct" : "transitive";
}

/// Dependency mechanism / source category.
enum DepKind : ubyte
{
    registry,
    gitPin,
    path,
    antora,
    pack,
    workspace,
}

/// Wire name for `DepKind`.
string depKindName(DepKind k) @safe pure nothrow
{
    final switch (k)
    {
    case DepKind.registry: return "registry";
    case DepKind.gitPin: return "git-pin";
    case DepKind.path: return "path";
    case DepKind.antora: return "antora";
    case DepKind.pack: return "pack";
    case DepKind.workspace: return "workspace";
    }
}

/// Entity represented by a node in the dependency graph.
enum NodeKind : ubyte
{
    localRepo,
    remoteRepo,
    registryPackage,
    composePack,
    antoraSite,
    external,
}

/// Wire name for `NodeKind`.
string nodeKindName(NodeKind k) @safe pure nothrow
{
    final switch (k)
    {
    case NodeKind.localRepo: return "local-repo";
    case NodeKind.remoteRepo: return "remote-repo";
    case NodeKind.registryPackage: return "registry-package";
    case NodeKind.composePack: return "compose-pack";
    case NodeKind.antoraSite: return "antora-site";
    case NodeKind.external: return "external";
    }
}

/// One node in the dependency graph.
struct GraphNode
{
    string id;
    string name;
    string owner;
    string ecosystem; /// `dub`, `npm`, `cargo`, `antora`, `git`, `pack`, `local`
    NodeKind kind = NodeKind.external;
    string localPath;
    string repoUrl;
    string currentVersion;
    string latestVersion;
    string latestBreakingVersion;
    bool isOwned;
    bool isComposePack;
    bool hasRecordedFailure;
    string failureDetail;
    DeprecationEntry[] deprecations;
}

/// One directed edge (`fromId` depends on / consumes `toId`).
struct GraphEdge
{
    string fromId;
    string toId;
    string targetLabel; /// Manifest key (e.g. `kdl`, `@antora-supplemental/facto-stack`).
    string pinnedSpec; /// Raw spec (e.g. `~>0.2.0`, `github:org/repo#v0.1.0`, `HEAD`).
    string resolvedVersion; /// Version resolved via lockfile or git tag.
    string sourceFile; /// Relative manifest filename (e.g. `dub.sdl`, `package.json`).
    DepKind kind = DepKind.registry;
    EdgeDepthKind depthKind = EdgeDepthKind.direct;
    bool isRollingRef; /// True for `#main`, `#master`, `HEAD`, `latest`, `*`.
    bool missingRef; /// True when path target is missing or ref resolution failed.
    bool isDevDependency;
    bool isIntraProject; /// True for module/subpackage edges within a repo.
}

/// Complete aggregated dependency graph.
struct DependencyGraph
{
    string codeRoot;
    string generatedAt;
    GraphNode[] nodes;
    GraphEdge[] edges;

    /// Find index of node `id`, or `size_t.max` when absent.
    size_t findNodeIndex(string id) const @safe pure nothrow
    {
        foreach (i, ref n; nodes)
            if (n.id == id)
                return i;
        return size_t.max;
    }

    /// Return pointer to node `id`, or `null` if not found.
    inout(GraphNode)* findNode(string id) inout @trusted pure nothrow
    {
        foreach (ref n; nodes)
            if (n.id == id)
                return &n;
        return null;
    }

    /// Insert `node` if absent, or enrich non-empty fields on the existing node.
    void upsertNode(GraphNode node) @safe
    {
        auto idx = findNodeIndex(node.id);
        if (idx == size_t.max)
        {
            nodes ~= node;
            return;
        }
        ref cur = nodes[idx];
        if (!cur.name.length && node.name.length)
            cur.name = node.name;
        if (!cur.owner.length && node.owner.length)
            cur.owner = node.owner;
        if (!cur.ecosystem.length && node.ecosystem.length)
            cur.ecosystem = node.ecosystem;
        if (node.kind == NodeKind.localRepo || (cur.kind == NodeKind.external && node.kind != NodeKind.external))
            cur.kind = node.kind;
        if (!cur.localPath.length && node.localPath.length)
            cur.localPath = node.localPath;
        if (!cur.repoUrl.length && node.repoUrl.length)
            cur.repoUrl = node.repoUrl;
        if (!cur.currentVersion.length && node.currentVersion.length)
            cur.currentVersion = node.currentVersion;
        if (!cur.latestVersion.length && node.latestVersion.length)
            cur.latestVersion = node.latestVersion;
        if (!cur.latestBreakingVersion.length && node.latestBreakingVersion.length)
            cur.latestBreakingVersion = node.latestBreakingVersion;
        if (node.isOwned)
            cur.isOwned = true;
        if (node.isComposePack)
            cur.isComposePack = true;
        if (node.hasRecordedFailure)
        {
            cur.hasRecordedFailure = true;
            if (node.failureDetail.length)
                cur.failureDetail = node.failureDetail;
        }
        if (node.deprecations.length)
            cur.deprecations ~= node.deprecations;
    }

    /// Append an edge, skipping exact duplicates.
    void addEdge(GraphEdge e) @safe
    {
        foreach (ref existing; edges)
        {
            if (existing.fromId == e.fromId && existing.toId == e.toId
                && existing.sourceFile == e.sourceFile && existing.kind == e.kind
                && existing.depthKind == e.depthKind)
            {
                if (!existing.resolvedVersion.length && e.resolvedVersion.length)
                    existing.resolvedVersion = e.resolvedVersion;
                if (!existing.pinnedSpec.length && e.pinnedSpec.length)
                    existing.pinnedSpec = e.pinnedSpec;
                if (e.missingRef)
                    existing.missingRef = true;
                return;
            }
        }
        edges ~= e;
    }

    /// Return only intra-project edges originating from `repoId`.
    GraphEdge[] intraProjectEdges(string repoId) const @safe
    {
        GraphEdge[] res;
        foreach (ref e; edges)
            if (e.isIntraProject && e.fromId == repoId)
                res ~= e;
        return res;
    }

    /// Return a deep copy of this graph (nodes, deprecation lists, and edges).
    DependencyGraph clone() const @safe
    {
        DependencyGraph copy;
        copy.codeRoot = codeRoot;
        copy.generatedAt = generatedAt;
        copy.nodes.reserve(nodes.length);
        foreach (ref n; nodes)
        {
            GraphNode gn;
            gn.id = n.id;
            gn.name = n.name;
            gn.owner = n.owner;
            gn.ecosystem = n.ecosystem;
            gn.kind = n.kind;
            gn.localPath = n.localPath;
            gn.repoUrl = n.repoUrl;
            gn.currentVersion = n.currentVersion;
            gn.latestVersion = n.latestVersion;
            gn.latestBreakingVersion = n.latestBreakingVersion;
            gn.isOwned = n.isOwned;
            gn.isComposePack = n.isComposePack;
            gn.hasRecordedFailure = n.hasRecordedFailure;
            gn.failureDetail = n.failureDetail;
            gn.deprecations = n.deprecations.dup;
            copy.nodes ~= gn;
        }
        copy.edges = edges.dup;
        return copy;
    }

    /// Return only external / cross-repo edges.
    GraphEdge[] externalEdges() const @safe
    {
        GraphEdge[] res;
        foreach (ref e; edges)
            if (!e.isIntraProject)
                res ~= e;
        return res;
    }
}

/// Parsed representation of a git pin or repository URL.
struct ParsedGitPin
{
    bool valid;
    string host;
    string owner;
    string repo;
    string gitRef;
    string subPath;
    bool isRollingRef;
    string canonicalUrl;
}

/// True when `name` refers to a rolling/branch reference rather than an immutable version tag.
bool isRollingGitRef(string refStr) @safe pure
{
    auto r = refStr.strip().toLower();
    return r.length == 0 || r == "head" || r == "main" || r == "master"
        || r == "develop" || r == "latest" || r == "nightly" || r == "*";
}

/// True when a package name matches known DevCentr/Antora compose packs (e.g. `facto-stack`).
bool isComposePackName(string name) @safe pure
{
    auto n = name.strip().toLower();
    return n.canFind("facto-stack") || n.endsWith("-stack") || n.canFind("/facto-stack");
}

/// Parse git pin forms:
/// - `github:org/repo#vX.Y.Z`
/// - `github:org/repo#tag&path:packages/sub`
/// - `git+https://github.com/org/repo.git#ref`
/// - `https://github.com/org/repo.git`
ParsedGitPin parseGitPinSpec(string raw) @safe pure
{
    ParsedGitPin p;
    auto s = raw.strip();
    if (!s.length)
        return p;

    string hostPart;
    string rest;
    if (s.startsWith("github:"))
    {
        hostPart = "github.com";
        rest = s[7 .. $];
    }
    else if (s.startsWith("gitlab:"))
    {
        hostPart = "gitlab.com";
        rest = s[7 .. $];
    }
    else if (s.startsWith("git+https://"))
    {
        rest = s[12 .. $];
        auto slash = rest.indexOf('/');
        if (slash <= 0)
            return p;
        hostPart = rest[0 .. slash];
        rest = rest[slash + 1 .. $];
    }
    else if (s.startsWith("https://") || s.startsWith("http://"))
    {
        auto schemeEnd = s.indexOf("://");
        rest = s[schemeEnd + 3 .. $];
        auto slash = rest.indexOf('/');
        if (slash <= 0)
            return p;
        hostPart = rest[0 .. slash];
        rest = rest[slash + 1 .. $];
    }
    else
        return p;

    // Split optional `#ref&path:sub` fragment.
    auto hash = rest.indexOf('#');
    string pathPart = hash >= 0 ? rest[0 .. hash] : rest;
    string fragPart = hash >= 0 ? rest[hash + 1 .. $] : "";

    if (fragPart.length)
    {
        auto amp = fragPart.indexOf('&');
        if (amp >= 0)
        {
            p.gitRef = fragPart[0 .. amp].strip();
            auto tail = fragPart[amp + 1 .. $].strip();
            if (tail.startsWith("path:"))
                p.subPath = tail[5 .. $].strip();
        }
        else
            p.gitRef = fragPart.strip();
    }

    if (pathPart.endsWith("/"))
        pathPart = pathPart[0 .. $ - 1];
    auto segs = pathPart.split('/');
    if (segs.length < 2)
        return p;
    p.host = hostPart.toLower();
    p.owner = segs[0].strip();
    string repoName = segs[1].strip();
    if (repoName.endsWith(".git"))
        repoName = repoName[0 .. $ - 4];
    p.repo = repoName;
    if (!p.owner.length || !p.repo.length)
        return p;

    p.isRollingRef = isRollingGitRef(p.gitRef);
    p.canonicalUrl = "https://" ~ p.host ~ "/" ~ p.owner ~ "/" ~ p.repo;
    p.valid = true;
    return p;
}

/// Extracted dependency descriptor from a single manifest parser pass.
struct ParsedDep
{
    string name;
    string spec;
    string resolvedVersion;
    string repository;
    string localPath;
    DepKind kind = DepKind.registry;
    EdgeDepthKind depthKind = EdgeDepthKind.direct;
    bool isDev;
    bool isRolling;
    bool isIntraProject;
    string parentPackage; /// For lockfile transitive edges (`parent -> name`).
}

/// Result of parsing a single manifest or playbook file.
struct ParsedManifest
{
    string name;
    string versionStr;
    string ecosystem;
    string sourceFile;
    bool isComposePack;
    string[] subPackages;
    ParsedDep[] deps;
}

private string jStrVal(const ref JSONValue obj, string key, string fallback = "") @trusted
{
    if (obj.type != JSONType.object)
        return fallback;
    if (auto p = key in obj)
        if (p.type == JSONType.string)
            return p.str;
    return fallback;
}

private string unquote(string s) @safe pure
{
    auto t = s.strip();
    if (t.length >= 2 && ((t[0] == '"' && t[$ - 1] == '"') || (t[0] == '\'' && t[$ - 1] == '\'')))
        return t[1 .. $ - 1];
    return t;
}

/// Parse a `dub.json` manifest string.
ParsedManifest parseDubJson(string jsonText, string sourceFile = "dub.json") @trusted
{
    ParsedManifest m;
    m.ecosystem = "dub";
    m.sourceFile = sourceFile;
    JSONValue root;
    try
        root = parseJSON(jsonText);
    catch (Exception)
        return m;
    if (root.type != JSONType.object)
        return m;

    m.name = jStrVal(root, "name");
    m.versionStr = jStrVal(root, "version");

    void readDepMap(string field, bool isDev)
    {
        auto p = field in root;
        if (p is null || p.type != JSONType.object)
            return;
        foreach (string depName, JSONValue v; *p)
        {
            ParsedDep d;
            d.name = depName;
            d.isDev = isDev;
            if (v.type == JSONType.string)
            {
                d.spec = v.str;
                d.kind = DepKind.registry;
                d.isRolling = isRollingGitRef(d.spec);
            }
            else if (v.type == JSONType.object)
            {
                d.spec = jStrVal(v, "version");
                d.repository = jStrVal(v, "repository");
                d.localPath = jStrVal(v, "path");
                if (d.localPath.length)
                {
                    d.kind = DepKind.path;
                    if (!d.spec.length)
                        d.spec = "path:" ~ d.localPath;
                }
                else if (d.repository.length)
                {
                    d.kind = DepKind.gitPin;
                    auto pin = parseGitPinSpec(d.repository);
                    if (!d.spec.length && pin.valid)
                        d.spec = pin.gitRef;
                    d.isRolling = isRollingGitRef(d.spec);
                }
                else
                {
                    d.kind = DepKind.registry;
                    d.isRolling = isRollingGitRef(d.spec);
                }
            }
            m.deps ~= d;
        }
    }

    readDepMap("dependencies", false);
    readDepMap("optionalDependencies", true);

    if (auto sp = "subPackages" in root)
    {
        if (sp.type == JSONType.array)
        {
            foreach (item; sp.array)
            {
                if (item.type == JSONType.string)
                {
                    m.subPackages ~= item.str;
                    ParsedDep d;
                    d.name = baseName(item.str);
                    d.localPath = item.str;
                    d.spec = "path:" ~ item.str;
                    d.kind = DepKind.workspace;
                    d.isIntraProject = true;
                    m.deps ~= d;
                }
                else if (item.type == JSONType.object)
                {
                    auto subName = jStrVal(item, "name");
                    if (subName.length)
                    {
                        m.subPackages ~= subName;
                        ParsedDep d;
                        d.name = subName;
                        d.spec = "subpackage:" ~ subName;
                        d.kind = DepKind.workspace;
                        d.isIntraProject = true;
                        m.deps ~= d;
                    }
                }
            }
        }
    }
    return m;
}

private string extractSdlAttr(string line, string attr) @safe pure
{
    auto needle = attr ~ "=";
    auto idx = line.indexOf(needle);
    if (idx < 0)
        return "";
    auto rest = line[idx + needle.length .. $].strip();
    if (!rest.length)
        return "";
    if (rest[0] == '"')
    {
        auto endQ = rest[1 .. $].indexOf('"');
        if (endQ >= 0)
            return rest[1 .. 1 + endQ];
    }
    auto sp = rest.indexOf(' ');
    return sp >= 0 ? rest[0 .. sp] : rest;
}

private string extractFirstQuoted(string line) @safe pure
{
    auto q1 = line.indexOf('"');
    if (q1 < 0)
        return "";
    auto q2 = line[q1 + 1 .. $].indexOf('"');
    if (q2 < 0)
        return "";
    return line[q1 + 1 .. q1 + 1 + q2];
}

/// Parse a `dub.sdl` manifest string cleanly without requiring `sdlang-d`.
ParsedManifest parseDubSdl(string sdlText, string sourceFile = "dub.sdl") @safe pure
{
    ParsedManifest m;
    m.ecosystem = "dub";
    m.sourceFile = sourceFile;

    foreach (rawLine; sdlText.splitLines())
    {
        auto line = rawLine.strip();
        if (!line.length || line.startsWith("//") || line.startsWith("#"))
            continue;
        if (line.startsWith("name "))
            m.name = extractFirstQuoted(line[5 .. $]);
        else if (line.startsWith("version ") && !m.versionStr.length)
            m.versionStr = extractFirstQuoted(line[8 .. $]);
        else if (line.startsWith("dependency "))
        {
            auto depName = extractFirstQuoted(line[11 .. $]);
            if (!depName.length)
                continue;
            ParsedDep d;
            d.name = depName;
            d.spec = extractSdlAttr(line, "version");
            d.localPath = extractSdlAttr(line, "path");
            d.repository = extractSdlAttr(line, "repository");
            if (d.localPath.length)
            {
                d.kind = DepKind.path;
                if (!d.spec.length)
                    d.spec = "path:" ~ d.localPath;
            }
            else if (d.repository.length)
            {
                d.kind = DepKind.gitPin;
                d.isRolling = isRollingGitRef(d.spec);
            }
            else
            {
                d.kind = DepKind.registry;
                d.isRolling = isRollingGitRef(d.spec);
            }
            m.deps ~= d;
        }
        else if (line.startsWith("subPackage "))
        {
            auto sub = extractFirstQuoted(line[11 .. $]);
            if (sub.length)
            {
                m.subPackages ~= sub;
                ParsedDep d;
                d.name = baseName(sub);
                d.localPath = sub;
                d.spec = "path:" ~ sub;
                d.kind = DepKind.workspace;
                d.isIntraProject = true;
                m.deps ~= d;
            }
        }
    }
    return m;
}

/// Parse `dub.selections.json` returning resolved package versions by package name.
string[string] parseDubSelectionsJson(string jsonText) @trusted
{
    string[string] resolved;
    JSONValue root;
    try
        root = parseJSON(jsonText);
    catch (Exception)
        return resolved;
    if (root.type != JSONType.object)
        return resolved;
    auto vp = "versions" in root;
    if (vp is null || vp.type != JSONType.object)
        return resolved;
    foreach (string pkg, JSONValue v; *vp)
    {
        if (v.type == JSONType.string)
            resolved[pkg] = v.str;
        else if (v.type == JSONType.object)
        {
            auto ver = jStrVal(v, "version");
            if (ver.length)
                resolved[pkg] = ver;
        }
    }
    return resolved;
}

/// Parse an npm/pnpm `package.json` manifest string.
ParsedManifest parsePackageJson(string jsonText, string sourceFile = "package.json") @trusted
{
    ParsedManifest m;
    m.ecosystem = "npm";
    m.sourceFile = sourceFile;
    JSONValue root;
    try
        root = parseJSON(jsonText);
    catch (Exception)
        return m;
    if (root.type != JSONType.object)
        return m;

    m.name = jStrVal(root, "name");
    m.versionStr = jStrVal(root, "version");
    m.isComposePack = isComposePackName(m.name);

    void readMap(string key, bool isDev)
    {
        auto p = key in root;
        if (p is null || p.type != JSONType.object)
            return;
        foreach (string depName, JSONValue v; *p)
        {
            if (v.type != JSONType.string)
                continue;
            ParsedDep d;
            d.name = depName;
            d.spec = v.str;
            d.isDev = isDev;
            if (d.spec.startsWith("github:") || d.spec.startsWith("gitlab:") || d.spec.startsWith("git+"))
            {
                auto pin = parseGitPinSpec(d.spec);
                d.kind = isComposePackName(depName) ? DepKind.pack : DepKind.gitPin;
                d.repository = pin.valid ? pin.canonicalUrl : d.spec;
                d.resolvedVersion = pin.gitRef;
                d.isRolling = pin.isRollingRef;
            }
            else if (d.spec.startsWith("file:") || d.spec.startsWith("link:"))
            {
                d.kind = DepKind.path;
                d.localPath = d.spec[5 .. $];
            }
            else if (d.spec.startsWith("workspace:"))
            {
                d.kind = DepKind.workspace;
            }
            else if (isComposePackName(depName))
            {
                d.kind = DepKind.pack;
                d.isRolling = isRollingGitRef(d.spec);
            }
            else
            {
                d.kind = DepKind.registry;
                d.isRolling = isRollingGitRef(d.spec);
            }
            m.deps ~= d;
        }
    }

    readMap("dependencies", false);
    readMap("devDependencies", true);
    readMap("peerDependencies", false);
    readMap("optionalDependencies", true);
    return m;
}

/// Extract resolved direct versions and transitive edges from `pnpm-lock.yaml`.
struct PnpmLockInfo
{
    string[string] directVersions;
    ParsedDep[] transitiveDeps;
}

private string parsePnpmPkgNameVersion(string rawKey, out string ver) @safe pure
{
    auto k = unquote(rawKey.strip());
    if (k.endsWith(":"))
        k = k[0 .. $ - 1];
    k = unquote(k.strip());
    if (k.startsWith("/"))
        k = k[1 .. $];
    // Strip peer suffix `(foo@1.0.0)`
    auto paren = k.indexOf('(');
    if (paren >= 0)
        k = k[0 .. paren];
    auto at = k.lastIndexOf('@');
    if (at > 0)
    {
        ver = k[at + 1 .. $].strip();
        return k[0 .. at].strip();
    }
    ver = "";
    return k;
}

/// Parse `pnpm-lock.yaml` (v6/v9 layout) without external YAML dependencies.
PnpmLockInfo parsePnpmLockYaml(string yamlText) @safe pure
{
    PnpmLockInfo info;
    string section; // "importers", "packages", "snapshots"
    bool inDeps;
    string curDepKey;
    string curPkgName;

    foreach (rawLine; yamlText.splitLines())
    {
        if (!rawLine.strip().length || rawLine.strip().startsWith("#"))
            continue;
        size_t indent = 0;
        while (indent < rawLine.length && rawLine[indent] == ' ')
            indent++;
        auto line = rawLine[indent .. $].strip();

        if (indent == 0 && line.endsWith(":"))
        {
            section = line[0 .. $ - 1];
            inDeps = false;
            curDepKey = "";
            curPkgName = "";
            continue;
        }

        if (section == "importers")
        {
            if (indent == 4 && (line == "dependencies:" || line == "devDependencies:" || line == "optionalDependencies:"))
            {
                inDeps = true;
                curDepKey = "";
                continue;
            }
            if (inDeps && indent == 6 && line.endsWith(":"))
            {
                curDepKey = unquote(line[0 .. $ - 1]);
                continue;
            }
            if (inDeps && indent == 8 && curDepKey.length && line.startsWith("version:"))
            {
                auto ver = unquote(line[8 .. $]);
                auto paren = ver.indexOf('(');
                if (paren >= 0)
                    ver = ver[0 .. paren];
                info.directVersions[curDepKey] = ver;
            }
        }
        else if (section == "packages" || section == "snapshots")
        {
            if (indent == 2 && line.endsWith(":"))
            {
                string pkgVer;
                curPkgName = parsePnpmPkgNameVersion(line, pkgVer);
                inDeps = false;
                continue;
            }
            if (indent == 4 && (line == "dependencies:" || line == "optionalDependencies:"))
            {
                inDeps = true;
                continue;
            }
            if (inDeps && indent == 4 && !line.endsWith(":"))
            {
                inDeps = false;
                continue;
            }
            if (inDeps && indent == 6 && curPkgName.length)
            {
                auto colon = line.indexOf(':');
                if (colon > 0)
                {
                    auto childName = unquote(line[0 .. colon]);
                    auto childSpec = unquote(line[colon + 1 .. $]);
                    auto paren = childSpec.indexOf('(');
                    if (paren >= 0)
                        childSpec = childSpec[0 .. paren];
                    if (childName.length && childName != curPkgName)
                    {
                        ParsedDep td;
                        td.parentPackage = curPkgName;
                        td.name = childName;
                        td.spec = childSpec;
                        td.resolvedVersion = childSpec;
                        td.kind = isComposePackName(childName) ? DepKind.pack : DepKind.registry;
                        td.depthKind = EdgeDepthKind.transitive;
                        info.transitiveDeps ~= td;
                    }
                }
            }
        }
    }
    return info;
}

private string extractTomlInlineField(string table, string field) @safe pure
{
    auto idx = table.indexOf(field);
    while (idx >= 0)
    {
        auto after = table[idx + field.length .. $].strip();
        if (after.startsWith("="))
            return unquote(after[1 .. $].split(',')[0].split('}')[0]);
        auto nextIdx = table[idx + field.length .. $].indexOf(field);
        if (nextIdx < 0)
            break;
        idx = idx + field.length + nextIdx;
    }
    return "";
}

/// Parse a `Cargo.toml` manifest string.
ParsedManifest parseCargoToml(string tomlText, string sourceFile = "Cargo.toml") @safe pure
{
    ParsedManifest m;
    m.ecosystem = "cargo";
    m.sourceFile = sourceFile;

    string section;
    foreach (rawLine; tomlText.splitLines())
    {
        auto line = rawLine.strip();
        if (!line.length || line.startsWith("#"))
            continue;
        auto hashIdx = line.indexOf(" #");
        if (hashIdx >= 0)
            line = line[0 .. hashIdx].strip();

        if (line.startsWith("[") && line.endsWith("]"))
        {
            section = line[1 .. $ - 1].strip().toLower();
            continue;
        }
        auto eq = line.indexOf('=');
        if (eq <= 0)
            continue;
        auto key = unquote(line[0 .. eq]);
        auto val = line[eq + 1 .. $].strip();

        if (section == "package")
        {
            if (key == "name")
                m.name = unquote(val);
            else if (key == "version")
                m.versionStr = unquote(val);
        }
        else if (section == "dependencies" || section == "dev-dependencies"
            || section == "build-dependencies" || section == "workspace.dependencies")
        {
            ParsedDep d;
            d.name = key;
            d.isDev = (section == "dev-dependencies" || section == "build-dependencies");
            if (val.startsWith("{"))
            {
                d.spec = extractTomlInlineField(val, "version");
                d.localPath = extractTomlInlineField(val, "path");
                d.repository = extractTomlInlineField(val, "git");
                auto tag = extractTomlInlineField(val, "tag");
                auto branch = extractTomlInlineField(val, "branch");
                if (d.localPath.length)
                {
                    d.kind = DepKind.path;
                    if (!d.spec.length)
                        d.spec = "path:" ~ d.localPath;
                }
                else if (d.repository.length)
                {
                    d.kind = DepKind.gitPin;
                    d.resolvedVersion = tag.length ? tag : branch;
                    if (!d.spec.length)
                        d.spec = d.resolvedVersion;
                    d.isRolling = tag.length == 0;
                }
                else
                {
                    d.kind = DepKind.registry;
                    d.isRolling = isRollingGitRef(d.spec);
                }
            }
            else
            {
                d.spec = unquote(val);
                d.kind = DepKind.registry;
                d.isRolling = isRollingGitRef(d.spec);
            }
            m.deps ~= d;
        }
    }
    return m;
}

/// Parse an `antora-playbook.yml` file extracting `antora.extensions` and `content.sources`.
ParsedManifest parseAntoraPlaybookYaml(string yamlText, string sourceFile = "antora-playbook.yml") @safe pure
{
    ParsedManifest m;
    m.ecosystem = "antora";
    m.sourceFile = sourceFile;

    string section; // "site", "antora", "content", "ui"
    string subSection; // "extensions", "sources"
    ParsedDep pendingSource;
    bool hasPendingSource = false;

    void flushSource()
    {
        if (hasPendingSource && pendingSource.name.length)
        {
            if (pendingSource.name != ".")
                m.deps ~= pendingSource;
        }
        pendingSource = ParsedDep.init;
        hasPendingSource = false;
    }

    foreach (rawLine; yamlText.splitLines())
    {
        auto stripped = rawLine.strip();
        if (!stripped.length || stripped.startsWith("#"))
            continue;
        size_t indent = 0;
        while (indent < rawLine.length && rawLine[indent] == ' ')
            indent++;

        if (indent == 0 && stripped.endsWith(":"))
        {
            flushSource();
            section = stripped[0 .. $ - 1].toLower();
            subSection = "";
            continue;
        }

        if (section == "site" && stripped.startsWith("title:"))
            m.name = unquote(stripped[6 .. $]);
        else if (section == "antora")
        {
            if (stripped == "extensions:")
            {
                subSection = "extensions";
                continue;
            }
            if (subSection == "extensions" && stripped.startsWith("-"))
            {
                auto item = stripped[1 .. $].strip();
                string extName;
                if (item.startsWith("require:"))
                    extName = unquote(item[8 .. $]);
                else
                    extName = unquote(item);
                if (!extName.length || extName.startsWith("./"))
                    continue;
                ParsedDep d;
                d.name = extName;
                d.spec = "playbook-ext";
                d.kind = isComposePackName(extName) ? DepKind.pack : DepKind.antora;
                d.isRolling = false;
                m.deps ~= d;
            }
        }
        else if (section == "content")
        {
            if (stripped == "sources:")
            {
                subSection = "sources";
                continue;
            }
            if (subSection == "sources")
            {
                if (stripped.startsWith("- url:"))
                {
                    flushSource();
                    auto url = unquote(stripped[6 .. $]);
                    pendingSource.name = url;
                    pendingSource.repository = url;
                    pendingSource.kind = DepKind.antora;
                    pendingSource.spec = "HEAD";
                    pendingSource.isRolling = true;
                    hasPendingSource = true;
                }
                else if (hasPendingSource && stripped.startsWith("branches:"))
                {
                    auto br = unquote(stripped[9 .. $]).strip();
                    if (br.startsWith("[") && br.endsWith("]"))
                        br = unquote(br[1 .. $ - 1].split(',')[0]);
                    if (br.length)
                    {
                        pendingSource.spec = br;
                        pendingSource.isRolling = isRollingGitRef(br);
                    }
                }
                else if (hasPendingSource && stripped.startsWith("tags:"))
                {
                    auto tg = unquote(stripped[5 .. $]).strip();
                    if (tg.startsWith("[") && tg.endsWith("]"))
                        tg = unquote(tg[1 .. $ - 1].split(',')[0]);
                    if (tg.length)
                    {
                        pendingSource.spec = tg;
                        pendingSource.resolvedVersion = tg;
                        pendingSource.isRolling = false;
                    }
                }
            }
        }
    }
    flushSource();
    return m;
}

private string canonicalPkgNodeId(string ecosystem, string depName) @safe pure
{
    if (isComposePackName(depName))
        return "pack:" ~ depName.strip().toLower();
    return "pkg:" ~ ecosystem ~ ":" ~ depName.strip().toLower();
}

private string canonicalRepoNodeId(string host, string owner, string repo) @safe pure
{
    return "repo:" ~ host.toLower() ~ "/" ~ owner.toLower() ~ "/" ~ repo.toLower();
}

private void ingestManifestIntoGraph(ref DependencyGraph graph, string ownerNodeId, string baseDir,
    const ref ParsedManifest m, string[string] dubResolved, const ref PnpmLockInfo pnpmLock,
    ref string[string] pkgToRepoId, string[] localRepoPathsLower)
{
    // Record package name -> owning repo mapping so sibling repos cross-link.
    if (m.name.length)
    {
        pkgToRepoId[m.ecosystem ~ ":" ~ m.name.toLower()] = ownerNodeId;
        pkgToRepoId[m.name.toLower()] = ownerNodeId;
    }

    if (auto owner = graph.findNode(ownerNodeId))
    {
        if (!owner.currentVersion.length && m.versionStr.length)
            owner.currentVersion = m.versionStr;
        if (m.isComposePack)
            owner.isComposePack = true;
    }

    foreach (ref d; m.deps)
    {
        string targetId;
        NodeKind targetKind = NodeKind.registryPackage;
        string targetOwner;
        string targetRepoUrl = d.repository;
        string targetLocalPath;
        bool missingRef = false;
        string resolved = d.resolvedVersion;

        if (m.ecosystem == "dub")
        {
            if (auto rv = d.name in dubResolved)
                resolved = *rv;
        }
        else if (m.ecosystem == "npm")
        {
            if (auto rv = d.name in pnpmLock.directVersions)
                resolved = *rv;
        }

        if (d.isIntraProject)
        {
            targetId = ownerNodeId ~ "::" ~ d.name.toLower();
            targetKind = NodeKind.localRepo;
            if (d.localPath.length)
            {
                auto absSub = buildNormalizedPath(buildPath(baseDir, d.localPath));
                targetLocalPath = absSub;
                missingRef = !exists(absSub);
            }
        }
        else if (d.kind == DepKind.path && d.localPath.length)
        {
            auto absPath = buildNormalizedPath(buildPath(baseDir, d.localPath));
            targetLocalPath = absPath;
            missingRef = !exists(absPath);
            // Match against known local repo id if pointing into a sibling repo.
            string matchedRepoId;
            auto absLow = absPath.toLower();
            foreach (idx, rp; localRepoPathsLower)
            {
                if (absLow == rp)
                {
                    matchedRepoId = graph.nodes[idx].id;
                    break;
                }
            }
            targetId = matchedRepoId.length ? matchedRepoId : ("local:" ~ baseName(absPath).toLower());
            targetKind = NodeKind.localRepo;
        }
        else if (d.kind == DepKind.gitPin || d.kind == DepKind.antora || d.kind == DepKind.pack)
        {
            auto pin = parseGitPinSpec(d.repository.length ? d.repository : d.spec);
            if (pin.valid)
            {
                targetId = canonicalRepoNodeId(pin.host, pin.owner, pin.repo);
                targetOwner = pin.owner;
                targetRepoUrl = pin.canonicalUrl;
                targetKind = isComposePackName(d.name) || isComposePackName(pin.repo)
                    ? NodeKind.composePack : NodeKind.remoteRepo;
                if (!resolved.length && pin.gitRef.length)
                    resolved = pin.gitRef;
            }
            else if (auto mapped = d.name.toLower() in pkgToRepoId)
            {
                targetId = *mapped;
                targetKind = isComposePackName(d.name) ? NodeKind.composePack : NodeKind.localRepo;
            }
            else
            {
                targetId = canonicalPkgNodeId(m.ecosystem, d.name);
                targetKind = isComposePackName(d.name) ? NodeKind.composePack : NodeKind.registryPackage;
            }
        }
        else
        {
            targetId = canonicalPkgNodeId(m.ecosystem, d.name);
            targetKind = isComposePackName(d.name) ? NodeKind.composePack : NodeKind.registryPackage;
        }

        GraphNode tn;
        tn.id = targetId;
        tn.name = d.name;
        tn.owner = targetOwner;
        tn.ecosystem = m.ecosystem;
        tn.kind = targetKind;
        tn.repoUrl = targetRepoUrl;
        tn.localPath = targetLocalPath;
        tn.isComposePack = isComposePackName(d.name);
        tn.currentVersion = resolved.length ? resolved : "";
        graph.upsertNode(tn);

        GraphEdge e;
        e.fromId = ownerNodeId;
        e.toId = targetId;
        e.targetLabel = d.name;
        e.pinnedSpec = d.spec;
        e.resolvedVersion = resolved;
        e.sourceFile = m.sourceFile;
        e.kind = d.kind;
        e.depthKind = d.depthKind;
        e.isRollingRef = d.isRolling;
        e.missingRef = missingRef;
        e.isDevDependency = d.isDev;
        e.isIntraProject = d.isIntraProject;
        graph.addEdge(e);
    }

    // Add transitive lockfile edges for pnpm.
    foreach (ref td; pnpmLock.transitiveDeps)
    {
        auto fromId = canonicalPkgNodeId("npm", td.parentPackage);
        auto toId = canonicalPkgNodeId("npm", td.name);
        GraphNode fn;
        fn.id = fromId;
        fn.name = td.parentPackage;
        fn.ecosystem = "npm";
        fn.kind = isComposePackName(td.parentPackage) ? NodeKind.composePack : NodeKind.registryPackage;
        graph.upsertNode(fn);

        GraphNode tn;
        tn.id = toId;
        tn.name = td.name;
        tn.ecosystem = "npm";
        tn.kind = isComposePackName(td.name) ? NodeKind.composePack : NodeKind.registryPackage;
        tn.currentVersion = td.resolvedVersion;
        graph.upsertNode(tn);

        GraphEdge te;
        te.fromId = fromId;
        te.toId = toId;
        te.targetLabel = td.name;
        te.pinnedSpec = td.spec;
        te.resolvedVersion = td.resolvedVersion;
        te.sourceFile = "pnpm-lock.yaml";
        te.kind = td.kind;
        te.depthKind = EdgeDepthKind.transitive;
        graph.addEdge(te);
    }
}

/// Build an aggregated workspace dependency graph from repositories under `codeRoot`.
/// Safe against missing directories, unreadable manifests, and empty workspaces.
DependencyGraph buildWorkspaceDependencyGraph(string codeRoot, bool scanLockfiles = true,
    int maxRepos = 0)
{
    DependencyGraph graph;
    graph.codeRoot = codeRoot;
    graph.generatedAt = utcNowIso();

    RepoNode[] repos = scanCodeRoot(codeRoot);
    if (maxRepos > 0 && repos.length > cast(size_t) maxRepos)
        repos = repos[0 .. maxRepos];

    string[string] pkgToRepoId;
    string[] localRepoPathsLower;

    // Pass 1: register all discovered local repositories and load their deprecation ledgers.
    foreach (ref r; repos)
    {
        auto id = canonicalRepoNodeId(r.host, r.owner, r.name);
        GraphNode gn;
        gn.id = id;
        gn.name = r.owner ~ "/" ~ r.name;
        gn.owner = r.owner;
        gn.ecosystem = "local";
        gn.kind = isComposePackName(r.name) ? NodeKind.composePack : NodeKind.localRepo;
        gn.localPath = r.fullPath;
        gn.repoUrl = "https://" ~ r.host ~ "/" ~ r.owner ~ "/" ~ r.name;
        gn.isOwned = !r.isClone;
        gn.isComposePack = isComposePackName(r.name);
        gn.deprecations = loadRepoDeprecations(r.fullPath);
        graph.upsertNode(gn);
        localRepoPathsLower ~= buildNormalizedPath(r.fullPath).toLower();
        pkgToRepoId[r.name.toLower()] = id;
    }

    // Pass 2: parse manifests, lockfiles, and Antora playbooks (root and `app/` subdir).
    foreach (ref r; repos)
    {
        auto ownerId = canonicalRepoNodeId(r.host, r.owner, r.name);
        foreach (sub; ["", "app"])
        {
            auto dir = sub.length ? buildPath(r.fullPath, sub) : r.fullPath;
            if (!exists(dir) || !isDir(dir))
                continue;
            auto prefix = sub.length ? (sub ~ "/") : "";

            string[string] dubResolved;
            auto selPath = buildPath(dir, "dub.selections.json");
            if (scanLockfiles && exists(selPath))
            {
                try
                    dubResolved = parseDubSelectionsJson(readText(selPath));
                catch (Exception)
                {
                }
            }

            PnpmLockInfo pnpmLock;
            auto lockPath = buildPath(dir, "pnpm-lock.yaml");
            if (scanLockfiles && exists(lockPath))
            {
                try
                    pnpmLock = parsePnpmLockYaml(readText(lockPath));
                catch (Exception)
                {
                }
            }

            auto dubJsonPath = buildPath(dir, "dub.json");
            if (exists(dubJsonPath))
            {
                try
                {
                    auto m = parseDubJson(readText(dubJsonPath), prefix ~ "dub.json");
                    PnpmLockInfo emptyLock;
                    ingestManifestIntoGraph(graph, ownerId, dir, m, dubResolved, emptyLock, pkgToRepoId, localRepoPathsLower);
                }
                catch (Exception)
                {
                }
            }

            auto dubSdlPath = buildPath(dir, "dub.sdl");
            if (exists(dubSdlPath))
            {
                try
                {
                    auto m = parseDubSdl(readText(dubSdlPath), prefix ~ "dub.sdl");
                    PnpmLockInfo emptyLock;
                    ingestManifestIntoGraph(graph, ownerId, dir, m, dubResolved, emptyLock, pkgToRepoId, localRepoPathsLower);
                }
                catch (Exception)
                {
                }
            }

            auto pkgPath = buildPath(dir, "package.json");
            if (exists(pkgPath))
            {
                try
                {
                    auto m = parsePackageJson(readText(pkgPath), prefix ~ "package.json");
                    ingestManifestIntoGraph(graph, ownerId, dir, m, null, pnpmLock, pkgToRepoId, localRepoPathsLower);
                }
                catch (Exception)
                {
                }
            }

            auto cargoPath = buildPath(dir, "Cargo.toml");
            if (exists(cargoPath))
            {
                try
                {
                    auto m = parseCargoToml(readText(cargoPath), prefix ~ "Cargo.toml");
                    PnpmLockInfo emptyLock;
                    ingestManifestIntoGraph(graph, ownerId, dir, m, null, emptyLock, pkgToRepoId, localRepoPathsLower);
                }
                catch (Exception)
                {
                }
            }

            auto playbookPath = buildPath(dir, "antora-playbook.yml");
            if (exists(playbookPath))
            {
                try
                {
                    auto m = parseAntoraPlaybookYaml(readText(playbookPath), prefix ~ "antora-playbook.yml");
                    PnpmLockInfo emptyLock;
                    ingestManifestIntoGraph(graph, ownerId, dir, m, null, emptyLock, pkgToRepoId, localRepoPathsLower);
                    if (auto n = graph.findNode(ownerId))
                        if (n.kind == NodeKind.localRepo)
                            n.kind = NodeKind.antoraSite;
                }
                catch (Exception)
                {
                }
            }
        }
    }

    // Pass 3: cross-link registry/pack edges whose target matches a local repo package name,
    // and populate `latestVersion` for local repo targets that carry a version string.
    foreach (ref e; graph.edges)
    {
        if (e.isIntraProject)
            continue;
        auto targetNode = graph.findNode(e.toId);
        if (targetNode !is null && targetNode.kind != NodeKind.localRepo)
        {
            auto ecoKey = targetNode.ecosystem ~ ":" ~ e.targetLabel.toLower();
            if (auto repoId = ecoKey in pkgToRepoId)
            {
                e.toId = *repoId;
            }
            else if (auto repoId2 = e.targetLabel.toLower() in pkgToRepoId)
            {
                e.toId = *repoId2;
            }
        }
    }

    // Pass 4: mark latestVersion from owned local repos when a package matches a repo.
    string[string] latestByRepo;
    foreach (ref n; graph.nodes)
        if (n.currentVersion.length && n.kind == NodeKind.localRepo)
            latestByRepo[n.id] = n.currentVersion;
    foreach (ref n; graph.nodes)
    {
        if (!n.latestVersion.length)
            if (auto lv = n.id in latestByRepo)
                n.latestVersion = *lv;
    }

    return graph;
}

/// Default on-disk cache path for serialized dependency graphs.
string defaultGraphCachePath(string dataRoot) @safe pure
{
    return buildPath(dataRoot, "cache", "dependency-graph.json");
}

/// Serialize `DependencyGraph` to JSON on disk.
void saveGraphCache(const ref DependencyGraph graph, string cachePath) @trusted
{
    auto parent = dirName(cachePath);
    if (parent.length && !exists(parent))
        mkdirRecurse(parent);

    JSONValue root = JSONValue.emptyObject;
    root["schemaVersion"] = JSONValue(1);
    root["codeRoot"] = JSONValue(graph.codeRoot);
    root["generatedAt"] = JSONValue(graph.generatedAt);

    JSONValue[] nodeArr;
    foreach (ref n; graph.nodes)
    {
        JSONValue o = JSONValue.emptyObject;
        o["id"] = JSONValue(n.id);
        o["name"] = JSONValue(n.name);
        o["owner"] = JSONValue(n.owner);
        o["ecosystem"] = JSONValue(n.ecosystem);
        o["kind"] = JSONValue(cast(int) n.kind);
        o["localPath"] = JSONValue(n.localPath);
        o["repoUrl"] = JSONValue(n.repoUrl);
        o["currentVersion"] = JSONValue(n.currentVersion);
        o["latestVersion"] = JSONValue(n.latestVersion);
        o["latestBreakingVersion"] = JSONValue(n.latestBreakingVersion);
        o["isOwned"] = JSONValue(n.isOwned);
        o["isComposePack"] = JSONValue(n.isComposePack);
        o["hasRecordedFailure"] = JSONValue(n.hasRecordedFailure);
        o["failureDetail"] = JSONValue(n.failureDetail);
        nodeArr ~= o;
    }
    root["nodes"] = JSONValue(nodeArr);

    JSONValue[] edgeArr;
    foreach (ref e; graph.edges)
    {
        JSONValue o = JSONValue.emptyObject;
        o["fromId"] = JSONValue(e.fromId);
        o["toId"] = JSONValue(e.toId);
        o["targetLabel"] = JSONValue(e.targetLabel);
        o["pinnedSpec"] = JSONValue(e.pinnedSpec);
        o["resolvedVersion"] = JSONValue(e.resolvedVersion);
        o["sourceFile"] = JSONValue(e.sourceFile);
        o["kind"] = JSONValue(cast(int) e.kind);
        o["depthKind"] = JSONValue(cast(int) e.depthKind);
        o["isRollingRef"] = JSONValue(e.isRollingRef);
        o["missingRef"] = JSONValue(e.missingRef);
        o["isDevDependency"] = JSONValue(e.isDevDependency);
        o["isIntraProject"] = JSONValue(e.isIntraProject);
        edgeArr ~= o;
    }
    root["edges"] = JSONValue(edgeArr);

    write(cachePath, root.toPrettyString());
}

private bool jBoolVal(const ref JSONValue obj, string key, bool fallback = false) @trusted
{
    if (obj.type != JSONType.object)
        return fallback;
    if (auto p = key in obj)
    {
        if (p.type == JSONType.true_) return true;
        if (p.type == JSONType.false_) return false;
    }
    return fallback;
}

private int jIntVal(const ref JSONValue obj, string key, int fallback = 0) @trusted
{
    if (obj.type != JSONType.object)
        return fallback;
    if (auto p = key in obj)
    {
        if (p.type == JSONType.integer) return cast(int) p.integer;
        if (p.type == JSONType.uinteger) return cast(int) p.uinteger;
    }
    return fallback;
}

/// Load a previously serialized `DependencyGraph` cache from disk.
bool loadGraphCache(string cachePath, out DependencyGraph graph) @trusted
{
    if (!cachePath.length || !exists(cachePath))
        return false;
    try
    {
        auto root = parseJSON(readText(cachePath));
        if (root.type != JSONType.object)
            return false;
        graph.codeRoot = jStrVal(root, "codeRoot");
        graph.generatedAt = jStrVal(root, "generatedAt");

        if (auto np = "nodes" in root)
        {
            if (np.type == JSONType.array)
            {
                foreach (ref o; np.array)
                {
                    if (o.type != JSONType.object)
                        continue;
                    GraphNode n;
                    n.id = jStrVal(o, "id");
                    n.name = jStrVal(o, "name");
                    n.owner = jStrVal(o, "owner");
                    n.ecosystem = jStrVal(o, "ecosystem");
                    n.kind = cast(NodeKind) jIntVal(o, "kind", cast(int) NodeKind.external);
                    n.localPath = jStrVal(o, "localPath");
                    n.repoUrl = jStrVal(o, "repoUrl");
                    n.currentVersion = jStrVal(o, "currentVersion");
                    n.latestVersion = jStrVal(o, "latestVersion");
                    n.latestBreakingVersion = jStrVal(o, "latestBreakingVersion");
                    n.isOwned = jBoolVal(o, "isOwned");
                    n.isComposePack = jBoolVal(o, "isComposePack");
                    n.hasRecordedFailure = jBoolVal(o, "hasRecordedFailure");
                    n.failureDetail = jStrVal(o, "failureDetail");
                    if (n.localPath.length && exists(n.localPath))
                        n.deprecations = loadRepoDeprecations(n.localPath);
                    if (n.id.length)
                        graph.nodes ~= n;
                }
            }
        }
        if (auto ep = "edges" in root)
        {
            if (ep.type == JSONType.array)
            {
                foreach (ref o; ep.array)
                {
                    if (o.type != JSONType.object)
                        continue;
                    GraphEdge e;
                    e.fromId = jStrVal(o, "fromId");
                    e.toId = jStrVal(o, "toId");
                    e.targetLabel = jStrVal(o, "targetLabel");
                    e.pinnedSpec = jStrVal(o, "pinnedSpec");
                    e.resolvedVersion = jStrVal(o, "resolvedVersion");
                    e.sourceFile = jStrVal(o, "sourceFile");
                    e.kind = cast(DepKind) jIntVal(o, "kind", cast(int) DepKind.registry);
                    e.depthKind = cast(EdgeDepthKind) jIntVal(o, "depthKind", cast(int) EdgeDepthKind.direct);
                    e.isRollingRef = jBoolVal(o, "isRollingRef");
                    e.missingRef = jBoolVal(o, "missingRef");
                    e.isDevDependency = jBoolVal(o, "isDevDependency");
                    e.isIntraProject = jBoolVal(o, "isIntraProject");
                    if (e.fromId.length && e.toId.length)
                        graph.edges ~= e;
                }
            }
        }
        return true;
    }
    catch (Exception)
    {
        return false;
    }
}

unittest
{
    import std.file : rmdirRecurse, tempDir;
    import std.uuid : randomUUID;

    // 1. Git pin parsing (including subpath & rolling refs).
    auto p1 = parseGitPinSpec("github:antora-supplemental/nav-typology#v0.1.13");
    assert(p1.valid && p1.host == "github.com" && p1.owner == "antora-supplemental"
        && p1.repo == "nav-typology" && p1.gitRef == "v0.1.13" && !p1.isRollingRef);

    auto p2 = parseGitPinSpec("github:antora-supplemental/antora-diagram-engines#mermaid-client-v0.2.2&path:packages/mermaid-client");
    assert(p2.valid && p2.repo == "antora-diagram-engines" && p2.gitRef == "mermaid-client-v0.2.2"
        && p2.subPath == "packages/mermaid-client" && !p2.isRollingRef);

    auto p3 = parseGitPinSpec("github:org/repo#main");
    assert(p3.valid && p3.isRollingRef);

    // 2. DUB SDL + JSON + selections parsing.
    auto sdl = parseDubSdl(`
        name "harness-mcp"
        version "0.1.0"
        dependency "tgc" version="~>0.2.1"
        dependency "local-lib" path="../local-lib"
        dependency "pinned" repository="git+https://github.com/dev-centr/pinned.git" version="v0.3.0"
        subPackage "cli"
    `);
    assert(sdl.name == "harness-mcp" && sdl.versionStr == "0.1.0");
    assert(sdl.deps.length == 4);
    assert(sdl.deps[0].kind == DepKind.registry);
    assert(sdl.deps[1].kind == DepKind.path);
    assert(sdl.deps[2].kind == DepKind.gitPin);
    assert(sdl.deps[3].isIntraProject);

    auto dj = parseDubJson(`{"name":"demo","version":"1.2.3","dependencies":{"kdl":"~>0.2.0","sub":{"path":"sub"}},"subPackages":["sub"]}`);
    assert(dj.name == "demo" && dj.versionStr == "1.2.3" && dj.deps.length == 3);
    auto sel = parseDubSelectionsJson(`{"fileVersion":1,"versions":{"kdl":"0.2.1","dui":{"version":"0.8.9"}}}`);
    assert(sel["kdl"] == "0.2.1" && sel["dui"] == "0.8.9");

    // 3. npm/pnpm package.json + pnpm-lock.yaml parsing (direct + transitive).
    auto pj = parsePackageJson(`{
        "name": "@antora-supplemental/facto-stack",
        "version": "0.5.19",
        "dependencies": {
            "@antora-supplemental/nav-typology": "github:antora-supplemental/nav-typology#v0.1.13",
            "antora": "^3.1.14"
        },
        "devDependencies": {
            "http-server": "^14.1.1"
        }
    }`);
    assert(pj.isComposePack && pj.deps.length == 3);
    assert(pj.deps[0].kind == DepKind.gitPin && pj.deps[0].resolvedVersion == "v0.1.13");
    assert(pj.deps[2].isDev);

    auto lock = parsePnpmLockYaml("importers:\n  .:\n    dependencies:\n      antora:\n        version: 3.1.14\npackages:\n  antora@3.1.14:\n    dependencies:\n      asciidoctor: 2.2.6\n");
    assert(lock.directVersions["antora"] == "3.1.14");
    assert(lock.transitiveDeps.length == 1);
    assert(lock.transitiveDeps[0].parentPackage == "antora" && lock.transitiveDeps[0].name == "asciidoctor");
    assert(lock.transitiveDeps[0].depthKind == EdgeDepthKind.transitive);

    // 4. Cargo.toml parsing.
    auto cargo = parseCargoToml("[package]\nname = \"demo-rs\"\nversion = \"0.4.0\"\n\n[dependencies]\nserde = \"1.0\"\nlocal = { path = \"../local\" }\nupstream = { git = \"https://github.com/org/up.git\", tag = \"v0.2.0\" }\n");
    assert(cargo.name == "demo-rs" && cargo.deps.length == 3);
    assert(cargo.deps[1].kind == DepKind.path);
    assert(cargo.deps[2].kind == DepKind.gitPin && cargo.deps[2].resolvedVersion == "v0.2.0");

    // 5. Antora playbook parsing.
    auto pb = parseAntoraPlaybookYaml("site:\n  title: Dev-Centr Docs\nantora:\n  extensions:\n    - require: '@antora-supplemental/facto-stack'\ncontent:\n  sources:\n    - url: .\n      branches: HEAD\n    - url: https://github.com/dev-centr/devhome.git\n      branches: [HEAD]\n");
    assert(pb.name == "Dev-Centr Docs");
    assert(pb.deps.length == 2);
    assert(pb.deps[0].kind == DepKind.pack && pb.deps[0].name == "@antora-supplemental/facto-stack");
    assert(pb.deps[1].kind == DepKind.antora && pb.deps[1].isRolling);

    // 6. Cache serialization round-trip.
    auto dir = buildPath(tempDir, "devhome-modeler-cache-" ~ randomUUID().toString());
    mkdirRecurse(dir);
    scope (exit)
        rmdirRecurse(dir);
    DependencyGraph g;
    g.codeRoot = dir;
    g.generatedAt = "2026-12-30T04:00:00Z";
    g.upsertNode(GraphNode("repo:a", "org/a", "org", "dub", NodeKind.localRepo, "", "", "0.1.0", "0.2.0"));
    g.upsertNode(GraphNode("repo:b", "org/b", "org", "dub", NodeKind.localRepo, "", "", "0.1.0", "0.1.0"));
    GraphEdge e;
    e.fromId = "repo:a";
    e.toId = "repo:b";
    e.targetLabel = "b";
    e.pinnedSpec = "~>0.1.0";
    e.resolvedVersion = "0.1.0";
    e.sourceFile = "dub.sdl";
    e.kind = DepKind.registry;
    e.depthKind = EdgeDepthKind.direct;
    g.addEdge(e);

    auto cacheFile = defaultGraphCachePath(dir);
    saveGraphCache(g, cacheFile);
    DependencyGraph loaded;
    assert(loadGraphCache(cacheFile, loaded));
    assert(loaded.nodes.length == 2 && loaded.edges.length == 1);
    assert(loaded.edges[0].pinnedSpec == "~>0.1.0");
}
