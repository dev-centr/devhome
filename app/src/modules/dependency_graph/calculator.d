/**
 * Dependency Calculator, Transitive Ripple Closure, Depth-Filtered Subgraph Query,
 * Activity Log Ledger, Notification Emitter & Deep-Link Route Helpers.
 *
 * Pure logic module (no UI toolkit imports) consumed by
 * `modules.dependency_graph.view` and headless CLI/tests.
 */
module modules.dependency_graph.calculator;

import modules.dependency_graph.deprecations : countOpenDeprecationsForNode, utcNowIso;
import modules.dependency_graph.modeler;
import std.algorithm : canFind, sort;
import std.conv : to;
import std.file : exists, mkdirRecurse, readText, write;
import std.format : format;
import std.json;
import std.path : dirName;
import std.string : indexOf, replace, split, strip, toLower;

/// Computed freshness / health status for a dependency edge or node.
enum DepStatus : ubyte
{
    current,
    outdated,
    transitivelyOutdated,
    breakingAvailable,
    broken,
}

/// Wire name matching the DevHome specification (`current`, `outdated`,
/// `transitively-outdated`, `breaking-available`, `broken`).
string depStatusWireName(DepStatus s) @safe pure nothrow
{
    final switch (s)
    {
    case DepStatus.current: return "current";
    case DepStatus.outdated: return "outdated";
    case DepStatus.transitivelyOutdated: return "transitively-outdated";
    case DepStatus.breakingAvailable: return "breaking-available";
    case DepStatus.broken: return "broken";
    }
}

/// Human-readable status label (paired with shape-coded icons, never color alone).
string depStatusLabel(DepStatus s) @safe pure nothrow
{
    final switch (s)
    {
    case DepStatus.current: return "Current";
    case DepStatus.outdated: return "Outdated";
    case DepStatus.transitivelyOutdated: return "Transitively outdated";
    case DepStatus.breakingAvailable: return "Breaking available";
    case DepStatus.broken: return "Broken";
    }
}

/// Non-color textual glyph prefix for accessible status encoding.
string depStatusSymbol(DepStatus s) @safe pure nothrow
{
    final switch (s)
    {
    case DepStatus.current: return "[OK]";
    case DepStatus.outdated: return "[!]";
    case DepStatus.transitivelyOutdated: return "[~>]";
    case DepStatus.breakingAvailable: return "[^!]";
    case DepStatus.broken: return "[X]";
    }
}

/// Severity ordering used when combining multiple edge/upstream states.
int depStatusRank(DepStatus s) @safe pure nothrow
{
    final switch (s)
    {
    case DepStatus.current: return 0;
    case DepStatus.transitivelyOutdated: return 1;
    case DepStatus.outdated: return 2;
    case DepStatus.breakingAvailable: return 3;
    case DepStatus.broken: return 4;
    }
}

/// Lightweight SemVer parser supporting `v1.2.3`, `~>0.2.1`, `^3.1.14`,
/// and prefixed git tags like `mermaid-client-v0.2.2`.
struct SemVer
{
    int major;
    int minor;
    int patch;
    string pre;
    bool valid;
}

private bool isAsciiDigit(char c) @safe @nogc pure nothrow
{
    return c >= '0' && c <= '9';
}

private int parseSmallInt(string s) @safe pure nothrow
{
    int val = 0;
    foreach (ch; s)
    {
        if (!isAsciiDigit(ch))
            break;
        val = val * 10 + (ch - '0');
    }
    return val;
}

/// Extract a SemVer triple from a version string, range spec, or tag name.
SemVer parseSemVer(string raw) @safe pure
{
    SemVer v;
    auto s = raw.strip();
    if (!s.length)
        return v;

    // Handle prefixed git tags such as `mermaid-client-v0.2.2`.
    auto dashV = s.indexOf("-v");
    if (dashV >= 0 && dashV + 2 < s.length && isAsciiDigit(s[dashV + 2]))
        s = s[dashV + 2 .. $];

    // Strip leading range operators / `v`.
    while (s.length && (s[0] == '^' || s[0] == '~' || s[0] == '>' || s[0] == '<'
        || s[0] == '=' || s[0] == ' ' || s[0] == 'v' || s[0] == 'V'))
        s = s[1 .. $];

    // Stop at whitespace / comma / '&'
    foreach (i, ch; s)
    {
        if (ch == ' ' || ch == ',' || ch == '&')
        {
            s = s[0 .. i];
            break;
        }
    }
    if (!s.length || !isAsciiDigit(s[0]))
        return v;

    // Split optional `-prerelease` or `+build`.
    string corePart = s;
    auto plus = corePart.indexOf('+');
    if (plus >= 0)
        corePart = corePart[0 .. plus];
    auto dash = corePart.indexOf('-');
    if (dash >= 0)
    {
        v.pre = corePart[dash + 1 .. $];
        corePart = corePart[0 .. dash];
    }

    auto parts = corePart.split('.');
    if (parts.length < 1 || !parts[0].length || !isAsciiDigit(parts[0][0]))
        return SemVer.init;
    v.major = parseSmallInt(parts[0]);
    if (parts.length >= 2 && parts[1].length && isAsciiDigit(parts[1][0]))
        v.minor = parseSmallInt(parts[1]);
    if (parts.length >= 3 && parts[2].length && isAsciiDigit(parts[2][0]))
        v.patch = parseSmallInt(parts[2]);
    v.valid = true;
    return v;
}

