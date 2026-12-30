/**
 * Interactive Dependency Status Graph UI (`modules.dependency_graph.view`).
 *
 * Implements:
 * - Dedicated top-bar Activity Log button (preserves node filter context).
 * - Direct vs. Transitive split (transitive dependencies OFF by default).
 * - Live depth limit selector (`1`, `2`, `3`, `All`) when transitive is ON.
 * - Accessible status encoding (shape-coded `StatusIcon` + text badge/glyph, never color alone).
 * - Layered graph canvas + interactive Node Inspector panel (pinned vs latest,
 *   upstream causes, downstream ripple closure, upstream deprecation badges,
 *   and safe actions: open repo, queue bump, inspect breakage, mute/snooze).
 * - Notification emitter drawer with deep-link routing back to the focused node.
 */
module modules.dependency_graph.view;

import dui;
import dui.icons_lucide : lucideActivity, lucideExternalLink, lucideFolderOpen,
    lucideLayers, lucideLink, lucideRefreshCw, lucideShield;
import modules.dependency_graph.calculator;
import modules.dependency_graph.deprecations;
import modules.dependency_graph.modeler;
import modules.infra.os_open : openPath, openUrlInBrowser;
import std.algorithm : canFind, max, min;
import std.conv : to;
import std.format : format;
import std.path : buildPath;
import std.string : strip, toLower;
import ui.context;
import ui.kit;
import ui.modal;

private UiStatus depToUiStatus(DepStatus s) @safe pure nothrow
{
    final switch (s)
    {
    case DepStatus.current: return UiStatus.success;
    case DepStatus.outdated: return UiStatus.warning;
    case DepStatus.transitivelyOutdated: return UiStatus.info;
    case DepStatus.breakingAvailable: return UiStatus.warning;
    case DepStatus.broken: return UiStatus.error;
    }
}

private BadgeVariant depToBadgeVariant(DepStatus s) @safe pure nothrow
{
    final switch (s)
    {
    case DepStatus.current: return BadgeVariant.secondary;
    case DepStatus.outdated: return BadgeVariant.accent;
    case DepStatus.transitivelyOutdated: return BadgeVariant.outline;
    case DepStatus.breakingAvailable: return BadgeVariant.destructive;
    case DepStatus.broken: return BadgeVariant.destructive;
    }
}

/// Interactive DevHome panel for the cross-repo Dependency Status Graph.
class DependencyStatusPanel
{
    private string _dataRoot;
    private string delegate() @trusted _getCodeRoot;
    private void delegate(size_t attentionCount) @trusted _onAttentionChanged;

    private CalculatedGraph _calc;
    private bool _hasGraph;
    private bool _scanning;
    private string _statusLine;
    private string _error;

    private SubgraphFilter _filter; // includeTransitive defaults to false!
    private size_t _depthChipIdx = 0; // 0->"1", 1->"2", 2->"3", 3->"All" (0)
    private size_t _statusChipIdx = 0;
    private State!string _search;
    private string _selectedNodeId;
    private bool[string] _mutedNodes;
    private DependencyActivityLog _activityLog;
    private DependencyNotification[] _notifications;
    private string _activityContextNodeId;

    static immutable string[] depthLabels = ["1", "2", "3", "All"];
    static immutable int[] depthValues = [1, 2, 3, 0];
    static immutable string[] statusChipLabels = ["All", "Issues", "Broken", "Outdated", "Transitive", "Deprecations"];
    static immutable string[] statusChipKeys = ["", "issues", "broken", "outdated", "transitive", "deprecations"];

    this(
        string dataRoot,
        string delegate() @trusted getCodeRoot,
        void delegate(size_t attentionCount) @trusted onAttentionChanged = null
    ) @trusted
    {
        _dataRoot = dataRoot;
        _getCodeRoot = getCodeRoot;
        _onAttentionChanged = onAttentionChanged;
        _activityLog = new DependencyActivityLog();
        _activityLog.load(activityStorePath());
        _filter.includeTransitive = false; // Explicitly OFF by default.
        _filter.maxDepth = 1;
        loadCachedGraph();
    }

    private string activityStorePath() const @safe pure
    {
        return _dataRoot.length ? buildPath(_dataRoot, "dependency-activity.json") : "";
    }

    private string cacheStorePath() const @safe pure
    {
        return _dataRoot.length ? defaultGraphCachePath(_dataRoot) : "";
    }

    private void loadCachedGraph() @trusted
    {
        DependencyGraph cached;
        if (loadGraphCache(cacheStorePath(), cached))
        {
            applyGraph(cached, false);
            _statusLine = format("Loaded cached graph (%u node(s), %u edge(s)).",
                cached.nodes.length, cached.edges.length);
        }
    }

    private void applyGraph(const ref DependencyGraph g, bool logScan) @trusted
    {
        _calc = evaluateGraph(g, _mutedNodes);
        _hasGraph = true;
        _notifications = emitDependencyNotifications(_calc, logScan ? _activityLog : null);
        if (logScan)
        {
            _activityLog.record(ActivityEventKind.scanCompleted, "", "Workspace",
                "", "ok",
                format("Scanned %u node(s), %u edge(s); %u notification(s).",
                    g.nodes.length, g.edges.length, _notifications.length),
                "scanner");
            _activityLog.save(activityStorePath());
        }
        if (!_selectedNodeId.length && g.nodes.length > 0)
            _selectedNodeId = pickDefaultSelectedNode();
        notifyAttention();
    }

