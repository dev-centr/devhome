/**
 * Upstream deprecation ledger backed by `.deprecations.kdl` and `.devcentr.kdl`
 * `deprecations { ... }` blocks (KDL 2 via `modules.infra.kdl_util`).
 *
 * Lets build/lint hooks, harnesses, and agents register upstream deprecation
 * warnings without polluting local warning gates, and exposes lookup helpers so
 * the Dependency Status Graph can surface upstream debt badges on nodes.
 *
 * Editing `.devcentr.kdl` preserves all unrelated top-level nodes (such as
 * `gitignore`).
 */
module modules.dependency_graph.deprecations;

import modules.infra.kdl_util;
import std.algorithm : canFind, sort;
import std.datetime : Clock;
import std.file : exists, mkdirRecurse, readText, write;
import std.path : buildPath, dirName;
import std.string : indexOf, strip, toLower;

/// Lifecycle state for a recorded upstream deprecation warning.
enum DeprecationStatus : ubyte
{
    open,
    upstreamReported,
    resolved,
}

/// Wire string for `DeprecationStatus`.
string deprecationStatusWireName(DeprecationStatus s) @safe pure nothrow
{
    final switch (s)
    {
    case DeprecationStatus.open:
        return "open";
    case DeprecationStatus.upstreamReported:
        return "upstream-reported";
    case DeprecationStatus.resolved:
        return "resolved";
    }
}

/// Human-readable label for `DeprecationStatus`.
string deprecationStatusLabel(DeprecationStatus s) @safe pure nothrow
{
    final switch (s)
    {
    case DeprecationStatus.open:
        return "Open";
    case DeprecationStatus.upstreamReported:
        return "Upstream reported";
    case DeprecationStatus.resolved:
        return "Resolved";
    }
}

/// Parse a wire string (case-insensitive) into `DeprecationStatus`.
DeprecationStatus parseDeprecationStatus(string raw) @safe pure
{
    auto s = raw.strip().toLower();
    switch (s)
    {
    case "upstream-reported":
    case "upstream_reported":
    case "reported":
        return DeprecationStatus.upstreamReported;
    case "resolved":
    case "fixed":
    case "closed":
        return DeprecationStatus.resolved;
    default:
        return DeprecationStatus.open;
    }
}

/// Which repo file to target when writing deprecation entries.
enum DeprecationTarget : ubyte
{
    /// Prefer `.deprecations.kdl` if present; else `.devcentr.kdl` if it already
    /// contains a `deprecations` block; else create `.deprecations.kdl`.
    autoSelect,
    /// Always write to `<repoRoot>/.deprecations.kdl`.
    dedicated,
    /// Always upsert the `deprecations { ... }` block inside `<repoRoot>/.devcentr.kdl`.
    devcentrManifest,
}

/// One upstream deprecation record stored inside a repo ledger.
struct DeprecationEntry
{
    string upstream; /// Upstream project/package/repo (e.g. `org/repo` or `@scope/pkg`).
    string dependency; /// Affected dependency or sub-package name.
    string symbol; /// Affected symbol/API/module (optional).
    string code; /// Compiler/linter warning code (e.g. `DEP-001`, `D0042`).
    string message; /// Warning message text.
    string observedRepo; /// Repository where the warning was observed.
    string observedBranch; /// Branch where the warning was observed.
    string firstSeen; /// ISO-8601 UTC timestamp when first observed.
    string lastSeen; /// ISO-8601 UTC timestamp when most recently observed.
    DeprecationStatus status = DeprecationStatus.open;
    uint occurrences = 1; /// Count of times this warning was observed/upserted.
    string notes; /// Optional upstream issue link or context note.
    string sourceFile; /// File path or label the entry was loaded from (not serialized).

    /// Stable upsert identity key across re-runs.
    string key() const @safe pure
    {
        return upstream.strip().toLower() ~ "|"
            ~ dependency.strip().toLower() ~ "|"
            ~ symbol.strip().toLower() ~ "|"
            ~ code.strip().toLower() ~ "|"
            ~ observedRepo.strip().toLower() ~ "|"
            ~ observedBranch.strip().toLower();
    }

