module modules.system_overview.widgets;

import dui;
import dui.display.placeholder;
import dui.display.status : UiStatus, StatusIcon;
import ui.kit;
import ui.context;
import ui.page_scroll : requestScrollToAnchor;
import modules.system_overview.tool_manager;
import modules.system_overview.windows_path_setup;
import std.conv : to;
import std.array : join;
import std.string : toUpper, toLower, strip;
import std.algorithm : canFind;
import std.format : format;


private string anchorSafe(string s)
{
    string r;
    foreach (ch; s)
        r ~= (ch == ' ' || ch == '/' ? '_' : ch);
    return r;
}

private const(IconGlyph)* toolGlyph(string icon) @trusted
{
    switch (icon)
    {
    case "database":
        return lucideLayers();
    case "cloud":
        return lucideGlobe();
    case "settings":
        return lucideSettings();
    case "cpu":
        return lucideCpu();
    default:
        return lucideTerminal();
    }
}

/// One tool row card.
Widget ToolCard(ToolStatus tool) @trusted
{
    // Category glyph on a muted tile. The old tile used the accent badge surface, which is
    // near-white in dark mode, and the initial letter was drawn in the light label color,
    // so it showed as a blank white square.
    auto icon = hintSurface(VStack(VectorIcon(toolGlyph(tool.icon), 22)).width(44).height(44).padding(11)
        .alignItems(AlignItems.Center), SurfaceRole.muted, true, 8);
    Widget[] info = [
        Row(Label(tool.name, LabelStyle.headline),
            tool.isInstalled ? Badge("Installed", BadgeVariant.accent) : Badge("Not installed", BadgeVariant.outline),
            tool.onPath ? Badge("On PATH", BadgeVariant.secondary) : Badge("Not on PATH", BadgeVariant.destructive)),
        Muted("Location: " ~ (tool.isInstalled ? tool.installLocation : "Not installed"), contentWidth() - 140),
    ];
    if (tool.onPath && tool.pathVariables.length > 0)
        info ~= Label("Recorded in: " ~ tool.pathVariables.join(", "), LabelStyle.tertiary).wrap(true);
    if (tool.techStacks.length > 1)
        info ~= Label("Stacks: " ~ tool.techStacks.join(" \u2022 "), LabelStyle.tertiary).wrap(true);
    return Card(HStack(icon, VStack(info).spacing(4).flexGrow(1).minWidth(0).alignItems(AlignItems.Stretch))
        .spacing(12).alignItems(AlignItems.Start).width(Length.percent(100)));
}

/// Windows Explorer PATH status (probe runs in the background).

/// Windows Explorer PATH status (probe runs in the background).
class WindowsPathHealthBanner
{
    bool loaded, loading;
    WindowsPathSetupStatus status;
    /// Evidence block visibility (toggled by "See evidence" / the status button).
    bool showEvidence;