    private string pickDefaultSelectedNode() const @safe pure nothrow
    {
        if (_calc.brokenNodeIds.length)
            return _calc.brokenNodeIds[0];
        if (_calc.breakingNodeIds.length)
            return _calc.breakingNodeIds[0];
        if (_calc.outdatedNodeIds.length)
            return _calc.outdatedNodeIds[0];
        if (_calc.transitiveOutdatedNodeIds.length)
            return _calc.transitiveOutdatedNodeIds[0];
        return _calc.graph.nodes.length ? _calc.graph.nodes[0].id : "";
    }

    private void notifyAttention() @trusted
    {
        if (_onAttentionChanged is null)
            return;
        const n = _calc.brokenNodeIds.length + _calc.breakingNodeIds.length
            + _calc.outdatedNodeIds.length;
        _onAttentionChanged(n);
    }

    /// Expose read-only state for callers and tests.
    ref const(CalculatedGraph) calculatedGraph() const @safe pure nothrow
    {
        return _calc;
    }

    bool includeTransitive() const @safe pure nothrow
    {
        return _filter.includeTransitive;
    }

    int maxDepth() const @safe pure nothrow
    {
        return _filter.maxDepth;
    }

    string selectedNodeId() const @safe pure nothrow
    {
        return _selectedNodeId;
    }

    const(DependencyNotification)[] notifications() const @safe pure nothrow
    {
        return _notifications;
    }

    DependencyActivityLog activityLog() @safe pure nothrow
    {
        return _activityLog;
    }

    void setIncludeTransitive(bool on) @trusted
    {
        _filter.includeTransitive = on;
        uiRebuild();
    }

    void setMaxDepth(int depth) @trusted
    {
        _filter.maxDepth = depth;
        foreach (i, v; depthValues)
            if (v == depth)
                _depthChipIdx = i;
        uiRebuild();
    }

    /// Select and focus a node (used by clicks and notification deep links).
    void focusNode(string nodeId) @trusted
    {
        _selectedNodeId = nodeId;
        uiRebuild();
    }

    /// Apply a `devcentr://dependencies?...` deep link to this view.
    bool handleDeepLink(string uri) @trusted
    {
        auto dl = parseDependencyDeepLink(uri);
        if (!dl.valid)
            return false;
        _filter.includeTransitive = dl.includeTransitive;
        setMaxDepth(dl.maxDepth);
        if (dl.nodeId.length)
            _selectedNodeId = dl.nodeId;
        if (dl.openActivityLog)
            openActivityLogModal(_selectedNodeId);
        uiRebuild();
        return true;
    }

    /// Trigger a background workspace scan of `CODE_ROOT`.
    void startScanAsync() @trusted
    {
        if (_scanning)
            return;
        _scanning = true;
        _error = null;
        _statusLine = "Scanning workspace manifests, lockfiles, playbooks, and deprecation ledgers…";
        uiRebuild();

        const root = _getCodeRoot !is null ? _getCodeRoot() : `Z:\code`;
        const cachePath = cacheStorePath();
        DependencyGraph scanned;
        runAsync("dependency-graph-scan", () @trusted {
            scanned = buildWorkspaceDependencyGraph(root, true);
            if (cachePath.length)
                saveGraphCache(scanned, cachePath);
        }, (string err) @trusted {
            _scanning = false;
            if (err.length)
            {
                _error = err;
                _statusLine = "Dependency scan failed.";
            }
            else
            {
                applyGraph(scanned, true);
                _statusLine = format("Scanned %u node(s) and %u edge(s) under %s.",
                    scanned.nodes.length, scanned.edges.length, root);
            }
            uiRebuild();
        });
    }

    version (unittest)
    {
        void loadCalculatedGraphForTest(CalculatedGraph calc) @trusted
        {
            _calc = calc;
            _hasGraph = true;
            _notifications = emitDependencyNotifications(_calc, _activityLog);
            if (!_selectedNodeId.length)
                _selectedNodeId = pickDefaultSelectedNode();
        }
    }

    private void syncFilterFromUi() @safe pure nothrow
    {
        _filter.searchQuery = _search.value;
        if (_statusChipIdx == 1)
        {
            _filter.issuesOnly = true;
            _filter.statusFilter = "";
        }
        else if (_statusChipIdx > 1 && _statusChipIdx < statusChipKeys.length)
        {
            _filter.issuesOnly = false;
            _filter.statusFilter = statusChipKeys[_statusChipIdx];
        }
        else
        {
            _filter.issuesOnly = false;
            _filter.statusFilter = "";
        }
    }

