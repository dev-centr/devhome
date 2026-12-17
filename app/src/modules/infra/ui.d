module modules.infra.ui;

import dui;
import ui.kit;
import ui.context;
import modules.infra.discovery;
import os_open = modules.infra.os_open;
import std.conv : to;
import std.string : indexOf, replace;
import std.algorithm : canFind;

/// DevCentr docs base URL; IaC section path appended for "Open DevCentr docs".
enum devcentrDocsIacPath = "general-knowledge/latest/explanation/infrastructure/iac.html";
enum devcentrDocsBase = "https://docs.devcentr.org/";

/// Opens a URL in the default browser (ShellExecute; no console window).
bool openUrlInBrowser(string url) nothrow
{
    if (!url.length)
        return false;
    os_open.openUrlInBrowser(url);
    return true;
}

/// One list row in the infra tree/list.
enum InfraListItemKind
{
    base,
    upstream,
    etc,
    service
}

struct InfraListItem
{
    string label;
    InfraListItemKind kind;
    size_t index; /// node index for base/upstream/etc, service index for service
}

/// Build flattened list of tree items + services for the left panel.
void buildInfraList(InfraDiscoverySummary summary, ref string[] labels, ref InfraListItem[] items)
{
    labels = [];
    items = [];
    IacScopedNode[] nodes;
    foreach (ref root; summary.scopedIacRoots)
    {
        void addNode(ref IacScopedNode n, int depth)
        {
            nodes ~= n;
            string prefix = depth == 0 ? "Base: " : "  Upstream: ";
            labels ~= prefix ~ n.displayName;
            items ~= InfraListItem(prefix ~ n.displayName, depth == 0 ? InfraListItemKind.base
                    : InfraListItemKind.upstream, nodes.length - 1);
            foreach (ref up; n.upstream)
                addNode(up, depth + 1);
            labels ~= "  [Other services]";
            items ~= InfraListItem("  [Other services]", InfraListItemKind.etc, nodes.length - 1);
        }

        addNode(root, 0);
    }
    foreach (i, svc; summary.services)
    {
        labels ~= "Service: " ~ svc.name;
        items ~= InfraListItem("Service: " ~ svc.name, InfraListItemKind.service, i);
    }
}

private IacScopedNode* findNodeByFlatIndex(ref IacScopedNode node, size_t target, ref size_t cur, ref bool found)
{
    if (cur == target)
    {
        found = true;
        return &node;
    }
    cur++;
    foreach (ref up; node.upstream)
    {
        IacScopedNode* p = findNodeByFlatIndex(up, target, cur, found);
        if (found)
            return p;
    }
    return null;
}

/// DevCentr docs URL for a service (maps `infrastructure/….adoc[]` refs to the site).
string serviceDocsUrl(string devcentrDoc)
{
    string url = devcentrDocsBase ~ devcentrDocsIacPath;
    if (devcentrDoc.length > 0 && devcentrDoc.canFind("infrastructure/"))
    {
        auto start = indexOf(devcentrDoc, "infrastructure/");
        if (start >= 0)
        {
            auto sub = devcentrDoc[start .. $];
            if (sub.canFind(".adoc"))
                url = devcentrDocsBase ~ "general-knowledge/latest/explanation/"
                    ~ replace(replace(sub, ".adoc[]", ".html"), "[]", "");
        }
    }
    return url;
}

/// Infra discovery panel: list (tree + services) and a detail card.
class InfraDiscoveryPanel
{
    InfraDiscoverySummary _summary;
    InfraListItem[] _items;
    string[] _labels;
    size_t _selected = size_t.max;

    this(InfraDiscoverySummary summary)
    {
        _summary = summary;
        buildInfraList(summary, _labels, _items);
    }

    private ClickHandler makeInfraRowClick(size_t idx) @trusted
    {
        return () @trusted { _selected = idx; uiRebuild(); };
    }