/// Compare two valid SemVer values: -1 (a < b), 0 (a == b), +1 (a > b).
int compareSemVer(SemVer a, SemVer b) @safe pure nothrow
{
    if (a.major != b.major) return a.major < b.major ? -1 : 1;
    if (a.minor != b.minor) return a.minor < b.minor ? -1 : 1;
    if (a.patch != b.patch) return a.patch < b.patch ? -1 : 1;
    if (a.pre.length == 0 && b.pre.length > 0) return 1;
    if (a.pre.length > 0 && b.pre.length == 0) return -1;
    if (a.pre < b.pre) return -1;
    if (a.pre > b.pre) return 1;
    return 0;
}

/// True when `latest` is strictly newer than `pinned` and SemVer-compatible.
bool isCompatibleUpdate(SemVer pinned, SemVer latest) @safe pure nothrow
{
    if (!pinned.valid || !latest.valid)
        return false;
    if (compareSemVer(latest, pinned) <= 0)
        return false;
    if (pinned.major == 0)
        return latest.major == 0 && latest.minor == pinned.minor;
    return latest.major == pinned.major;
}

/// True when `latest` introduces a breaking SemVer jump relative to `pinned`.
bool isBreakingUpdate(SemVer pinned, SemVer latest) @safe pure nothrow
{
    if (!pinned.valid || !latest.valid)
        return false;
    if (compareSemVer(latest, pinned) <= 0)
        return false;
    if (pinned.major == 0)
        return latest.major > 0 || latest.minor > pinned.minor;
    return latest.major > pinned.major;
}

/// Evaluation of one edge in `DependencyGraph.edges`.
struct EdgeEval
{
    size_t edgeIndex;
    DepStatus status = DepStatus.current;
    string reason;
    bool needsBump;
    bool needsRollingRefresh;
    bool needsRebuild;
    bool hasConstraintConflict;
}

/// Evaluation of one node in `DependencyGraph.nodes`.
struct NodeEval
{
    string nodeId;
    DepStatus status = DepStatus.current;
    string statusReason;
    string pinnedVsLatest;
    string[] upstreamCauses;
    string[] downstreamAffected;
    string[] breakingTargets;
    size_t openDeprecationCount;
    size_t consumerCount;
    bool muted;
}

/// Required remediation action for one hop in a ripple closure.
enum RippleAction : ubyte
{
    versionBump,
    rollingRefresh,
    rebuildOnly,
}

string rippleActionLabel(RippleAction a) @safe pure nothrow
{
    final switch (a)
    {
    case RippleAction.versionBump: return "Version bump";
    case RippleAction.rollingRefresh: return "Rolling refresh";
    case RippleAction.rebuildOnly: return "Rebuild only";
    }
}

/// One downstream implication hop (`fromId` changed/stale -> `toId` impacted).
struct RippleHop
{
    string fromId;
    string toId;
    size_t depth;
    RippleAction action;
    string reason;
    string edgeSource;
    string pinnedSpec;
}

/// Controlled downstream ripple closure starting at `rootId` (analysis only —
/// never triggers blind recursive auto-bumps).
struct RippleClosure
{
    string rootId;
    RippleHop[] hops;
    string[] impactedNodeIds;
    size_t bumpCount;
    size_t rollingRefreshCount;
    size_t rebuildCount;
}

/// Full calculated dependency health snapshot.
struct CalculatedGraph
{
    DependencyGraph graph;
    NodeEval[string] nodeEvals;
    EdgeEval[] edgeEvals;
    string[] brokenNodeIds;
    string[] outdatedNodeIds;
    string[] transitiveOutdatedNodeIds;
    string[] breakingNodeIds;
    size_t totalOpenDeprecations;
}

private void appendUnique(ref string[] arr, string val) @safe pure nothrow
{
    if (!val.length)
        return;
    foreach (ref existing; arr)
        if (existing == val)
            return;
    arr ~= val;
}

private bool isInvalidSpec(string spec) @safe pure
{
    auto s = spec.strip().toLower();
    return s == "invalid" || s == "conflict" || s.indexOf("missing") >= 0;
}