    private void queueBumpForNode(string nodeId) @trusted
    {
        auto n = _calc.graph.findNode(nodeId);
        const name = n !is null ? n.name : nodeId;
        const ripple = computeRippleClosure(_calc, nodeId);
        const detail = format(
            "Queued explicit bump review for %s (%u downstream hop(s): %u bump, %u rolling refresh, %u rebuild). No automatic recursive edits were applied.",
            name, ripple.impactedNodeIds.length, ripple.bumpCount,
            ripple.rollingRefreshCount, ripple.rebuildCount);
        _activityLog.record(ActivityEventKind.bumpQueued, nodeId, name, name, "queued", detail, "user");
        _activityLog.save(activityStorePath());
        _statusLine = "Queued bump review for " ~ name ~ " (logged to Activity Log).";
        uiMessage("Bump Queued (Controlled)", detail);
        uiRebuild();
    }

    private void toggleMuteNode(string nodeId) @trusted
    {
        auto n = _calc.graph.findNode(nodeId);
        const name = n !is null ? n.name : nodeId;
        const nextMuted = !_mutedNodes.get(nodeId, false);
        _mutedNodes[nodeId] = nextMuted;
        _calc = evaluateGraph(_calc.graph, _mutedNodes);
        _notifications = emitDependencyNotifications(_calc);
        _activityLog.record(nextMuted ? ActivityEventKind.alertMuted : ActivityEventKind.detected,
            nodeId, name, name, nextMuted ? "muted" : "unmuted",
            nextMuted ? "Snoozed dependency alerts for this node." : "Re-enabled dependency alerts for this node.",
            "user");
        _activityLog.save(activityStorePath());
        notifyAttention();
        uiRebuild();
    }

    private void updateDeprecationStatusForNode(const ref GraphNode n, string entryKey, DeprecationStatus nextStatus) @trusted
    {
        if (n.localPath.length)
            markDeprecationStatus(n.localPath, entryKey, nextStatus);
        foreach (ref gn; _calc.graph.nodes)
        {
            if (gn.id == n.id)
            {
                foreach (ref d; gn.deprecations)
                    if (d.key() == entryKey)
                        d.status = nextStatus;
            }
        }
        _calc = evaluateGraph(_calc.graph, _mutedNodes);
        _activityLog.record(
            nextStatus == DeprecationStatus.resolved ? ActivityEventKind.resolved : ActivityEventKind.deprecationLogged,
            n.id, n.name, entryKey, deprecationStatusWireName(nextStatus),
            "Updated upstream deprecation status to " ~ deprecationStatusLabel(nextStatus) ~ ".",
            "user");
        _activityLog.save(activityStorePath());
        uiRebuild();
    }

    private ClickHandler makeNodeSelectClick(string nodeId) @trusted
    {
        return () @trusted {
            _selectedNodeId = nodeId;
            uiRebuild();
        };
    }

    private ClickHandler makeNotificationClick(DependencyNotification notif) @trusted
    {
        return () @trusted {
            closeModal();
            handleDeepLink(notif.deepLinkRoute);
        };
    }

    /// Open the Activity Log modal, optionally preserving focus on `contextNodeId`.
    void openActivityLogModal(string contextNodeId = "") @trusted
    {
        _activityContextNodeId = contextNodeId;
        bool scopedToNode = contextNodeId.length > 0;
        size_t kindIdx = 0; // 0=All, 1=Detected, 2=Bumps, 3=Muted/Dismissed, 4=Resolved, 5=Deprecations
        auto logRef = _activityLog;
        auto panelRef = this;

        pushModal(new FnModal("Dependency Activity Log", () @trusted {
            static immutable const(char)[][] kindTabs = ["All", "Detected", "Bumps", "Dismissed/Muted", "Resolved", "Deprecations"];
            Widget[] headKids;
            if (contextNodeId.length)
            {
                auto ctxNode = panelRef._calc.graph.findNode(contextNodeId);
                const ctxLabel = ctxNode !is null ? ctxNode.name : contextNodeId;
                headKids ~= Badge("Context: " ~ ctxLabel, BadgeVariant.accent);
                headKids ~= StyledButton(scopedToNode ? "Show all events" : "Filter to " ~ ctxLabel,
                    ButtonVariant.bordered, () @trusted {
                        scopedToNode = !scopedToNode;
                        uiRebuild();
                    });
                headKids ~= StyledButton("Return to node", ButtonVariant.plain, () @trusted {
                    closeModal();
                    panelRef.focusNode(contextNodeId);
                });
            }
            else
            {
                headKids ~= Muted("Showing all dependency detections, queued bumps, dismissals, and resolutions.");
            }

            ActivityLogEntry[] items;
            foreach (ref e; logRef.entries)
            {
                if (scopedToNode && contextNodeId.length && e.nodeId != contextNodeId && e.depName != contextNodeId)
                    continue;
                if (kindIdx == 1 && e.kind != ActivityEventKind.detected) continue;
                if (kindIdx == 2 && e.kind != ActivityEventKind.bumpQueued) continue;
                if (kindIdx == 3 && e.kind != ActivityEventKind.alertDismissed && e.kind != ActivityEventKind.alertMuted) continue;
                if (kindIdx == 4 && e.kind != ActivityEventKind.resolved) continue;
                if (kindIdx == 5 && e.kind != ActivityEventKind.deprecationLogged) continue;
                items ~= e;
            }

            Widget[] rows;
            foreach (ref e; items)
            {
                Widget[] actionRow;
                if (e.nodeId.length)
                {
                    const nid = e.nodeId;
                    actionRow ~= Btn("Focus node", () @trusted {
                        closeModal();
                        panelRef.focusNode(nid);
                    }, ButtonVariant.plain);
                }
                rows ~= Card(
                    HStack(
                        Badge(activityEventLabel(e.kind), BadgeVariant.secondary),
                        Label(e.nodeName.length ? e.nodeName : "Workspace", LabelStyle.headline),
                        Spacer(),
                        Label(e.timestamp, LabelStyle.caption)
                    ).spacing(8).alignItems(AlignItems.Center).width(Length.percent(100)),
                    Label(e.detail, LabelStyle.secondary).wrap(true).width(Length.percent(100)),
                    actionRow.length ? HStack(actionRow).spacing(6).alignItems(AlignItems.Center) : Container().height(0)
                );
            }
            if (!rows.length)
                rows ~= Muted("No Activity Log entries match the current filter.");

            return Col(
                HStack(headKids).spacing(8).alignItems(AlignItems.Center).flexWrap(FlexWrap.Wrap).width(Length.percent(100)),
                Chips(cast(const(char)[][]) kindTabs, kindIdx, (size_t i) @trusted {
                    kindIdx = i;
                    uiRebuild();
                }),
                LongCol(rows, 8)
            ).spacing(12);
        }));
    }