    /// True when the deprecation still represents active upstream debt.
    bool isActive() const @safe pure nothrow
    {
        return status != DeprecationStatus.resolved;
    }
}

/// Return current UTC timestamp in ISO-8601 format (`YYYY-MM-DDTHH:MM:SSZ`).
string utcNowIso() @trusted
{
    auto t = Clock.currTime.toUTC();
    auto s = t.toISOExtString();
    auto dot = s.indexOf('.');
    if (dot >= 0)
        return s[0 .. dot] ~ "Z";
    if (s.length && s[$ - 1] != 'Z')
        return s ~ "Z";
    return s;
}

private string readField(const KdlNode* n, string fieldName, string fallback = "")
{
    if (n is null)
        return fallback;
    auto c = n.child(fieldName);
    if (c !is null && c.arguments.length > 0)
        return kdlValueStr(c.arguments[0]);
    auto p = n.property(fieldName);
    if (p !is null)
        return kdlValueStr(p.value);
    return fallback;
}

private long readIntField(const KdlNode* n, string fieldName, long fallback = 1)
{
    if (n is null)
        return fallback;
    auto c = n.child(fieldName);
    if (c !is null && c.arguments.length > 0)
    {
        const arg = c.arguments[0];
        if (arg.kind == KdlValueKind.int_ || arg.kind == KdlValueKind.float_)
            return arg.asInt;
        if (arg.kind == KdlValueKind.string_)
        {
            import std.conv : to;
            try
                return to!long(arg.asString.strip());
            catch (Exception)
                return fallback;
        }
    }
    auto p = n.property(fieldName);
    if (p !is null)
    {
        const v = p.value;
        if (v.kind == KdlValueKind.int_ || v.kind == KdlValueKind.float_)
            return v.asInt;
    }
    return fallback;
}

private KdlNode makeStrChild(string name, string value)
{
    KdlNode n;
    n.name = name;
    n.arguments = [KdlValue.fromString(value)];
    return n;
}

private KdlNode makeIntChild(string name, long value)
{
    KdlNode n;
    n.name = name;
    n.arguments = [KdlValue.fromInt(value)];
    return n;
}

private DeprecationEntry parseEntryNode(const KdlNode* n, string sourceLabel)
{
    DeprecationEntry e;
    e.upstream = readField(n, "upstream");
    if (!e.upstream.length && n.arguments.length > 0)
        e.upstream = kdlValueStr(n.arguments[0]);
    e.dependency = readField(n, "dependency");
    e.symbol = readField(n, "symbol");
    e.code = readField(n, "code");
    e.message = readField(n, "message");
    e.observedRepo = readField(n, "repo");
    e.observedBranch = readField(n, "branch");
    e.firstSeen = readField(n, "first-seen");
    if (!e.firstSeen.length)
        e.firstSeen = readField(n, "firstSeen");
    e.lastSeen = readField(n, "last-seen");
    if (!e.lastSeen.length)
        e.lastSeen = readField(n, "lastSeen");
    e.status = parseDeprecationStatus(readField(n, "status", "open"));
    const occ = readIntField(n, "count", 1);
    e.occurrences = occ > 0 ? cast(uint) occ : 1;
    e.notes = readField(n, "notes");
    e.sourceFile = sourceLabel;
    return e;
}

private KdlNode serializeEntryNode(const ref DeprecationEntry e)
{
    KdlNode n;
    n.name = "entry";
    n.children ~= makeStrChild("upstream", e.upstream);
    if (e.dependency.length)
        n.children ~= makeStrChild("dependency", e.dependency);
    if (e.symbol.length)
        n.children ~= makeStrChild("symbol", e.symbol);
    if (e.code.length)
        n.children ~= makeStrChild("code", e.code);
    if (e.message.length)
        n.children ~= makeStrChild("message", e.message);
    if (e.observedRepo.length)
        n.children ~= makeStrChild("repo", e.observedRepo);
    if (e.observedBranch.length)
        n.children ~= makeStrChild("branch", e.observedBranch);
    if (e.firstSeen.length)
        n.children ~= makeStrChild("first-seen", e.firstSeen);
    if (e.lastSeen.length)
        n.children ~= makeStrChild("last-seen", e.lastSeen);
    n.children ~= makeStrChild("status", deprecationStatusWireName(e.status));
    n.children ~= makeIntChild("count", e.occurrences > 0 ? e.occurrences : 1);
    if (e.notes.length)
        n.children ~= makeStrChild("notes", e.notes);
    return n;
}