    this()
    {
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

    /// Direct action for a warning: show the evidence on this page and glide to it.
    private void jumpToEvidence() @trusted
    {
        showEvidence = true;
        requestScrollToAnchor("tools:path-evidence");
        uiRebuild();
    }

    private static UiStatus statusFor(string severity)
    {
        const sev = severity.toLower;
        if (sev == "critical")
            return UiStatus.error;
        if (sev == "warning")
            return UiStatus.warning;
        return UiStatus.info;
    }

    private Widget messageCard(WindowsPathWarning wmsg, float cardW) @trusted
    {
        string detail = wmsg.detail;
        if (wmsg.action.length)
            detail ~= (detail.length ? "\n" : "") ~ "Next: " ~ wmsg.action;
        MessageCardAction[] actions = [
            MessageCardAction("See evidence", () @trusted { jumpToEvidence(); }),
        ];
        return MessageCard(statusFor(wmsg.severity), wmsg.title, detail, actions, cardW, cardW < 220f ? cardW : 220f);
    }

    /// Evidence behind the PATH warnings: the measured lengths and Explorer hook facts.
    private Widget evidenceBlock() @trusted
    {
        const w = contentWidth() - 70;
        Widget[] k = [
            Label("Evidence", LabelStyle.headline),
            Muted(format("Machine PATH: %d chars  |  User PATH: %d chars  |  Combined Registry PATH: %d / 4,094 chars",
                status.machineLength, status.userLength, status.combinedLength), w),
            Muted(format("User PATH entries dropped by Explorer: %d", status.droppedUserEntries), w),
            Muted(format("Explorer PATH Fix CLI: %s  |  Logon task: %s  |  Hook active in Explorer (PID %d): %s",
                status.cliInstalled ? "found" : "not found",
                status.logonTaskInstalled ? "installed" : "not installed",
                status.explorerPid,
                status.hookActive ? "yes" : "no"), w),
        ];
        if (status.alternativeShellTray)
            k ~= Muted("The first taskbar window belongs to " ~ status.firstTrayProcess
                ~ ", not explorer.exe. Status is read from Explorer's own taskbar window.", w);
        foreach (sh; status.shells)
            k ~= Muted(format("%s (PID %d): PATH fix loaded: %s  |  process PATH %s chars vs Registry %d  |  matches Registry: %s",
                sh.target, sh.pid, sh.hookLoaded ? "yes" : "no",
                sh.pathLength < 0 ? "?" : to!string(sh.pathLength), sh.registryPathLength,
                sh.pathMatchesRegistry ? "yes" : "no"), w);
        foreach (wmsg; status.warnings)
            k ~= Muted("[" ~ wmsg.code ~ "] " ~ wmsg.title, w);
        k ~= LinkBtn("Hide evidence", () @trusted { showEvidence = false; uiRebuild(); });
        return hintSurface(VStack(k).spacing(4).padding(12).alignItems(AlignItems.Stretch).width(Length.percent(100)),
            SurfaceRole.muted, true, 8).anchorId("tools:path-evidence");
    }

    Widget build() @trusted
    {
        if (!loaded)
        {
            return PlaceholderCard("Windows Explorer PATH Status",
                loading ? "Scanning Explorer PATH…" : "Waiting to scan");
        }
        const bool ok = status.state == WindowsPathSetupStepState.active
            || status.state == WindowsPathSetupStepState.healthyNotNeeded;
        const bool inactive = status.state == WindowsPathSetupStepState.installedInactive
            || (status.hookDllPresent && !status.hookActive && status.cliInstalled);
        const UiStatus titleStatus = ok ? UiStatus.success
            : (status.state == WindowsPathSetupStepState.notStarted && (status.combinedLength > 4094 || status.droppedUserEntries > 0))
                ? UiStatus.error : UiStatus.warning;

        // The status tag is itself the button, and it acts directly: it shows the evidence
        // on this page. It never sends the user to Helpers.
        auto tagButton = StyledButton(status.badgeLabel, ok ? ButtonVariant.secondary : ButtonVariant.bordered,
            () @trusted { jumpToEvidence(); });

        // Title row wraps, and the row clips, so the status tag drops to the next line
        // instead of overflowing the card.
        Widget titleRow = HStack(
            HStack(StatusIcon(titleStatus, 18), Label("Windows Explorer PATH Status", LabelStyle.headline))
                .spacing(8).alignItems(AlignItems.Center),
            Spacer(),
            tagButton,
        ).spacing(8).alignItems(AlignItems.Center).flexWrap(FlexWrap.Wrap).width(Length.percent(100)).clipContent(true);

        Widget[] kids = [titleRow.anchorId("tools:path")];

        if (inactive)
        {
            string msg = "Explorer PATH Fix is installed, but its hook is not active in the current Explorer session.";
            if (status.alternativeShellTray)
                msg ~= " " ~ status.firstTrayProcess ~ " owns the first taskbar window; Explorer's own session was checked.";
            kids ~= HStack(StatusIcon(UiStatus.warning, 16), VStack(Para(msg, LabelStyle.body, contentWidth() - 70)).flexGrow(1).minWidth(0).alignItems(AlignItems.Stretch))
                .spacing(8).alignItems(AlignItems.Start).width(Length.percent(100));
        }

        if (status.warnings.length)
        {
            const avail = contentWidth() - 48;
            float cardW = 300f;
            if (avail < cardW)
                cardW = avail > 160 ? avail : 160;
            Widget[] cards;
            foreach (wmsg; status.warnings)
                cards ~= messageCard(wmsg, cardW);
            kids ~= HStack(cards).spacing(10).alignItems(AlignItems.Stretch).flexWrap(FlexWrap.Wrap)
                .width(Length.percent(100)).clipContent(true);
        }

        if (showEvidence)
            kids ~= evidenceBlock();

        Act[] acts;
        acts ~= Act("Rescan", () @trusted { rescan(); uiRebuild(); }, ButtonVariant.secondary, loading);
        kids ~= Actions(acts);
        return Card(kids).clipContent(true);
    }
}

/// Installed tools grouped by tag, plus the Windows PATH banner.
class ToolStatusDashboard
{
    ToolManager mgr;
    bool installedOnly;
    bool[string] collapsed;
    WindowsPathHealthBanner pathBanner;
    State!string filter;