    private void openNotificationsModal() @trusted
    {
        auto panelRef = this;
        pushModal(new FnModal("Dependency Notifications", () @trusted {
            Widget[] rows;
            foreach (ref notif; panelRef._notifications)
            {
                const nCopy = notif;
                rows ~= Card(
                    HStack(
                        StatusIcon(depToUiStatus(nCopy.status), 16),
                        Label(nCopy.dependencyName, LabelStyle.headline),
                        Badge(nCopy.statusLabel, depToBadgeVariant(nCopy.status)),
                        Spacer(),
                        Label(format("%u consumer(s)", nCopy.impactedConsumerCount), LabelStyle.caption)
                    ).spacing(8).alignItems(AlignItems.Center).width(Length.percent(100)),
                    Label(nCopy.detail, LabelStyle.secondary).wrap(true).width(Length.percent(100)),
                    HStack(
                        Label(nCopy.deepLinkRoute, LabelStyle.caption).wrap(true).flexGrow(1),
                        PrimaryBtn("Open in graph", panelRef.makeNotificationClick(nCopy))
                    ).spacing(8).alignItems(AlignItems.Center).width(Length.percent(100))
                );
            }
            if (!rows.length)
                rows ~= Alert("All clear", "No active outdated, transitively outdated, breaking, or broken dependency notifications.", AlertVariant.success);
            return LongCol(rows, 8);
        }));
    }

    private void openBreakageModal(const ref GraphNode n, const ref NodeEval ev) @trusted
    {
        string[] details;
        details ~= "Node: " ~ n.name ~ " (" ~ n.id ~ ")";
        details ~= "Status: " ~ depStatusSymbol(ev.status) ~ " " ~ depStatusLabel(ev.status);
        if (ev.statusReason.length)
            details ~= "Reason: " ~ ev.statusReason;
        if (n.hasRecordedFailure && n.failureDetail.length)
            details ~= "Failure log: " ~ n.failureDetail;
        foreach (i, ref e; _calc.graph.edges)
        {
            if (e.fromId == n.id && _calc.edgeEvals[i].status != DepStatus.current)
            {
                details ~= format("• %s (%s) — %s", e.targetLabel, e.sourceFile, _calc.edgeEvals[i].reason);
            }
        }
        uiMessage("Inspect Breakage & Issues", details.length ? joinLines(details) : "No breakage details recorded.");
    }

    private static string joinLines(const(string)[] lines) @safe pure
    {
        string res;
        foreach (i, l; lines)
        {
            if (i > 0)
                res ~= "\n";
            res ~= l;
        }
        return res;
    }

    private Widget buildNodeCard(const ref GraphNode n, const ref NodeEval ev, int depth, bool selected) @trusted
    {
        Widget[] tags = [
            Badge(depStatusSymbol(ev.status) ~ " " ~ depStatusLabel(ev.status), depToBadgeVariant(ev.status)),
            Badge(n.ecosystem.length ? n.ecosystem : "local", BadgeVariant.outline),
        ];
        if (depth >= 0)
            tags ~= Badge(format("D%d", depth), BadgeVariant.secondary);
        if (ev.openDeprecationCount > 0)
            tags ~= Badge(format("%u depr.", ev.openDeprecationCount), BadgeVariant.destructive);
        if (ev.muted)
            tags ~= Badge("Muted", BadgeVariant.outline);

        auto cardInner = VStack(
            HStack(
                StatusIcon(depToUiStatus(ev.status), 16),
                Label(n.name.length ? n.name : n.id, LabelStyle.headline).wrap(true).flexGrow(1),
                Label(format("%u downstream", ev.consumerCount), LabelStyle.caption)
            ).spacing(8).alignItems(AlignItems.Center).width(Length.percent(100)),
            HStack(tags).spacing(6).alignItems(AlignItems.Center).flexWrap(FlexWrap.Wrap).width(Length.percent(100)),
            Label(ev.pinnedVsLatest, LabelStyle.secondary).wrap(true).width(Length.percent(100))
        ).spacing(6).padding(10).alignItems(AlignItems.Stretch).width(Length.percent(100))
            .focusable(true).focusKey("dep:node:" ~ n.id).cursor(CursorShape.Pointer)
            .onClick(makeNodeSelectClick(n.id));

        return hintSurface(cardInner, selected ? SurfaceRole.listRowSelected : SurfaceRole.card, true, 8f);
    }