private KdlNode buildDeprecationsNode(const(DeprecationEntry)[] entries)
{
    KdlNode root;
    root.name = "deprecations";
    foreach (ref e; entries)
        root.children ~= serializeEntryNode(e);
    return root;
}

/// Parse `deprecations { entry { ... } }` blocks (or bare top-level `entry` nodes
/// in a standalone `.deprecations.kdl` file) from KDL text.
DeprecationEntry[] loadDeprecationsFromKdlText(string text, string sourceLabel = "")
{
    DeprecationEntry[] result;
    if (!text.strip().length)
        return result;
    KdlDocument doc;
    try
        doc = parseKdlText(text);
    catch (Exception)
        return result;

    foreach (ref n; doc.nodes)
    {
        if (n.name == "deprecations")
        {
            foreach (ref c; n.children)
            {
                if (c.name == "entry" || c.name == "deprecation")
                {
                    auto e = parseEntryNode(&c, sourceLabel);
                    if (e.upstream.length || e.dependency.length || e.code.length)
                        result ~= e;
                }
            }
        }
        else if (n.name == "entry" || n.name == "deprecation")
        {
            auto e = parseEntryNode(&n, sourceLabel);
            if (e.upstream.length || e.dependency.length || e.code.length)
                result ~= e;
        }
    }
    return result;
}

/// Serialize deprecation entries as a standalone KDL 2 `deprecations { ... }` block.
string serializeDeprecationsKdl(const(DeprecationEntry)[] entries)
{
    KdlDocument doc;
    doc.nodes = [buildDeprecationsNode(entries)];
    return writeKdl(doc, KdlVersion.v2, true);
}

/// Merge/upsert `incoming` into `entries` in place, returning the stored record.
DeprecationEntry upsertDeprecationEntry(ref DeprecationEntry[] entries, DeprecationEntry incoming,
    string nowIso = "")
{
    const stamp = nowIso.length ? nowIso : utcNowIso();
    if (!incoming.firstSeen.length)
        incoming.firstSeen = stamp;
    if (!incoming.lastSeen.length)
        incoming.lastSeen = stamp;
    if (incoming.occurrences == 0)
        incoming.occurrences = 1;

    const k = incoming.key();
    foreach (ref existing; entries)
    {
        if (existing.key() == k)
        {
            if (!existing.firstSeen.length || (incoming.firstSeen.length && incoming.firstSeen < existing.firstSeen))
                existing.firstSeen = incoming.firstSeen;
            if (incoming.lastSeen.length && incoming.lastSeen >= existing.lastSeen)
                existing.lastSeen = incoming.lastSeen;
            existing.occurrences += incoming.occurrences;
            if (incoming.message.length)
                existing.message = incoming.message;
            if (incoming.notes.length)
                existing.notes = incoming.notes;
            if (incoming.status == DeprecationStatus.upstreamReported || incoming.status == DeprecationStatus.resolved)
                existing.status = incoming.status;
            else if (existing.status == DeprecationStatus.resolved)
                existing.status = DeprecationStatus.open; // Reopened by fresh warning.
            if (incoming.sourceFile.length)
                existing.sourceFile = incoming.sourceFile;
            return existing;
        }
    }
    entries ~= incoming;
    return incoming;
}