/// Evaluate node and edge statuses, detect version constraint conflicts,
/// propagate transitive staleness, and populate downstream consumer counts.
CalculatedGraph evaluateGraph(const ref DependencyGraph graph, const(bool)[string] mutedNodes = null) @safe
{
    CalculatedGraph calc;
    calc.graph = graph.clone();
    calc.edgeEvals.length = graph.edges.length;

    // Initialize node evaluations & attach deprecation debt counts.
    foreach (ref n; graph.nodes)
    {
        NodeEval ev;
        ev.nodeId = n.id;
        ev.muted = mutedNodes !is null && ((n.id in mutedNodes) !is null && mutedNodes[n.id]);
        ev.openDeprecationCount = countOpenDeprecationsForNode(n.deprecations, n.id);
        if (ev.openDeprecationCount == 0 && n.deprecations.length > 0)
        {
            foreach (ref d; n.deprecations)
                if (d.isActive())
                    ev.openDeprecationCount++;
        }
        calc.totalOpenDeprecations += ev.openDeprecationCount;

        if (n.currentVersion.length && n.latestVersion.length)
            ev.pinnedVsLatest = n.currentVersion ~ " -> " ~ n.latestVersion;
        else if (n.currentVersion.length)
            ev.pinnedVsLatest = n.currentVersion;
        else if (n.latestVersion.length)
            ev.pinnedVsLatest = "unpinned (latest " ~ n.latestVersion ~ ")";
        else
            ev.pinnedVsLatest = "unversioned";

        if (n.hasRecordedFailure)
        {
            ev.status = DepStatus.broken;
            ev.statusReason = n.failureDetail.length ? n.failureDetail : "Recorded build/test failure";
        }
        else if (n.currentVersion.length && n.latestVersion.length)
        {
            auto curV = parseSemVer(n.currentVersion);
            auto latV = parseSemVer(n.latestVersion);
            if (isBreakingUpdate(curV, latV))
            {
                ev.status = DepStatus.breakingAvailable;
                ev.statusReason = "Breaking update " ~ n.latestVersion ~ " available (current " ~ n.currentVersion ~ ")";
            }
            else if (isCompatibleUpdate(curV, latV))
            {
                ev.status = DepStatus.outdated;
                ev.statusReason = "Compatible update " ~ n.latestVersion ~ " available (current " ~ n.currentVersion ~ ")";
            }
        }
        calc.nodeEvals[n.id] = ev;
    }

    // Track major versions requested per target node to spot constraint conflicts.
    int[][string] majorsByTarget;
    foreach (ref e; graph.edges)
    {
        auto pv = parseSemVer(e.resolvedVersion.length ? e.resolvedVersion : e.pinnedSpec);
        if (pv.valid && !e.isRollingRef)
        {
            if (auto arr = e.toId in majorsByTarget)
            {
                bool seen = false;
                foreach (m; *arr)
                    if (m == pv.major) seen = true;
                if (!seen)
                    *arr ~= pv.major;
            }
            else
                majorsByTarget[e.toId] = [pv.major];
        }
    }

    // Pass 1: Evaluate each edge individually.
    foreach (i, ref e; graph.edges)
    {
        EdgeEval ee;
        ee.edgeIndex = i;
        auto target = graph.findNode(e.toId);
        const targetLatest = target !is null
            ? (target.latestVersion.length ? target.latestVersion : target.currentVersion)
            : "";
        const pinnedText = e.resolvedVersion.length ? e.resolvedVersion : e.pinnedSpec;

        if (e.missingRef || isInvalidSpec(e.pinnedSpec))
        {
            ee.status = DepStatus.broken;
            ee.reason = e.missingRef ? ("Missing ref or path target: " ~ e.targetLabel) : ("Invalid spec: " ~ e.pinnedSpec);
            ee.needsBump = true;
        }
        else if (auto majors = e.toId in majorsByTarget)
        {
            if ((*majors).length > 1)
            {
                ee.status = DepStatus.broken;
                ee.hasConstraintConflict = true;
                ee.reason = "Conflicting major version constraints across consumers for " ~ e.targetLabel;
                ee.needsBump = true;
            }
        }

        if (ee.status == DepStatus.current)
        {
            if (e.isRollingRef)
            {
                ee.needsRollingRefresh = true;
                if (target !is null && target.hasRecordedFailure)
                {
                    ee.status = DepStatus.broken;
                    ee.reason = "Rolling ref points at failing target " ~ target.name;
                }
            }
            else if (e.kind == DepKind.path || e.kind == DepKind.workspace)
            {
                ee.needsRebuild = true;
            }
            else
            {
                auto pv = parseSemVer(pinnedText);
                auto lv = parseSemVer(targetLatest);
                if (target !is null && target.latestBreakingVersion.length)
                {
                    auto bv = parseSemVer(target.latestBreakingVersion);
                    if (isBreakingUpdate(pv, bv))
                    {
                        ee.status = DepStatus.breakingAvailable;
                        ee.reason = "Breaking " ~ target.latestBreakingVersion ~ " available (pinned " ~ pinnedText ~ ")";
                        ee.needsBump = true;
                    }
                }
                if (ee.status == DepStatus.current && isBreakingUpdate(pv, lv))
                {
                    ee.status = DepStatus.breakingAvailable;
                    ee.reason = "Breaking " ~ targetLatest ~ " available (pinned " ~ pinnedText ~ ")";
                    ee.needsBump = true;
                }
                else if (ee.status == DepStatus.current && isCompatibleUpdate(pv, lv))
                {
                    ee.status = DepStatus.outdated;
                    ee.reason = "Outdated: pinned " ~ pinnedText ~ ", latest " ~ targetLatest;
                    ee.needsBump = true;
                }
            }
        }
        calc.edgeEvals[i] = ee;

        // Propagate direct outgoing edge health onto consumer `fromId`.
        if (auto fromEv = e.fromId in calc.nodeEvals)
        {
            if (depStatusRank(ee.status) > depStatusRank(fromEv.status))
            {
                // A direct edge being outdated/breaking/broken affects the consumer.
                fromEv.status = ee.status;
                fromEv.statusReason = ee.reason;
            }
            if (ee.status != DepStatus.current)
                appendUnique(fromEv.upstreamCauses, e.toId);
            if (ee.status == DepStatus.breakingAvailable)
                appendUnique(fromEv.breakingTargets, e.toId);
        }
    }

    // Pass 2: Fixed-point transitive propagation (cycle-safe).
    bool changed = true;
    size_t guard = 0;
    const maxIters = graph.nodes.length + 2;
    while (changed && guard++ < maxIters)
    {
        changed = false;
        foreach (i, ref e; graph.edges)
        {
            auto toPtr = e.toId in calc.nodeEvals;
            auto fromPtr = e.fromId in calc.nodeEvals;
            if (toPtr is null || fromPtr is null)
                continue;
            if (toPtr.status != DepStatus.current)
            {
                const beforeLen = fromPtr.upstreamCauses.length;
                appendUnique(fromPtr.upstreamCauses, e.toId);
                if (fromPtr.upstreamCauses.length != beforeLen)
                    changed = true;
                if (fromPtr.status == DepStatus.current)
                {
                    fromPtr.status = DepStatus.transitivelyOutdated;
                    fromPtr.statusReason = "Downstream of " ~ e.targetLabel ~ " (" ~ depStatusLabel(toPtr.status) ~ ")";
                    changed = true;
                }
            }
        }
    }

    // Pass 3: Populate reverse downstream consumer lists and counts.
    string[][string] reverseAdj;
    foreach (ref e; graph.edges)
    {
        if (auto arr = e.toId in reverseAdj)
            appendUnique(*arr, e.fromId);
        else
            reverseAdj[e.toId] = [e.fromId];
    }

    foreach (ref n; graph.nodes)
    {
        bool[string] visited;
        string[] queue;
        if (auto directConsumers = n.id in reverseAdj)
        {
            foreach (c; *directConsumers)
            {
                if (c != n.id && (c in visited) is null)
                {
                    visited[c] = true;
                    queue ~= c;
                }
            }
        }
        size_t qi = 0;
        while (qi < queue.length)
        {
            auto cur = queue[qi++];
            if (auto nexts = cur in reverseAdj)
            {
                foreach (nx; *nexts)
                {
                    if (nx != n.id && (nx in visited) is null)
                    {
                        visited[nx] = true;
                        queue ~= nx;
                    }
                }
            }
        }
        if (auto ev = n.id in calc.nodeEvals)
        {
            ev.downstreamAffected = queue;
            ev.consumerCount = queue.length;
        }
    }

    // Build summary ID lists.
    foreach (ref n; graph.nodes)
    {
        auto ev = calc.nodeEvals[n.id];
        final switch (ev.status)
        {
        case DepStatus.current:
            break;
        case DepStatus.outdated:
            calc.outdatedNodeIds ~= n.id;
            break;
        case DepStatus.transitivelyOutdated:
            calc.transitiveOutdatedNodeIds ~= n.id;
            break;
        case DepStatus.breakingAvailable:
            calc.breakingNodeIds ~= n.id;
            break;
        case DepStatus.broken:
            calc.brokenNodeIds ~= n.id;
            break;
        }
    }
    return calc;
}