    Widget build() @trusted
    {
        Widget[] rows;
        foreach (i, item; _items)
            rows ~= TextRow(item.label, _selected == i, makeInfraRowClick(i));
        if (!rows.length)
            rows ~= Muted("No IaC roots or services discovered in this scope.");
        auto list = Card(Label("Discovered", LabelStyle.headline), LongCol(rows, 2));
        auto detail = Card(buildDetail());
        enum listW = 320f;
        if (contentWidth() >= 820)
            return HStack(VStack(list).width(listW).alignItems(AlignItems.Stretch),
                VStack(detail).flexGrow(1).alignItems(AlignItems.Stretch))
                .spacing(masterDetailGapPx).alignItems(AlignItems.Start).width(Length.percent(100));
        return Col(list, detail);
    }

    private Widget buildDetail()
    {
        if (_selected >= _items.length)
            return Muted("Select an item from the list.");
        auto item = _items[_selected];
        final switch (item.kind)
        {
        case InfraListItemKind.base:
        case InfraListItemKind.upstream:
            return nodeDetail(item.index);
        case InfraListItemKind.etc:
            return etcDetail(item.index);
        case InfraListItemKind.service:
            return serviceDetail(item.index);
        }
    }

    private IacScopedNode* nodeAt(size_t nodeIndex)
    {
        size_t idx = 0;
        foreach (ref root; _summary.scopedIacRoots)
        {
            bool found;
            IacScopedNode* n = findNodeByFlatIndex(root, nodeIndex, idx, found);
            if (found && n !is null)
                return n;
        }
        return null;
    }

    private Widget nodeDetail(size_t nodeIndex)
    {
        auto n = nodeAt(nodeIndex);
        if (n is null)
            return Muted("Node not found.");
        string filesStr = "none";
        if (n.base.configFiles.length > 0)
        {
            filesStr = "";
            foreach (i, f; n.base.configFiles)
            {
                if (i > 0)
                    filesStr ~= ", ";
                filesStr ~= f;
            }
        }
        const w = wrapBesideList(320f);
        return Col(Label("IaC base: " ~ n.displayName, LabelStyle.title3), Para("Path: " ~ n.basePath, LabelStyle.secondary, w),
            Para("Config files: " ~ filesStr, LabelStyle.body, w));
    }

    private Widget etcDetail(size_t nodeIndex)
    {
        auto n = nodeAt(nodeIndex);
        if (n is null)
            return Muted("Node not found.");
        return Col(Label(n.etcBlock.label, LabelStyle.title3), Muted(n.etcBlock.description, wrapBesideList(320f)),
            Row(Btn("Load more (may take a long time)", () @trusted {
                uiMessage("Infra", "A broader scan is not implemented yet.");
            })));
    }

    private Widget serviceDetail(size_t serviceIndex)
    {
        if (serviceIndex >= _summary.services.length)
            return Muted("Service not found.");
        auto svc = _summary.services[serviceIndex];
        Act[] acts;
        if (svc.homepage.length)
            acts ~= Act("Open homepage", () @trusted { openUrlInBrowser(svc.homepage); });
        if (svc.docs.length)
            acts ~= Act("Open docs", () @trusted { openUrlInBrowser(svc.docs); });
        const url = serviceDocsUrl(svc.devcentrDoc);
        acts ~= Act("Open DevCentr docs", () @trusted { openUrlInBrowser(url); });
        acts ~= Act(svc.cliInstalled ? "Manage install" : "Install", () @trusted {
            uiMessage(svc.name, "Install flows for services are not implemented yet. See the docs for setup steps.");
        });
        return Col(Row(Label(svc.name, LabelStyle.title3), svc.cliInstalled ? Badge("CLI installed", BadgeVariant.accent)
                : Badge("CLI not found", BadgeVariant.outline)),
            Muted(svc.shortDescription, wrapBesideList(320f)), Actions(acts));
    }
}