/// Load and merge deprecation entries from `<repoRoot>/.deprecations.kdl` and
/// `<repoRoot>/.devcentr.kdl` `deprecations { ... }` blocks.
DeprecationEntry[] loadRepoDeprecations(string repoRoot)
{
    DeprecationEntry[] merged;
    if (!repoRoot.length)
        return merged;

    auto dedicatedPath = buildPath(repoRoot, ".deprecations.kdl");
    auto manifestPath = buildPath(repoRoot, ".devcentr.kdl");

    foreach (path; [dedicatedPath, manifestPath])
    {
        if (!exists(path))
            continue;
        try
        {
            auto parsed = loadDeprecationsFromKdlText(readText(path), path);
            foreach (e; parsed)
            {
                const k = e.key();
                bool found = false;
                foreach (ref existing; merged)
                {
                    if (existing.key() == k)
                    {
                        found = true;
                        if (e.lastSeen.length && (!existing.lastSeen.length || e.lastSeen > existing.lastSeen))
                        {
                            existing.lastSeen = e.lastSeen;
                            if (e.message.length)
                                existing.message = e.message;
                            existing.status = e.status;
                            existing.sourceFile = e.sourceFile;
                        }
                        if (e.firstSeen.length && (!existing.firstSeen.length || e.firstSeen < existing.firstSeen))
                            existing.firstSeen = e.firstSeen;
                        if (e.occurrences > existing.occurrences)
                            existing.occurrences = e.occurrences;
                        if (!existing.notes.length && e.notes.length)
                            existing.notes = e.notes;
                        break;
                    }
                }
                if (!found)
                    merged ~= e;
            }
        }
        catch (Exception)
        {
        }
    }
    return merged;
}

private string resolveWritePath(string repoRoot, DeprecationTarget target)
{
    auto dedicatedPath = buildPath(repoRoot, ".deprecations.kdl");
    auto manifestPath = buildPath(repoRoot, ".devcentr.kdl");
    final switch (target)
    {
    case DeprecationTarget.dedicated:
        return dedicatedPath;
    case DeprecationTarget.devcentrManifest:
        return manifestPath;
    case DeprecationTarget.autoSelect:
        if (exists(dedicatedPath))
            return dedicatedPath;
        if (exists(manifestPath))
        {
            KdlDocument doc;
            if (tryParseKdlFile(manifestPath, doc) && doc.node("deprecations") !is null)
                return manifestPath;
        }
        return dedicatedPath;
    }
}

private void writeDeprecationsToFile(string path, const(DeprecationEntry)[] entries)
{
    auto parent = dirName(path);
    if (parent.length && !exists(parent))
        mkdirRecurse(parent);

    KdlDocument doc;
    if (exists(path))
    {
        try
            doc = parseKdlFile(path);
        catch (Exception)
            doc = KdlDocument.init;
    }

    auto depNode = buildDeprecationsNode(entries);
    bool replaced = false;
    foreach (ref n; doc.nodes)
    {
        if (n.name == "deprecations")
        {
            n = depNode;
            replaced = true;
            break;
        }
    }
    if (!replaced)
        doc.nodes ~= depNode;

    write(path, writeKdl(doc, KdlVersion.v2, true));
}

/// Hook API for build/lint scripts, harnesses, or agents: upsert an upstream
/// deprecation entry into `.deprecations.kdl` or `.devcentr.kdl` without failing
/// local warning gates or disturbing unrelated `.devcentr.kdl` nodes.
DeprecationEntry recordUpstreamDeprecation(string repoRoot, DeprecationEntry incoming,
    DeprecationTarget target = DeprecationTarget.autoSelect, string nowIso = "")
{
    auto path = resolveWritePath(repoRoot, target);
    DeprecationEntry[] entries;
    if (exists(path))
    {
        try
            entries = loadDeprecationsFromKdlText(readText(path), path);
        catch (Exception)
            entries = null;
    }
    incoming.sourceFile = path;
    auto saved = upsertDeprecationEntry(entries, incoming, nowIso);
    writeDeprecationsToFile(path, entries);
    return saved;
}