/// Compute downstream ripple closure (`A -> B -> C`) for `originNodeId`.
/// Respects `maxDepth` (`0` = unbounded) and is cycle-safe.
RippleClosure computeRippleClosure(const ref CalculatedGraph calc, string originNodeId, int maxDepth = 0) @safe
{
    RippleClosure res;
    res.rootId = originNodeId;

    // Reverse edges indexed by target node ID (`toId` -> edges whose consumer is `fromId`).
    size_t[][string] revEdges;
    foreach (i, ref e; calc.graph.edges)
        revEdges[e.toId] ~= i;

    struct QItem
    {
        string nodeId;
        size_t depth;
    }

    bool[string] visited;
    visited[originNodeId] = true;
    QItem[] queue = [QItem(originNodeId, 0)];
    size_t qi = 0;

    while (qi < queue.length)
    {
        auto cur = queue[qi++];
        if (maxDepth > 0 && cur.depth >= cast(size_t) maxDepth)
            continue;
        auto edgeIdxPtr = cur.nodeId in revEdges;
        if (edgeIdxPtr is null)
            continue;
        foreach (ei; *edgeIdxPtr)
        {
            const ref e = calc.graph.edges[ei];
            const consumer = e.fromId;
            if (consumer == originNodeId)
                continue;

            RippleAction action;
            string reason;
            if (e.isRollingRef)
            {
                action = RippleAction.rollingRefresh;
                reason = "Rolling ref (" ~ e.pinnedSpec ~ ") — refresh/rebuild without tag bump";
            }
            else if (e.kind == DepKind.path || e.kind == DepKind.workspace)
            {
                action = RippleAction.rebuildOnly;
                reason = "Local path/workspace link — rebuild & re-test consumer";
            }
            else
            {
                action = RippleAction.versionBump;
                reason = "Pinned (" ~ (e.resolvedVersion.length ? e.resolvedVersion : e.pinnedSpec)
                    ~ ") — explicit version bump required";
            }

            RippleHop hop;
            hop.fromId = cur.nodeId;
            hop.toId = consumer;
            hop.depth = cur.depth + 1;
            hop.action = action;
            hop.reason = reason;
            hop.edgeSource = e.sourceFile;
            hop.pinnedSpec = e.pinnedSpec;
            res.hops ~= hop;

            final switch (action)
            {
            case RippleAction.versionBump: res.bumpCount++; break;
            case RippleAction.rollingRefresh: res.rollingRefreshCount++; break;
            case RippleAction.rebuildOnly: res.rebuildCount++; break;
            }

            if ((consumer in visited) is null)
            {
                visited[consumer] = true;
                res.impactedNodeIds ~= consumer;
                queue ~= QItem(consumer, cur.depth + 1);
            }
        }
    }
    return res;
}

/// Filter parameters for the Dependency Status Graph view.
/// `includeTransitive` defaults to `false` (direct-only) to prevent graph overload.
struct SubgraphFilter
{
    bool includeTransitive = false; /// Toggleable transitive deps (OFF by default).
    int maxDepth = 1; /// `1`, `2`, `3`, or `0` = unbounded ("All"). Applies when `includeTransitive` is true.
    string focusNodeId; /// Optional node to root traversal from when focused.
    bool issuesOnly = false;
    string searchQuery;
    string statusFilter; /// `""` (all), `"broken"`, `"outdated"`, `"transitive"`, `"breaking"`, `"deprecations"`.
}

/// Output of `filterGraphByDepth`.
struct FilteredSubgraph
{
    string[] nodeIds;
    size_t[] edgeIndices;
    int[string] depthByNode;
    size_t hiddenTransitiveNodes;
    size_t hiddenTransitiveEdges;
}