    private Widget buildRippleBar(const ref FilteredSubgraph sub) @trusted
    {
        // Compact painted mini-topology strip showing tier node counts & directed flow arrows.
        int[4] tierCounts;
        foreach (id; sub.nodeIds)
        {
            const d = sub.depthByNode.get(id, 0);
            const bucket = d >= 3 ? 3 : max(0, d);
            tierCounts[bucket]++;
        }
        const counts = tierCounts;
        auto bar = Container().width(Length.percent(100)).height(52f);
        bar = hintCustomPaint(bar, (ref DisplayList list, const ref ThemeTokens tokens,
            float x, float y, float w, float h) @safe {
            const c = tokens.colors;
            const activeTiers = _filter.includeTransitive ? (_filter.maxDepth == 0 ? 4 : min(4, _filter.maxDepth + 1)) : 2;
            const float stepW = w / max(1, activeTiers);
            const float midY = y + h * 0.5f;
            foreach (t; 0 .. activeTiers)
            {
                const float bx = x + t * stepW + 6f;
                const float bw = max(44f, stepW - 22f);
                list.fillRoundedRect(bx, y + 6f, bw, h - 12f, 6f,
                    counts[t] > 0 ? c.mutedBackground : c.windowBackground);
                list.strokeRoundedRect(bx, y + 6f, bw, h - 12f, 6f,
                    counts[t] > 0 ? c.accent : c.controlBorder, 1f);
                if (t + 1 < activeTiers)
                {
                    const float ax1 = bx + bw + 2f;
                    const float ax2 = bx + stepW - 8f;
                    list.line(ax1, midY, ax2, midY, 1.5f, c.secondaryLabel);
                    list.line(ax2 - 4f, midY - 4f, ax2, midY, 1.5f, c.secondaryLabel);
                    list.line(ax2 - 4f, midY + 4f, ax2, midY, 1.5f, c.secondaryLabel);
                }
            }
        });
        string summary = format("Tier counts — D0 (Root): %d   D1 (Direct): %d", counts[0], counts[1]);
        if (_filter.includeTransitive)
            summary ~= format("   D2: %d   D3+: %d", counts[2], counts[3]);
        return VStack(bar, Label(summary, LabelStyle.caption).wrap(true).width(Length.percent(100)))
            .spacing(4).alignItems(AlignItems.Stretch).width(Length.percent(100));
    }