/// Update the status (and optional note) of a deprecation record matching `entryKey`.
/// Searches `.deprecations.kdl` and `.devcentr.kdl` and persists the change back to
/// whichever file holds the entry. Returns true if an entry was updated.
bool markDeprecationStatus(string repoRoot, string entryKey, DeprecationStatus status,
    string nowIso = "", string notes = "")
{
    const targetKey = entryKey.strip().toLower();
    const stamp = nowIso.length ? nowIso : utcNowIso();
    foreach (path; [buildPath(repoRoot, ".deprecations.kdl"), buildPath(repoRoot, ".devcentr.kdl")])
    {
        if (!exists(path))
            continue;
        DeprecationEntry[] entries;
        try
            entries = loadDeprecationsFromKdlText(readText(path), path);
        catch (Exception)
            continue;
        bool modified = false;
        foreach (ref e; entries)
        {
            if (e.key() == targetKey)
            {
                e.status = status;
                e.lastSeen = stamp;
                if (notes.length)
                    e.notes = notes;
                modified = true;
            }
        }
        if (modified)
        {
            writeDeprecationsToFile(path, entries);
            return true;
        }
    }
    return false;
}

private bool tokenMatches(string candidate, string query) @safe pure
{
    if (!candidate.length || !query.length)
        return false;
    auto c = candidate.strip().toLower();
    auto q = query.strip().toLower();
    if (c == q)
        return true;
    // Strip common prefixes like `repo:github.com/`, `pkg:dub:`, `pkg:npm:`, `git:`.
    foreach (prefix; ["repo:", "pkg:dub:", "pkg:npm:", "pkg:cargo:", "pkg:antora:", "git:", "pack:"])
    {
        if (q.length > prefix.length && q[0 .. prefix.length] == prefix)
            q = q[prefix.length .. $];
    }
    if (c == q)
        return true;
    // Match trailing repo/package segment (e.g. `kdl` matching `dlang-supplemental/kdl`).
    if (q.length > c.length && q[$ - c.length - 1] == '/' && q[$ - c.length .. $] == c)
        return true;
    if (c.length > q.length && c[$ - q.length - 1] == '/' && c[$ - q.length .. $] == q)
        return true;
    return false;
}

/// Return all deprecation entries relevant to a graph node identifier or name.
DeprecationEntry[] deprecationsForNode(const(DeprecationEntry)[] entries, string nodeIdOrName) @safe pure
{
    DeprecationEntry[] matches;
    foreach (ref e; entries)
    {
        if (tokenMatches(e.upstream, nodeIdOrName)
            || tokenMatches(e.dependency, nodeIdOrName)
            || tokenMatches(e.observedRepo, nodeIdOrName))
        {
            matches ~= e;
        }
    }
    return matches;
}

/// Count active (`open` or `upstream-reported`) deprecations matching a graph node.
size_t countOpenDeprecationsForNode(const(DeprecationEntry)[] entries, string nodeIdOrName) @safe pure
{
    size_t n = 0;
    foreach (ref e; entries)
    {
        if (!e.isActive())
            continue;
        if (tokenMatches(e.upstream, nodeIdOrName)
            || tokenMatches(e.dependency, nodeIdOrName)
            || tokenMatches(e.observedRepo, nodeIdOrName))
        {
            n++;
        }
    }
    return n;
}

/// Deterministic warning-gate filter helper: returns true when a warning matches
/// an active upstream deprecation entry so local build/lint gates can suppress
/// noise while keeping upstream debt visible in DevHome.
bool isKnownUpstreamDeprecationWarning(const(DeprecationEntry)[] entries,
    string upstream, string code, string message = "") @safe pure
{
    const normCode = code.strip().toLower();
    const normMsg = message.strip().toLower();
    foreach (ref e; entries)
    {
        if (!e.isActive())
            continue;
        if (upstream.length && !tokenMatches(e.upstream, upstream) && !tokenMatches(e.dependency, upstream))
            continue;
        if (normCode.length && e.code.length && e.code.strip().toLower() == normCode)
            return true;
        if (!normCode.length && normMsg.length && e.message.length
            && normMsg.canFind(e.message.strip().toLower()))
            return true;
    }
    return false;
}