private bool nodeMatchesQuery(const ref GraphNode n, const ref NodeEval ev, const ref SubgraphFilter f) @safe pure
{
    if (f.issuesOnly && ev.status == DepStatus.current && ev.openDeprecationCount == 0)
        return false;
    if (f.statusFilter.length)
    {
        switch (f.statusFilter)
        {
        case "broken":
            if (ev.status != DepStatus.broken) return false;
            break;
        case "outdated":
            if (ev.status != DepStatus.outdated && ev.status != DepStatus.breakingAvailable) return false;
            break;
        case "transitive":
            if (ev.status != DepStatus.transitivelyOutdated) return false;
            break;
        case "breaking":
            if (ev.status != DepStatus.breakingAvailable) return false;
            break;
        case "deprecations":
            if (ev.openDeprecationCount == 0) return false;
            break;
        default:
            break;
        }
    }
    if (f.searchQuery.length)
    {
        auto q = f.searchQuery.strip().toLower();
        if (q.length)
        {
            const hit = n.name.toLower().canFind(q)
                || n.id.toLower().canFind(q)
                || n.ecosystem.toLower().canFind(q)
                || n.owner.toLower().canFind(q);
            if (!hit)
                return false;
        }
    }
    return true;
}

/// Query a depth-limited subgraph from `calc`.
/// - When `includeTransitive == false`: returns ONLY root/owned nodes and their
///   direct depth-1 manifest dependencies (`EdgeDepthKind.direct`).
/// - When `includeTransitive == true`: traverses both direct and transitive edges
///   up to `maxDepth` (`1`, `2`, `3`, or `0` for unbounded).
FilteredSubgraph filterGraphByDepth(const ref CalculatedGraph calc, SubgraphFilter f) @safe
{
    FilteredSubgraph res;
    const g = &calc.graph;
    if (g.nodes.length == 0)
        return res;

    // Adjacency list of outgoing edges (`fromId` -> edge indices).
    size_t[][string] outAdj;
    int[string] inDeg;
    foreach (i, ref e; g.edges)
    {
        outAdj[e.fromId] ~= i;
        inDeg[e.toId] = inDeg.get(e.toId, 0) + 1;
    }

    // Determine traversal roots.
    string[] roots;
    if (f.focusNodeId.length && g.findNode(f.focusNodeId) !is null)
    {
        roots = [f.focusNodeId];
    }
    else
    {
        foreach (ref n; g.nodes)
        {
            if (n.isOwned || n.kind == NodeKind.localRepo || n.kind == NodeKind.antoraSite)
                roots ~= n.id;
        }
        if (roots.length == 0)
        {
            foreach (ref n; g.nodes)
                if (inDeg.get(n.id, 0) == 0)
                    roots ~= n.id;
        }
        if (roots.length == 0)
            roots ~= g.nodes[0].id;
    }

    // BFS traversal honoring `includeTransitive` and `maxDepth`.
    const int effectiveMaxDepth = f.includeTransitive ? f.maxDepth : 1;
    string[] queue;
    foreach (r; roots)
    {
        if ((r in res.depthByNode) is null)
        {
            res.depthByNode[r] = 0;
            queue ~= r;
        }
    }

    bool[size_t] includedEdges;
    size_t qi = 0;
    while (qi < queue.length)
    {
        auto cur = queue[qi++];
        const curDepth = res.depthByNode[cur];
        if (effectiveMaxDepth > 0 && curDepth >= effectiveMaxDepth)
            continue;
        auto edgeIdxPtr = cur in outAdj;
        if (edgeIdxPtr is null)
            continue;
        foreach (ei; *edgeIdxPtr)
        {
            const ref e = g.edges[ei];
            if (!f.includeTransitive && e.depthKind == EdgeDepthKind.transitive)
                continue;
            includedEdges[ei] = true;
            if ((e.toId in res.depthByNode) is null)
            {
                res.depthByNode[e.toId] = curDepth + 1;
                queue ~= e.toId;
            }
        }
    }

    // Count hidden transitive items for user feedback.
    foreach (i, ref e; g.edges)
        if ((i in includedEdges) is null && (e.depthKind == EdgeDepthKind.transitive || !f.includeTransitive))
            res.hiddenTransitiveEdges++;

    foreach (ref n; g.nodes)
    {
        if ((n.id in res.depthByNode) is null)
        {
            res.hiddenTransitiveNodes++;
            continue;
        }
        auto ev = n.id in calc.nodeEvals;
        if (ev !is null && !nodeMatchesQuery(n, *ev, f))
            continue;
        res.nodeIds ~= n.id;
    }

    // Keep edges whose endpoints are both visible.
    bool[string] visibleSet;
    foreach (id; res.nodeIds)
        visibleSet[id] = true;
    foreach (ei; includedEdges.keys)
    {
        const ref e = g.edges[ei];
        if ((e.fromId in visibleSet) !is null && (e.toId in visibleSet) !is null)
            res.edgeIndices ~= ei;
    }
    res.edgeIndices.sort();
    return res;
}

// ---------------------------------------------------------------------------
// Activity Log, Notification Emitter & Deep-Link Hook
// ---------------------------------------------------------------------------

/// Event kinds recorded in the Dependency Status Graph Activity Log.
enum ActivityEventKind : ubyte
{
    detected,
    bumpQueued,
    alertDismissed,
    alertMuted,
    resolved,
    deprecationLogged,
    scanCompleted,
}

string activityEventLabel(ActivityEventKind k) @safe pure nothrow
{
    final switch (k)
    {
    case ActivityEventKind.detected: return "Detected";
    case ActivityEventKind.bumpQueued: return "Bump queued";
    case ActivityEventKind.alertDismissed: return "Alert dismissed";
    case ActivityEventKind.alertMuted: return "Alert muted";
    case ActivityEventKind.resolved: return "Resolved";
    case ActivityEventKind.deprecationLogged: return "Deprecation logged";
    case ActivityEventKind.scanCompleted: return "Scan completed";
    }
}