    this(ToolManager mgr, bool installedOnly)
    {
        this.mgr = mgr;
        this.installedOnly = installedOnly;
        version (Windows)
            pathBanner = new WindowsPathHealthBanner();
    }

    private bool matches(const ref ToolStatus t, string q)
    {
        if (!q.length)
            return true;
        if (t.name.toLower().canFind(q) || t.toolId.toLower().canFind(q) || t.installLocation.toLower().canFind(q))
            return true;
        foreach (st; t.techStacks)
            if (st.toLower().canFind(q))
                return true;
        return false;
    }

    private ClickHandler toggleHandler(string name) @trusted
    {
        return () @trusted {
            collapsed[name] = !collapsed.get(name, false);
            uiRebuild();
        };
    }

    private ClickHandler jumpHandler(string name) @trusted
    {
        return () @trusted {
            collapsed[name] = false;
            requestScrollToAnchor("tools:group:" ~ name);
            uiRebuild();
        };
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
        const q = filter.value.strip().toLower;

        string[] names;
        ToolStatus[][string] visible;
        foreach (group; groups)
        {
            ToolStatus[] list;
            foreach (t; group.tools)
                if (matches(t, q))
                    list ~= t;
            if (!list.length)
                continue;
            names ~= group.name;
            visible[group.name] = list;
        }
        kids ~= SearchField_(&filter, installedOnly ? "Search installed tools…" : "Search tools…");

        // Tag cloud of the tag-based sections.
        if (names.length)
        {
            TagCloudItem[] tags;
            foreach (n; names)
                tags ~= TagCloudItem(n, cast(long) visible[n].length);
            auto dash = this;
            kids ~= TagCloud(tags, (size_t i) @trusted {
                if (i < names.length)
                    dash.jumpHandler(names[i])();
            });
        }
        if (!names.length)
            kids ~= AsyncStatusSlot("Developer CLI Tooling", mgr.loaded,
                Muted(q.length ? "No tools match your search." : "No matching tools detected."),
                "Scanning CLI environment…");
        foreach (name; names)
        {
            const isOpen = !collapsed.get(name, false);
            const key = "tools:group:" ~ anchorSafe(name);
            // Shared DUI reveal: grows downward while contents fade in (animated by default).
            const progress = revealProgress(key, isOpen);
            auto header = hintSurface(HStack(
                    VectorIcon(isOpen ? lucideChevronDown() : lucideChevronRight(), 14).width(14).height(14),
                    Label(name ~ " (" ~ to!string(visible[name].length) ~ ")", LabelStyle.headline),
                ).spacing(6).paddingXY(6, 4).alignItems(AlignItems.Center)
                    .focusable(true).cursor(CursorShape.Pointer)
                    .onClick(toggleHandler(name)),
                SurfaceRole.listRow, false, 6).anchorId("tools:group:" ~ name);
            kids ~= header;
            if (progress > 0.001f)
            {
                Widget[] cards;
                foreach (tool; visible[name])
                    cards ~= ToolCard(tool);
                // RevealBody measures its natural height during paint, and its inner
                // ScrollView has no intrinsic height until then, so a fully open section
                // renders its content directly (also correct for single-frame captures).
                if (progress >= 0.999f)
                    kids ~= LongCol(cards, 8);
                else
                    kids ~= RevealBody(key, progress, LongCol(cards, 8));
            }
        }
        return LongCol(kids, 10);
    }
}
