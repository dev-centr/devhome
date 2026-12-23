module modules.system_overview.widgets;

import dui;
import dui.display.placeholder;
import ui.kit;
import ui.context;
import modules.system_overview.tool_manager;
import modules.system_overview.windows_path_setup;
import std.conv : to;
import std.array : join;
import std.string : toUpper;

private ClickHandler makeGroupToggleHandler(ToolStatusDashboard dash, string name) @trusted
{
    return () @trusted {
        dash.collapsed[name] = !dash.collapsed.get(name, false);
        uiRebuild();
    };
}

/// One tool row card.
Widget ToolCard(ToolStatus tool) @trusted
{
    auto initials = tool.name.length ? tool.name[0 .. 1].toUpper : "?";
    auto icon = hintSurface(VStack(Label(initials, LabelStyle.title2)).width(44).height(44).padding(10)
        .alignItems(AlignItems.Center), tool.isInstalled ? SurfaceRole.badgeAccent : SurfaceRole.muted, false, 8);
    Widget[] info = [
        Row(Label(tool.name, LabelStyle.headline),
            tool.isInstalled ? Badge("Installed", BadgeVariant.accent) : Badge("Not installed", BadgeVariant.outline),
            tool.onPath ? Badge("On PATH", BadgeVariant.secondary) : Badge("Not on PATH", BadgeVariant.destructive)),
        Muted("Location: " ~ (tool.isInstalled ? tool.installLocation : "Not installed"), contentWidth() - 140),
    ];
    if (tool.onPath && tool.pathVariables.length > 0)
        info ~= Label("Recorded in: " ~ tool.pathVariables.join(", "), LabelStyle.tertiary);
    if (tool.techStacks.length > 1)
        info ~= Label("Stacks: " ~ tool.techStacks.join(" \u2022 "), LabelStyle.tertiary);
    return Card(HStack(icon, VStack(info).spacing(4).flexGrow(1).alignItems(AlignItems.Stretch))
        .spacing(12).alignItems(AlignItems.Start).width(Length.percent(100)));
}

/// Windows Explorer PATH status (probe runs in the background).
class WindowsPathHealthBanner
{
    void delegate() onOpenHelpers;
    bool loaded, loading;
    WindowsPathSetupStatus status;

    this(void delegate() onOpenHelpers = null)
    {
        this.onOpenHelpers = onOpenHelpers;
        rescan();
    }

    void rescan()
    {
        if (loading)
            return;
        loading = true;
        WindowsPathSetupStatus st;
        runAsync("windows-path-probe", () { st = probeWindowsPathSetup(); }, (string err) {
            loading = false;
            loaded = err.length == 0;
            if (loaded)
                status = st;
            uiRebuild();
        });
    }

    Widget build() @trusted
    {
        if (!loaded)
        {
            return PlaceholderCard("Windows Explorer PATH Status",
                loading ? "Scanning Explorer PATH…" : "Waiting to scan");
        }
        BadgeVariant v = BadgeVariant.destructive;
        if (status.state == WindowsPathSetupStepState.active || status.state == WindowsPathSetupStepState.healthyNotNeeded)
            v = BadgeVariant.accent;
        else if (status.state == WindowsPathSetupStepState.elevationDeferred
            || status.state == WindowsPathSetupStepState.installedInactive)
            v = BadgeVariant.outline;
        Widget[] kids = [Row(Label("Windows Explorer PATH Status", LabelStyle.headline),
            Badge(status.badgeLabel, v))];
        foreach (w; status.warnings)
            kids ~= Muted("[" ~ w.severity ~ "] " ~ w.title ~ " — " ~ w.action, contentWidth() - 40);
        Act[] acts;
        if (onOpenHelpers !is null)
            acts ~= Act("Audit in Helpers", () @trusted { onOpenHelpers(); });
        acts ~= Act("Rescan", () @trusted { rescan(); uiRebuild(); }, ButtonVariant.secondary, loading);
        kids ~= Actions(acts);
        return Card(kids);
    }
}

/// Installed tools grouped by category, plus the Windows PATH banner.
class ToolStatusDashboard
{
    ToolManager mgr;
    bool installedOnly;
    bool[string] collapsed;
    WindowsPathHealthBanner pathBanner;

    this(ToolManager mgr, bool installedOnly, void delegate() onOpenHelpers = null)
    {
        this.mgr = mgr;
        this.installedOnly = installedOnly;
        version (Windows)
            pathBanner = new WindowsPathHealthBanner(onOpenHelpers);
    }

    Widget build() @trusted
    {
        Widget[] kids;
        if (pathBanner !is null)
            kids ~= pathBanner.build();
        if (mgr.loading && !mgr.loaded)
        {
            kids ~= PlaceholderCard("Developer CLI Tooling", "Checking installed CLIs on PATH…", 3);
            return LongCol(kids, 10);
        }
        auto groups = mgr.getGroupedTools(installedOnly);
        if (!groups.length)
            kids ~= AsyncStatusSlot("Developer CLI Tooling", mgr.loaded,
                Muted("No matching tools detected."), "Scanning CLI environment…");
        foreach (group; groups)
        {
            const name = group.name;
            const isCollapsed = collapsed.get(name, false);
            kids ~= StyledButton((isCollapsed ? "▸ " : "▾ ") ~ name ~ " (" ~ to!string(group.tools.length) ~ ")",
                ButtonVariant.plain, makeGroupToggleHandler(this, name));
            if (!isCollapsed)
            {
                Widget[] cards;
                foreach (tool; group.tools)
                    cards ~= ToolCard(tool);
                kids ~= LongCol(cards, 8);
            }
        }
        return LongCol(kids, 10);
    }
}