/// One chronological record in the Dependency Activity Log.
struct ActivityLogEntry
{
    string id;
    string timestamp;
    ActivityEventKind kind;
    string nodeId;
    string nodeName;
    string depName;
    string status;
    string detail;
    string actor;
}

/// Append-only (capped) Activity Log store persisted to JSON under `~/.dev-center/`.
class DependencyActivityLog
{
    ActivityLogEntry[] entries;
    private size_t _seq;
    private size_t _maxEntries;

    this(size_t maxEntries = 500) @safe pure nothrow
    {
        _maxEntries = maxEntries;
    }

    ActivityLogEntry record(ActivityEventKind kind, string nodeId, string nodeName,
        string depName, string status, string detail, string actor = "devhome", string timestamp = "") @safe
    {
        _seq++;
        ActivityLogEntry e;
        e.id = format("act-%u", _seq);
        e.timestamp = timestamp.length ? timestamp : utcNowIso();
        e.kind = kind;
        e.nodeId = nodeId;
        e.nodeName = nodeName;
        e.depName = depName;
        e.status = status;
        e.detail = detail;
        e.actor = actor;
        entries = [e] ~ entries; // Newest first.
        if (_maxEntries > 0 && entries.length > _maxEntries)
            entries.length = _maxEntries;
        return e;
    }

    /// Return entries filtered to `nodeId` (preserving context from the graph view).
    ActivityLogEntry[] entriesForNode(string nodeId) const @safe pure
    {
        if (!nodeId.length)
            return entries.dup;
        ActivityLogEntry[] res;
        foreach (ref e; entries)
            if (e.nodeId == nodeId || e.depName == nodeId)
                res ~= e;
        return res;
    }

    /// Return entries filtered by optional node and event kind.
    ActivityLogEntry[] filter(string nodeId, bool filterByKind, ActivityEventKind kind) const @safe pure
    {
        ActivityLogEntry[] res;
        foreach (ref e; entries)
        {
            if (nodeId.length && e.nodeId != nodeId && e.depName != nodeId)
                continue;
            if (filterByKind && e.kind != kind)
                continue;
            res ~= e;
        }
        return res;
    }

    void save(string path) const @trusted
    {
        if (!path.length)
            return;
        auto parent = dirName(path);
        if (parent.length && !exists(parent))
            mkdirRecurse(parent);
        JSONValue[] arr;
        foreach (ref e; entries)
        {
            JSONValue o = JSONValue.emptyObject;
            o["id"] = JSONValue(e.id);
            o["timestamp"] = JSONValue(e.timestamp);
            o["kind"] = JSONValue(cast(int) e.kind);
            o["nodeId"] = JSONValue(e.nodeId);
            o["nodeName"] = JSONValue(e.nodeName);
            o["depName"] = JSONValue(e.depName);
            o["status"] = JSONValue(e.status);
            o["detail"] = JSONValue(e.detail);
            o["actor"] = JSONValue(e.actor);
            arr ~= o;
        }
        write(path, JSONValue(arr).toPrettyString());
    }

    bool load(string path) @trusted
    {
        if (!path.length || !exists(path))
            return false;
        try
        {
            auto root = parseJSON(readText(path));
            if (root.type != JSONType.array)
                return false;
            ActivityLogEntry[] loaded;
            foreach (ref o; root.array)
            {
                if (o.type != JSONType.object)
                    continue;
                ActivityLogEntry e;
                if (auto p = "id" in o) if (p.type == JSONType.string) e.id = p.str;
                if (auto p = "timestamp" in o) if (p.type == JSONType.string) e.timestamp = p.str;
                if (auto p = "kind" in o) if (p.type == JSONType.integer) e.kind = cast(ActivityEventKind) p.integer;
                if (auto p = "nodeId" in o) if (p.type == JSONType.string) e.nodeId = p.str;
                if (auto p = "nodeName" in o) if (p.type == JSONType.string) e.nodeName = p.str;
                if (auto p = "depName" in o) if (p.type == JSONType.string) e.depName = p.str;
                if (auto p = "status" in o) if (p.type == JSONType.string) e.status = p.str;
                if (auto p = "detail" in o) if (p.type == JSONType.string) e.detail = p.str;
                if (auto p = "actor" in o) if (p.type == JSONType.string) e.actor = p.str;
                loaded ~= e;
            }
            entries = loaded;
            _seq = loaded.length;
            return true;
        }
        catch (Exception)
        {
            return false;
        }
    }
}

/// Notification payload emitted when a dependency becomes outdated, transitively
/// stale, breaking, or broken — carrying a deep link back to the offending node.
struct DependencyNotification
{
    string id;
    string nodeId;
    string dependencyName;
    DepStatus status;
    string statusLabel;
    size_t impactedConsumerCount;
    string headline;
    string detail;
    string deepLinkRoute;
    string timestamp;
}

/// Parsed deep-link route targeting the Dependency Status Graph view.
struct DependencyDeepLink
{
    bool valid;
    string nodeId;
    bool includeTransitive;
    int maxDepth = 1;
    bool openActivityLog;
}

private string encodeQueryValue(string s) @safe pure
{
    string o;
    foreach (ch; s)
    {
        if (ch == '%') o ~= "%25";
        else if (ch == '&') o ~= "%26";
        else if (ch == '=') o ~= "%3D";
        else if (ch == ' ') o ~= "%20";
        else if (ch == '#') o ~= "%23";
        else if (ch == '+') o ~= "%2B";
        else o ~= ch;
    }
    return o;
}

private string decodeQueryValue(string s) @safe pure
{
    string o;
    for (size_t i = 0; i < s.length; i++)
    {
        if (s[i] == '%' && i + 2 < s.length)
        {
            auto hex = s[i + 1 .. i + 3];
            try
            {
                o ~= cast(char) to!ubyte(hex, 16);
                i += 2;
                continue;
            }
            catch (Exception)
            {
            }
        }
        o ~= s[i];
    }
    return o;
}