unittest
{
    import std.file : rmdirRecurse, tempDir;
    import std.uuid : randomUUID;

    auto dir = buildPath(tempDir, "devhome-deprecations-" ~ randomUUID().toString());
    mkdirRecurse(dir);
    scope (exit)
        rmdirRecurse(dir);

    // Seed `.devcentr.kdl` with existing `gitignore` node and verify it survives upsert untouched.
    auto devcentrPath = buildPath(dir, ".devcentr.kdl");
    write(devcentrPath, "gitignore {\n    suppressMissing \"dist/\" \"*.log\"\n}\n");

    DeprecationEntry e1;
    e1.upstream = "antora-supplemental/facto-stack";
    e1.dependency = "old-helper";
    e1.symbol = "renderLegacy";
    e1.code = "DEP-001";
    e1.message = "renderLegacy is deprecated in 0.5.x";
    e1.observedRepo = "dev-centr/docs";
    e1.observedBranch = "main";
    e1.status = DeprecationStatus.open;

    auto saved1 = recordUpstreamDeprecation(dir, e1, DeprecationTarget.devcentrManifest, "2026-12-30T01:00:00Z");
    assert(saved1.occurrences == 1);
    assert(saved1.firstSeen == "2026-12-30T01:00:00Z");

    // Verify existing `gitignore` node survived round-trip intact.
    KdlDocument doc;
    assert(tryParseKdlFile(devcentrPath, doc));
    assert(doc.node("gitignore") !is null);
    assert(kdlStrList(doc.node("gitignore"), "suppressMissing") == ["dist/", "*.log"]);
    assert(doc.node("deprecations") !is null);

    // Upserting the same key preserves firstSeen, bumps lastSeen and count.
    e1.message = "renderLegacy is deprecated; use renderV2";
    auto saved2 = recordUpstreamDeprecation(dir, e1, DeprecationTarget.devcentrManifest, "2026-12-30T02:00:00Z");
    assert(saved2.occurrences == 2);
    assert(saved2.firstSeen == "2026-12-30T01:00:00Z");
    assert(saved2.lastSeen == "2026-12-30T02:00:00Z");
    assert(saved2.message == "renderLegacy is deprecated; use renderV2");

    // Dedicated `.deprecations.kdl` merges cleanly alongside `.devcentr.kdl`.
    DeprecationEntry e2;
    e2.upstream = "dlang-supplemental/kdl";
    e2.dependency = "kdl";
    e2.code = "D-DEPR";
    e2.message = "deprecated alias parse";
    e2.observedRepo = "dev-centr/devhome";
    e2.observedBranch = "main";
    recordUpstreamDeprecation(dir, e2, DeprecationTarget.dedicated, "2026-12-30T03:00:00Z");

    auto loaded = loadRepoDeprecations(dir);
    assert(loaded.length == 2);
    assert(countOpenDeprecationsForNode(loaded, "pkg:dub:kdl") == 1);
    assert(countOpenDeprecationsForNode(loaded, "facto-stack") == 1);
    assert(isKnownUpstreamDeprecationWarning(loaded, "dlang-supplemental/kdl", "D-DEPR"));
    assert(!isKnownUpstreamDeprecationWarning(loaded, "dlang-supplemental/kdl", "OTHER"));

    // Status transition to upstream-reported and resolved works across both files.
    assert(markDeprecationStatus(dir, e2.key(), DeprecationStatus.upstreamReported, "2026-12-30T04:00:00Z", "Issue #12"));
    auto afterReported = loadRepoDeprecations(dir);
    assert(deprecationsForNode(afterReported, "kdl")[0].status == DeprecationStatus.upstreamReported);
    assert(countOpenDeprecationsForNode(afterReported, "kdl") == 1);

    assert(markDeprecationStatus(dir, e2.key(), DeprecationStatus.resolved, "2026-12-30T05:00:00Z"));
    auto afterResolved = loadRepoDeprecations(dir);
    assert(countOpenDeprecationsForNode(afterResolved, "kdl") == 0);

    // Re-observing a resolved warning reopens it automatically.
    auto reopened = recordUpstreamDeprecation(dir, e2, DeprecationTarget.dedicated, "2026-12-30T06:00:00Z");
    assert(reopened.status == DeprecationStatus.open);
    assert(reopened.occurrences == 2);
}