    private Widget buildInspector(float paneW) @trusted
    {
        if (!_hasGraph || !_selectedNodeId.length)
            return Card(Muted("Select a node in the dependency graph to inspect versions, ripple closure, and upstream deprecations."));

        auto nPtr = _calc.graph.findNode(_selectedNodeId);
        auto evPtr = _selectedNodeId in _calc.nodeEvals;
        if (nPtr is null || evPtr is null)
            return Card(Muted("Selected node is no longer present in the graph."));

        const n = *nPtr;
        const ev = *evPtr;
        const wrapW = wrapInPane(paneW, 32f);

        Widget[] kids = [
            HStack(
                StatusIcon(depToUiStatus(ev.status), 18),
                Label(n.name.length ? n.name : n.id, LabelStyle.title3).wrap(true).flexGrow(1),
            ).spacing(8).alignItems(AlignItems.Center).width(Length.percent(100)),
            HStack(
                Badge(depStatusSymbol(ev.status) ~ " " ~ depStatusLabel(ev.status), depToBadgeVariant(ev.status)),
                Badge(nodeKindName(n.kind), BadgeVariant.outline),
                Badge(n.ecosystem.length ? n.ecosystem : "local", BadgeVariant.secondary),
            ).spacing(6).alignItems(AlignItems.Center).flexWrap(FlexWrap.Wrap).width(Length.percent(100)),
        ];

        if (ev.statusReason.length)
            kids ~= Para(ev.statusReason, LabelStyle.secondary, wrapW);
        kids ~= KeyValue("Version:", ev.pinnedVsLatest);
        if (n.localPath.length)
            kids ~= Para("Path: " ~ n.localPath, LabelStyle.caption, wrapW);
        else if (n.repoUrl.length)
            kids ~= Para("Remote: " ~ n.repoUrl, LabelStyle.caption, wrapW);

        // Safe actions strip.
        Act[] acts;
        if (n.localPath.length || n.repoUrl.length)
        {
            acts ~= Act("Open repo", () @trusted {
                if (n.localPath.length)
                    openPath(n.localPath);
                else
                    openUrlInBrowser(n.repoUrl);
            });
        }
        acts ~= Act("Queue bump", () @trusted { queueBumpForNode(n.id); }, ButtonVariant.accent);
        acts ~= Act("Inspect breakage", () @trusted { openBreakageModal(n, ev); });
        acts ~= Act(ev.muted ? "Unmute" : "Mute / Snooze", () @trusted { toggleMuteNode(n.id); });
        acts ~= Act("Node Activity Log", () @trusted { openActivityLogModal(n.id); });
        acts ~= Act("Copy deep link", () @trusted {
            const link = formatDependencyDeepLink(n.id, _filter.includeTransitive, _filter.maxDepth, false);
            uiSetClipboard(link);
            _statusLine = "Copied deep link: " ~ link;
            uiRebuild();
        });
        kids ~= Actions(acts);

        // Upstream causes.
        kids ~= Separator();
        kids ~= Label("Upstream causes", LabelStyle.headline);
        if (ev.upstreamCauses.length)
        {
            Widget[] uRows;
            foreach (uid; ev.upstreamCauses)
            {
                auto un = _calc.graph.findNode(uid);
                auto uev = uid in _calc.nodeEvals;
                const uLabel = un !is null ? un.name : uid;
                const uStatus = uev !is null ? uev.status : DepStatus.current;
                uRows ~= TextRow(depStatusSymbol(uStatus) ~ " " ~ uLabel ~ " (" ~ depStatusLabel(uStatus) ~ ")",
                    false, makeNodeSelectClick(uid), LabelStyle.secondary);
            }
            kids ~= LongCol(uRows, 2);
        }
        else
            kids ~= Muted("No upstream staleness or breakage detected.", wrapW);

        // Downstream ripple closure (controlled analysis, NOT blind auto-bump).
        auto ripple = computeRippleClosure(_calc, n.id, _filter.includeTransitive ? _filter.maxDepth : 0);
        kids ~= Separator();
        kids ~= Label(format("Downstream ripple closure (%u hop(s))", ripple.hops.length), LabelStyle.headline);
        if (ripple.hops.length)
        {
            kids ~= Muted(format("%u version bump(s) · %u rolling refresh(es) · %u rebuild(s) — reviewed before action.",
                ripple.bumpCount, ripple.rollingRefreshCount, ripple.rebuildCount), wrapW);
            Widget[] rRows;
            foreach (ref hop; ripple.hops)
            {
                auto toNode = _calc.graph.findNode(hop.toId);
                const toName = toNode !is null ? toNode.name : hop.toId;
                rRows ~= hintSurface(
                    VStack(
                        HStack(
                            Badge(format("Hop %u", hop.depth), BadgeVariant.outline),
                            Badge(rippleActionLabel(hop.action),
                                hop.action == RippleAction.versionBump ? BadgeVariant.accent : BadgeVariant.secondary),
                            Label(toName, LabelStyle.body).wrap(true).flexGrow(1)
                        ).spacing(6).alignItems(AlignItems.Center).width(Length.percent(100)),
                        Label(hop.reason, LabelStyle.caption).wrap(true).width(Length.percent(100))
                    ).spacing(3).padding(6).alignItems(AlignItems.Stretch).width(Length.percent(100))
                        .focusable(true).cursor(CursorShape.Pointer).onClick(makeNodeSelectClick(hop.toId)),
                    SurfaceRole.muted, false, 6f);
            }
            kids ~= LongCol(rRows, 4);
        }
        else
            kids ~= Muted("No downstream consumers impacted.", wrapW);

        // Recorded upstream deprecations from `.deprecations.kdl` / `.devcentr.kdl`.
        kids ~= Separator();
        kids ~= Label(format("Upstream deprecation ledger (%u)", n.deprecations.length), LabelStyle.headline);
        if (n.deprecations.length)
        {
            Widget[] dRows;
            foreach (ref d; n.deprecations)
            {
                const dk = d.key();
                const dCopy = d;
                Widget[] dActs;
                if (d.status == DeprecationStatus.open)
                    dActs ~= Btn("Mark reported", () @trusted {
                        updateDeprecationStatusForNode(n, dk, DeprecationStatus.upstreamReported);
                    }, ButtonVariant.bordered);
                if (d.status != DeprecationStatus.resolved)
                    dActs ~= Btn("Mark resolved", () @trusted {
                        updateDeprecationStatusForNode(n, dk, DeprecationStatus.resolved);
                    }, ButtonVariant.plain);

                dRows ~= hintSurface(
                    VStack(
                        HStack(
                            Badge(deprecationStatusLabel(dCopy.status),
                                dCopy.isActive() ? BadgeVariant.destructive : BadgeVariant.secondary),
                            Label(dCopy.code.length ? dCopy.code : dCopy.upstream, LabelStyle.headline).wrap(true).flexGrow(1),
                            Label(format("x%u", dCopy.occurrences), LabelStyle.caption)
                        ).spacing(6).alignItems(AlignItems.Center).width(Length.percent(100)),
                        Label(dCopy.message.length ? dCopy.message : dCopy.symbol, LabelStyle.secondary).wrap(true).width(Length.percent(100)),
                        Label(format("Repo: %s (%s) · Seen %s .. %s",
                            dCopy.observedRepo, dCopy.observedBranch, dCopy.firstSeen, dCopy.lastSeen),
                            LabelStyle.caption).wrap(true).width(Length.percent(100)),
                        dActs.length ? HStack(dActs).spacing(6).alignItems(AlignItems.Center) : Container().height(0)
                    ).spacing(4).padding(8).alignItems(AlignItems.Stretch).width(Length.percent(100)),
                    SurfaceRole.muted, false, 6f);
            }
            kids ~= LongCol(dRows, 6);
        }
        else
            kids ~= Muted("No upstream deprecation warnings recorded in .deprecations.kdl or .devcentr.kdl.", wrapW);

        return Card(kids);
    }