/// Format a canonical `devcentr://dependencies?...` deep-link route.
string formatDependencyDeepLink(string nodeId, bool includeTransitive = false,
    int maxDepth = 1, bool openActivityLog = false) @safe pure
{
    string url = "devcentr://dependencies?node=" ~ encodeQueryValue(nodeId)
        ~ "&transitive=" ~ (includeTransitive ? "1" : "0")
        ~ "&depth=" ~ to!string(maxDepth);
    if (openActivityLog)
        url ~= "&activity=1";
    return url;
}

/// Parse `devcentr://dependencies?...` or `vibrato://dependencies?...`.
DependencyDeepLink parseDependencyDeepLink(string uri) @safe pure
{
    DependencyDeepLink dl;
    auto s = uri.strip();
    string rest;
    if (s.startsWith("devcentr://dependencies"))
        rest = s[23 .. $];
    else if (s.startsWith("vibrato://dependencies"))
        rest = s[22 .. $];
    else
        return dl;

    dl.valid = true;
    if (rest.startsWith("/"))
        rest = rest[1 .. $];
    auto q = rest.indexOf('?');
    string pathPart = q >= 0 ? rest[0 .. q] : rest;
    string queryPart = q >= 0 ? rest[q + 1 .. $] : "";

    if (pathPart.length)
        dl.nodeId = decodeQueryValue(pathPart);

    if (queryPart.length)
    {
        foreach (kv; queryPart.split('&'))
        {
            auto eq = kv.indexOf('=');
            if (eq <= 0)
                continue;
            auto k = kv[0 .. eq].toLower();
            auto v = decodeQueryValue(kv[eq + 1 .. $]);
            if (k == "node")
                dl.nodeId = v;
            else if (k == "transitive")
                dl.includeTransitive = (v == "1" || v.toLower() == "true");
            else if (k == "depth")
            {
                try
                    dl.maxDepth = to!int(v);
                catch (Exception)
                    dl.maxDepth = 1;
            }
            else if (k == "activity")
                dl.openActivityLog = (v == "1" || v.toLower() == "true");
        }
    }
    return dl;
}

/// Emit DevHome notification payloads for all non-current, non-muted nodes.
/// Optionally records `detected` events into `log`.
DependencyNotification[] emitDependencyNotifications(const ref CalculatedGraph calc,
    DependencyActivityLog log = null, string nowIso = "") @safe
{
    DependencyNotification[] outList;
    const stamp = nowIso.length ? nowIso : utcNowIso();
    size_t idx = 0;

    foreach (ref n; calc.graph.nodes)
    {
        auto evPtr = n.id in calc.nodeEvals;
        if (evPtr is null || evPtr.muted || evPtr.status == DepStatus.current)
            continue;
        idx++;
        const needTransitive = (evPtr.status == DepStatus.transitivelyOutdated);
        DependencyNotification notif;
        notif.id = format("dep-notif-%u", idx);
        notif.nodeId = n.id;
        notif.dependencyName = n.name.length ? n.name : n.id;
        notif.status = evPtr.status;
        notif.statusLabel = depStatusLabel(evPtr.status);
        notif.impactedConsumerCount = evPtr.consumerCount;
        notif.deepLinkRoute = formatDependencyDeepLink(n.id, needTransitive, needTransitive ? 2 : 1, false);
        notif.timestamp = stamp;
        notif.headline = format("%s %s — %s (%u consumer%s impacted)",
            depStatusSymbol(evPtr.status),
            notif.dependencyName,
            notif.statusLabel,
            notif.impactedConsumerCount,
            notif.impactedConsumerCount == 1 ? "" : "s");
        notif.detail = evPtr.statusReason.length ? evPtr.statusReason : evPtr.pinnedVsLatest;
        outList ~= notif;

        if (log !is null)
        {
            log.record(ActivityEventKind.detected, n.id, notif.dependencyName,
                notif.dependencyName, depStatusWireName(evPtr.status),
                notif.detail, "calculator", stamp);
        }
    }

    // Sort highest severity first, then highest consumer impact.
    outList.sort!((a, b) {
        if (depStatusRank(a.status) != depStatusRank(b.status))
            return depStatusRank(a.status) > depStatusRank(b.status);
        return a.impactedConsumerCount > b.impactedConsumerCount;
    });
    return outList;
}

private bool startsWith(string s, string prefix) @safe @nogc pure nothrow
{
    return s.length >= prefix.length && s[0 .. prefix.length] == prefix;
}

unittest
{
    // Build synthetic chain: hub -> facto-stack -> nav-typology -> core-lib (outdated)
    // Plus broken-app -> missing-lib (missing ref) and conflict-a/b on shared major conflict.
    DependencyGraph g;
    g.upsertNode(GraphNode("repo:hub", "dev-centr/docs", "dev-centr", "antora", NodeKind.antoraSite, "", "", "1.0.0", "1.0.0", "", true));
    g.upsertNode(GraphNode("pack:facto-stack", "facto-stack", "antora-supplemental", "npm", NodeKind.composePack, "", "", "0.5.19", "0.5.19", "", true, true));
    g.upsertNode(GraphNode("repo:nav-typology", "nav-typology", "antora-supplemental", "npm", NodeKind.remoteRepo, "", "", "0.1.12", "0.1.13"));
    g.upsertNode(GraphNode("pkg:npm:core-lib", "core-lib", "", "npm", NodeKind.registryPackage, "", "", "1.2.0", "2.0.0"));
    g.upsertNode(GraphNode("repo:broken-app", "broken-app", "dev-centr", "dub", NodeKind.localRepo, "", "", "0.1.0", "0.1.0", "", true, false, true, "unit test failed"));
    g.upsertNode(GraphNode("pkg:dub:leaf-ok", "leaf-ok", "", "dub", NodeKind.registryPackage, "", "", "1.0.0", "1.0.0"));

    GraphEdge e1; e1.fromId = "repo:hub"; e1.toId = "pack:facto-stack"; e1.targetLabel = "facto-stack"; e1.pinnedSpec = "main"; e1.isRollingRef = true; e1.kind = DepKind.pack; e1.depthKind = EdgeDepthKind.direct; e1.sourceFile = "antora-playbook.yml";
    GraphEdge e2; e2.fromId = "pack:facto-stack"; e2.toId = "repo:nav-typology"; e2.targetLabel = "nav-typology"; e2.pinnedSpec = "v0.1.12"; e2.resolvedVersion = "v0.1.12"; e2.kind = DepKind.gitPin; e2.depthKind = EdgeDepthKind.transitive; e2.sourceFile = "package.json";
    GraphEdge e3; e3.fromId = "repo:nav-typology"; e3.toId = "pkg:npm:core-lib"; e3.targetLabel = "core-lib"; e3.pinnedSpec = "1.2.0"; e3.resolvedVersion = "1.2.0"; e3.kind = DepKind.registry; e3.depthKind = EdgeDepthKind.transitive; e3.sourceFile = "package.json";
    GraphEdge e4; e4.fromId = "repo:hub"; e4.toId = "pkg:dub:leaf-ok"; e4.targetLabel = "leaf-ok"; e4.pinnedSpec = "1.0.0"; e4.resolvedVersion = "1.0.0"; e4.kind = DepKind.registry; e4.depthKind = EdgeDepthKind.direct; e4.sourceFile = "dub.sdl";
    g.addEdge(e1);
    g.addEdge(e2);
    g.addEdge(e3);
    g.addEdge(e4);

    // SemVer checks.
    assert(parseSemVer("mermaid-client-v0.2.2").patch == 2);
    assert(isCompatibleUpdate(parseSemVer("0.1.12"), parseSemVer("0.1.13")));
    assert(isBreakingUpdate(parseSemVer("0.1.12"), parseSemVer("0.2.0")));
    assert(isBreakingUpdate(parseSemVer("1.2.0"), parseSemVer("2.0.0")));

    // Status calculation & transitive propagation.
    auto calc = evaluateGraph(g);
    assert(calc.nodeEvals["repo:broken-app"].status == DepStatus.broken);
    assert(calc.nodeEvals["repo:nav-typology"].status == DepStatus.breakingAvailable);
    assert(calc.nodeEvals["pack:facto-stack"].status == DepStatus.outdated);
    assert(calc.nodeEvals["repo:hub"].status == DepStatus.transitivelyOutdated);
    assert(calc.nodeEvals["pkg:dub:leaf-ok"].status == DepStatus.current);
    assert(calc.nodeEvals["repo:nav-typology"].consumerCount == 2);

    // Ripple closure: nav-typology -> facto-stack (versionBump) -> hub (rollingRefresh).
    auto ripple = computeRippleClosure(calc, "repo:nav-typology");
    assert(ripple.impactedNodeIds.length == 2);
    assert(ripple.bumpCount == 1);
    assert(ripple.rollingRefreshCount == 1);
    assert(ripple.hops[0].toId == "pack:facto-stack" && ripple.hops[0].action == RippleAction.versionBump);
    assert(ripple.hops[1].toId == "repo:hub" && ripple.hops[1].action == RippleAction.rollingRefresh);

    // Direct-only default hides transitive edges & deeper nodes.
    SubgraphFilter directFilter; // includeTransitive defaults to false
    assert(!directFilter.includeTransitive);
    auto sDirect = filterGraphByDepth(calc, directFilter);
    assert(!sDirect.nodeIds.canFind("repo:nav-typology"));
    assert(!sDirect.nodeIds.canFind("pkg:npm:core-lib"));
    assert(sDirect.nodeIds.canFind("repo:hub"));
    assert(sDirect.nodeIds.canFind("pkg:dub:leaf-ok"));
    assert(sDirect.hiddenTransitiveEdges >= 2);

    // Depth limits with transitive enabled: 1, 2, 3, and 0 (All).
    auto sD1 = filterGraphByDepth(calc, SubgraphFilter(true, 1, "repo:hub"));
    assert(sD1.nodeIds.canFind("pack:facto-stack"));
    assert(!sD1.nodeIds.canFind("repo:nav-typology"));

    auto sD2 = filterGraphByDepth(calc, SubgraphFilter(true, 2, "repo:hub"));
    assert(sD2.nodeIds.canFind("repo:nav-typology"));
    assert(!sD2.nodeIds.canFind("pkg:npm:core-lib"));

    auto sD3 = filterGraphByDepth(calc, SubgraphFilter(true, 3, "repo:hub"));
    assert(sD3.nodeIds.canFind("pkg:npm:core-lib"));

    auto sAll = filterGraphByDepth(calc, SubgraphFilter(true, 0, "repo:hub"));
    assert(sAll.nodeIds.canFind("pkg:npm:core-lib"));

    // Activity log + notification emitter + deep-link round-trip.
    auto actLog = new DependencyActivityLog();
    auto notifs = emitDependencyNotifications(calc, actLog, "2026-12-30T04:30:00Z");
    assert(notifs.length >= 4);
    assert(notifs[0].status == DepStatus.broken);
    auto dlParsed = parseDependencyDeepLink(notifs[0].deepLinkRoute);
    assert(dlParsed.valid && dlParsed.nodeId == notifs[0].nodeId);
    assert(actLog.entriesForNode("repo:hub").length == 1);
}