    /// Build the complete Dependency Status Graph page widget tree.
    Widget build() @trusted
    {
        syncFilterFromUi();
        const availW = max(240f, contentWidth());

        // Dedicated top bar with Activity Log button (spec requirement #1).
        Widget[] topBarRight = [
            IconLabelButton(lucideActivity(), format("Activity Log (%u)", _activityLog.entries.length),
                () @trusted { openActivityLogModal(_selectedNodeId); }, ButtonVariant.bordered)
                .focusKey("deps:activity-log"),
            Btn(format("Alerts (%u)", _notifications.length), () @trusted { openNotificationsModal(); },
                _notifications.length > 0 ? ButtonVariant.accent : ButtonVariant.secondary),
            IconLabelButton(lucideRefreshCw(), _scanning ? "Scanning…" : "Scan Workspace",
                () @trusted { startScanAsync(); }, ButtonVariant.secondary, _scanning),
        ];

        Widget[] kids = [
            HStack(
                VStack(
                    Label("Dependency Status Graph", LabelStyle.largeTitle),
                    Label("Cross-repo freshness, transitive ripple analysis, and upstream deprecation ledger.", LabelStyle.secondary).wrap(true)
                ).spacing(2).flexGrow(1).alignItems(AlignItems.Stretch),
                HStack(topBarRight).spacing(6).alignItems(AlignItems.Center).flexWrap(FlexWrap.Wrap)
            ).spacing(12).alignItems(AlignItems.Center).flexWrap(FlexWrap.Wrap).width(Length.percent(100)),
        ];

        if (_error.length)
            kids ~= Alert("Scan error", _error, AlertVariant.destructive);
        else if (_statusLine.length)
            kids ~= Label(_statusLine, LabelStyle.caption).wrap(true).width(Length.percent(100));

        // KPI stat strip.
        kids ~= HStack(
            MetricStatCard("Nodes", to!string(_calc.graph.nodes.length),
                format("%u edges", _calc.graph.edges.length)).flexGrow(1),
            MetricStatCard("Outdated / Breaking",
                to!string(_calc.outdatedNodeIds.length + _calc.breakingNodeIds.length),
                format("%u transitive", _calc.transitiveOutdatedNodeIds.length)).flexGrow(1),
            MetricStatCard("Broken", to!string(_calc.brokenNodeIds.length),
                _calc.brokenNodeIds.length ? "Action needed" : "None").flexGrow(1),
            MetricStatCard("Upstream Depr.", to!string(_calc.totalOpenDeprecations),
                ".deprecations.kdl").flexGrow(1),
        ).spacing(10).alignItems(AlignItems.Stretch).width(Length.percent(100));

        if (!_hasGraph)
        {
            kids ~= InfoCard("No dependency snapshot yet",
                "Scan your workspace to map local checkouts, git tag pins, DUB/npm/Cargo manifests, Antora playbooks, and upstream deprecation ledgers.",
                PrimaryBtn("Scan Workspace", () @trusted { startScanAsync(); }),
                Btn("Open Activity Log", () @trusted { openActivityLogModal(); }));
            return Col(kids).spacing(12);
        }

        auto sub = filterGraphByDepth(_calc, _filter);

        // Controls card: direct vs transitive toggle (OFF by default) + depth selector (1, 2, 3, All).
        Widget[] depthControls = [
            Toggle("Show transitive dependencies", _filter.includeTransitive, (bool on) @safe {
                setIncludeTransitive(on);
            }).focusKey("deps:toggle-transitive"),
        ];
        if (_filter.includeTransitive)
        {
            depthControls ~= Label("Depth:", LabelStyle.headline);
            depthControls ~= Chips(cast(const(char)[][]) depthLabels, _depthChipIdx, (size_t i) @trusted {
                _depthChipIdx = i;
                _filter.maxDepth = depthValues[i];
                uiRebuild();
            }, 260f);
        }
        else
        {
            depthControls ~= Badge(format("Direct only · %u hidden", sub.hiddenTransitiveNodes), BadgeVariant.outline);
        }

        kids ~= Card(
            HStack(depthControls).spacing(10).alignItems(AlignItems.Center).flexWrap(FlexWrap.Wrap).width(Length.percent(100)),
            HStack(
                VStack(SearchField_(&_search, "Search nodes, owners, ecosystems…")).flexGrow(1).alignItems(AlignItems.Stretch),
                Chips(cast(const(char)[][]) statusChipLabels, _statusChipIdx, (size_t i) @trusted {
                    _statusChipIdx = i;
                    uiRebuild();
                }, availW * 0.6f)
            ).spacing(10).alignItems(AlignItems.Center).flexWrap(FlexWrap.Wrap).width(Length.percent(100))
        );

        // Graph tiers + Node Inspector (responsive master/detail).
        Widget[] graphRows = [buildRippleBar(sub)];
        foreach (id; sub.nodeIds)
        {
            auto nPtr = _calc.graph.findNode(id);
            auto evPtr = id in _calc.nodeEvals;
            if (nPtr is null || evPtr is null)
                continue;
            const d = sub.depthByNode.get(id, 0);
            graphRows ~= buildNodeCard(*nPtr, *evPtr, d, id == _selectedNodeId);
        }
        if (sub.nodeIds.length == 0)
            graphRows ~= Muted("No dependency nodes match the current filter and depth setting.");

        auto graphPane = Card(
            HStack(
                Label(format("Graph View (%u visible node(s), %u edge(s))", sub.nodeIds.length, sub.edgeIndices.length), LabelStyle.headline),
                Spacer(),
                Label(_filter.includeTransitive
                    ? ("Transitive depth: " ~ depthLabels[_depthChipIdx])
                    : "Direct dependencies only", LabelStyle.caption)
            ).spacing(8).alignItems(AlignItems.Center).width(Length.percent(100)),
            LongCol(graphRows, 8)
        );

        if (availW >= masterDetailBreakpointPx)
        {
            const inspW = max(300f, min(420f, availW * 0.38f));
            kids ~= HStack(
                VStack(graphPane).flexGrow(1).minWidth(0).alignItems(AlignItems.Stretch),
                VStack(buildInspector(inspW)).width(inspW).alignItems(AlignItems.Stretch)
            ).spacing(masterDetailGapPx).alignItems(AlignItems.Start).width(Length.percent(100));
        }
        else
        {
            kids ~= graphPane;
            kids ~= buildInspector(availW);
        }

        return Col(kids).spacing(12);
    }
}

unittest
{
    import dew.inspect : auditLayout;

    import modules.dependency_graph.modeler : DepNodeKind = NodeKind;

    // Headless render test: direct-only default, transitive toggle, Activity Log button, 0 layout issues.
    DependencyGraph g;
    g.upsertNode(GraphNode("repo:hub", "dev-centr/docs", "dev-centr", "antora", DepNodeKind.antoraSite, "", "", "1.0.0", "1.0.0", "", true));
    g.upsertNode(GraphNode("pack:facto-stack", "facto-stack", "antora-supplemental", "npm", DepNodeKind.composePack, "", "", "0.5.19", "0.5.19", "", true, true));
    g.upsertNode(GraphNode("repo:nav", "nav-typology", "antora-supplemental", "npm", DepNodeKind.remoteRepo, "", "", "0.1.12", "0.1.13"));
    GraphEdge e1; e1.fromId = "repo:hub"; e1.toId = "pack:facto-stack"; e1.targetLabel = "facto-stack"; e1.pinnedSpec = "main"; e1.isRollingRef = true; e1.kind = DepKind.pack; e1.depthKind = EdgeDepthKind.direct;
    GraphEdge e2; e2.fromId = "pack:facto-stack"; e2.toId = "repo:nav"; e2.targetLabel = "nav-typology"; e2.pinnedSpec = "v0.1.12"; e2.resolvedVersion = "v0.1.12"; e2.kind = DepKind.gitPin; e2.depthKind = EdgeDepthKind.transitive;
    g.addEdge(e1);
    g.addEdge(e2);

    auto panel = new DependencyStatusPanel("", () @trusted => "");
    assert(!panel.includeTransitive(), "Transitive dependencies must be OFF by default");
    panel.loadCalculatedGraphForTest(evaluateGraph(g));
    assert(panel.notifications().length > 0);
    assert(panel.handleDeepLink("devcentr://dependencies?node=repo:nav&transitive=1&depth=2"));
    assert(panel.includeTransitive() && panel.maxDepth() == 2 && panel.selectedNodeId() == "repo:nav");

    DuiApp app;
    app.init((ref UiBuilder ui) @trusted {
        beginKitBuild(app.theme.current, 1000f);
        return ScrollArea_("deps-test", VStack(panel.build()).padding(16).width(Length.percent(100)));
    }, new SoftwareBackend(1060, 760));
    app.dew.resize(1060, 760);
    app.frame();
    auto issues = auditLayout(app.dew.ui.store, app.dew.root, app.dew.list);
    assert(issues.length == 0, "Expected 0 layout issues in DependencyStatusPanel");
}
