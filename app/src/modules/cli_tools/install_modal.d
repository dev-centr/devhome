/// Unified install modal with 3-tier fallback availability strip, tooltips, live activity, and project-page fallback.
module modules.cli_tools.install_modal;

import core.thread : Thread;
import dui;
import dui.display.status : CircularCheckAlign, CircularCheckGlyph, StatusIcon, UiStatus;
import modules.cli_tools.catalog : cloneChannelPlans, resolveInstallPlan, resolveProjectPageUrl;
import modules.cli_tools.install_runner;
import modules.cli_tools.model;
import modules.infra.ui : openUrlInBrowser;
import std.array : join;
import ui.context : uiPost, uiRebuild;
import ui.kit;
import ui.modal;

/// Unavailable glyph: circle with diagonal slash.
static immutable IconGlyph iconUnavailable = IconGlyph("unavailable", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.9f, true, ColorRgba.init, [
        IconPrim.circle(12f, 12f, 9f),
        IconPrim.line(5.8f, 5.8f, 18.2f, 18.2f),
    ]),
]);

/// GitHub octocat mark (simple vector silhouette).
static immutable IconGlyph iconProviderGitHub = IconGlyph("provider-github", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.8f, true, ColorRgba.init, [
        IconPrim.circle(12f, 12f, 9.2f),
        IconPrim.moveTo(9f, 20.4f),
        IconPrim.lineTo(9f, 17.5f),
        IconPrim.lineTo(7.4f, 17.2f),
        IconPrim.lineTo(6.3f, 15.8f),
        IconPrim.moveTo(15f, 20.4f),
        IconPrim.lineTo(15f, 17.2f),
        IconPrim.lineTo(14.3f, 15.7f),
        IconPrim.moveTo(9f, 17.5f),
        IconPrim.lineTo(9.7f, 15.7f),
        IconPrim.moveTo(8.5f, 11.4f),
        IconPrim.lineTo(8.2f, 8.7f),
        IconPrim.lineTo(10.4f, 9.7f),
        IconPrim.lineTo(13.6f, 9.7f),
        IconPrim.lineTo(15.8f, 8.7f),
        IconPrim.lineTo(15.5f, 11.4f),
        IconPrim.lineTo(16.2f, 13.3f),
        IconPrim.lineTo(14.3f, 15.7f),
        IconPrim.lineTo(9.7f, 15.7f),
        IconPrim.lineTo(7.8f, 13.3f),
        IconPrim.close(),
    ]),
]);

/// GitLab geometric mark.
static immutable IconGlyph iconProviderGitLab = IconGlyph("provider-gitlab", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.8f, true, ColorRgba.init, [
        IconPrim.moveTo(12f, 20.5f),
        IconPrim.lineTo(3.5f, 13.8f),
        IconPrim.lineTo(6.3f, 4.5f),
        IconPrim.lineTo(9.2f, 12.2f),
        IconPrim.lineTo(14.8f, 12.2f),
        IconPrim.lineTo(17.7f, 4.5f),
        IconPrim.lineTo(20.5f, 13.8f),
        IconPrim.close(),
    ]),
]);

/// Codeberg geometric mark.
static immutable IconGlyph iconProviderCodeberg = IconGlyph("provider-codeberg", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.8f, true, ColorRgba.init, [
        IconPrim.circle(12f, 12f, 9f),
        IconPrim.moveTo(12f, 7f),
        IconPrim.lineTo(16.5f, 18.8f),
        IconPrim.moveTo(12f, 7f),
        IconPrim.lineTo(7.5f, 18.8f),
    ]),
]);

/// Bitbucket geometric mark.
static immutable IconGlyph iconProviderBitbucket = IconGlyph("provider-bitbucket", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.8f, true, ColorRgba.init, [
        IconPrim.moveTo(4f, 5f),
        IconPrim.lineTo(20f, 5f),
        IconPrim.lineTo(17.8f, 19f),
        IconPrim.lineTo(6.2f, 19f),
        IconPrim.close(),
        IconPrim.rect(9.8f, 10.2f, 4.4f, 4.4f, 0.6f),
    ]),
]);

private const(IconGlyph)* providerGlyph(GitProviderKind p) @trusted
{
    final switch (p)
    {
    case GitProviderKind.github:
        return &iconProviderGitHub;
    case GitProviderKind.gitlab:
        return &iconProviderGitLab;
    case GitProviderKind.codeberg:
        return &iconProviderCodeberg;
    case GitProviderKind.bitbucket:
        return &iconProviderBitbucket;
    case GitProviderKind.gitea:
        return lucideCode();
    case GitProviderKind.generic:
        return lucideGlobe();
    }
}

private string statusTooltipText(const ref InstallChannelPlan ch) @safe pure
{
    if (ch.tooltip.length)
        return ch.tooltip;
    final switch (ch.status)
    {
    case InstallChannelStatus.unavailable:
        return "unavailable";
    case InstallChannelStatus.available:
        return "available";
    case InstallChannelStatus.succeeded:
        return "installed";
    case InstallChannelStatus.failed:
        return "failed";
    case InstallChannelStatus.checking:
        return "checking availability\u2026";
    case InstallChannelStatus.active:
        return "installing\u2026";
    case InstallChannelStatus.pending:
        return "pending";
    }
}

private Widget channelStatusIcon(const ref InstallChannelPlan ch) @trusted
{
    Widget glyph;
    final switch (ch.status)
    {
    case InstallChannelStatus.unavailable:
        glyph = VectorIcon(&iconUnavailable, 14);
        break;
    case InstallChannelStatus.available:
    case InstallChannelStatus.succeeded:
        glyph = CircularCheckGlyph(true, CircularCheckAlign.xHeight, 13f);
        break;
    case InstallChannelStatus.failed:
        glyph = StatusIcon(UiStatus.error, 14);
        break;
    case InstallChannelStatus.checking:
        glyph = StatusIcon(UiStatus.pending, 14);
        break;
    case InstallChannelStatus.active:
        glyph = StatusIcon(UiStatus.running, 14);
        break;
    case InstallChannelStatus.pending:
        glyph = StatusIcon(UiStatus.neutral, 14);
        break;
    }
    return Tooltip(glyph, statusTooltipText(ch));
}

/// Modal window showing the 3-tier install method availability strip above live install activity.
final class InstallProcessModal : Modal
{
    CliToolEntry tool;
    string toolTitle;
    const(IconGlyph)* appIcon;
    string dataRoot;
    string projectPageUrl;
    InstallChannelPlan[3] channels;
    bool probing;
    bool running;
    bool finished;
    bool succeeded;
    bool allUnavailable;
    string explanation;
    string[] activityLines;
    string auditLogPath;
    void delegate() onFinished;
    ChannelProbeFn probeOverride;
    ChannelExecFn execOverride;

    this(
        CliToolEntry tool,
        string toolTitle,
        const(IconGlyph)* appIcon,
        string hostContext,
        bool preferImmutable,
        string dataRoot,
        void delegate() onFinished = null,
        bool autoProbe = true,
        ChannelProbeFn probeOverride = null,
        ChannelExecFn execOverride = null) @trusted
    {
        super("Install " ~ (toolTitle.length ? toolTitle : tool.name));
        this.tool = tool;
        this.toolTitle = toolTitle.length ? toolTitle : tool.name;
        this.appIcon = appIcon !is null ? appIcon : lucideTerminal();
        this.dataRoot = dataRoot;
        this.projectPageUrl = resolveProjectPageUrl(tool);
        this.onFinished = onFinished;
        this.probeOverride = probeOverride;
        this.execOverride = execOverride;
        this.channels = resolveInstallPlan(tool, hostContext, preferImmutable);
        refreshAvailabilityFlags();
        if (autoProbe)
            startAvailabilityCheck();
        else
            this.explanation = buildMethodSummaryExplanation(this.channels, false, false, false, false);
    }

    private void refreshAvailabilityFlags() @safe pure nothrow
    {
        bool anyAvail = false;
        foreach (ref ch; channels)
        {
            if (ch.status == InstallChannelStatus.available || ch.status == InstallChannelStatus.succeeded)
            {
                anyAvail = true;
                break;
            }
        }
        allUnavailable = !anyAvail && !probing;
    }

    private int selectedChannelIndex() const @safe pure nothrow
    {
        foreach (i, ref ch; channels)
            if (ch.status == InstallChannelStatus.active || ch.status == InstallChannelStatus.succeeded)
                return cast(int) i;
        foreach (i, ref ch; channels)
            if (ch.status == InstallChannelStatus.available)
                return cast(int) i;
        return -1;
    }

    void startAvailabilityCheck() @trusted
    {
        if (probing || running)
            return;
        probing = true;
        finished = false;
        succeeded = false;
        allUnavailable = false;
        foreach (ref ch; channels)
        {
            if (ch.status == InstallChannelStatus.unavailable && !ch.method.command.length && !ch.probeUrl.length)
            {
                ch.tooltip = "unavailable";
                continue;
            }
            ch.status = InstallChannelStatus.checking;
            ch.tooltip = "checking availability\u2026";
        }
        explanation = buildMethodSummaryExplanation(channels, true, false, false, false);
        uiRebuild();

        auto self = this;
        auto planSnap = cloneChannelPlans(channels);
        auto toolCopy = tool;
        ChannelProbeFn probeFn = probeOverride;
        if (probeFn is null)
            probeFn = delegate InstallAvailabilityProbeResult(const ref InstallChannelPlan ch, const ref CliToolEntry t) @trusted {
                return defaultProbeChannel(ch, t);
            };

        auto worker = new Thread({
            foreach (i; 0 .. 3)
            {
                if (planSnap[i].status != InstallChannelStatus.checking)
                    continue;
                auto res = probeFn(planSnap[i], toolCopy);
                const size_t idx = i;
                uiPost(() @trusted {
                    if (res.available)
                    {
                        self.channels[idx].status = InstallChannelStatus.available;
                        self.channels[idx].tooltip = "available";
                        self.channels[idx].reason = res.reason;
                        if (res.resolvedCommand.length)
                            self.channels[idx].method.command = res.resolvedCommand;
                        if (res.resolvedRuntime.length)
                            self.channels[idx].method.runtime = res.resolvedRuntime;
                        if (res.resolvedUrl.length)
                            self.channels[idx].probeUrl = res.resolvedUrl;
                    }
                    else
                    {
                        self.channels[idx].status = InstallChannelStatus.unavailable;
                        self.channels[idx].tooltip = "unavailable";
                        if (res.reason.length)
                            self.channels[idx].reason = res.reason;
                    }
                    uiRebuild();
                });
            }
            uiPost(() @trusted {
                self.probing = false;
                self.refreshAvailabilityFlags();
                self.explanation = buildMethodSummaryExplanation(self.channels, false, false, false, false);
                uiRebuild();
            });
        });
        worker.isDaemon = true;
        worker.start();
    }

    void startInstall() @trusted
    {
        if (running || probing || succeeded)
            return;
        running = true;
        finished = false;
        activityLines = null;
        auditLogPath = "";
        explanation = buildMethodSummaryExplanation(channels, false, true, false, false);
        uiRebuild();

        auto self = this;
        auto planSnap = channels;
        auto toolCopy = tool;
        const rootCopy = dataRoot;
        auto execFn = execOverride;

        auto worker = new Thread({
            auto res = runFallbackInstallPipeline(
                rootCopy,
                toolCopy,
                planSnap,
                execFn,
                (const ref InstallChannelPlan[3] snap, string expl) @trusted {
                    auto copySnap = cloneChannelPlans(snap);
                    const copyExpl = expl;
                    uiPost(() @trusted {
                        self.channels = copySnap;
                        self.explanation = copyExpl;
                        uiRebuild();
                    });
                },
                (string line) @trusted {
                    uiPost(() @trusted {
                        self.activityLines ~= line;
                        uiRebuild();
                    });
                });

            uiPost(() @trusted {
                self.channels = res.channels;
                self.explanation = res.explanation;
                self.auditLogPath = res.auditLogPath;
                self.running = false;
                self.finished = true;
                self.succeeded = res.success;
                self.refreshAvailabilityFlags();
                if (self.onFinished !is null)
                    self.onFinished();
                uiRebuild();
            });
        });
        worker.isDaemon = true;
        worker.start();
    }

    private Widget buildMethodChip(size_t idx, int selectedIdx) @trusted
    {
        const ch = channels[idx];
        const bool emphasize = ch.status == InstallChannelStatus.active
            || ch.status == InstallChannelStatus.succeeded
            || (ch.status == InstallChannelStatus.available && cast(int) idx == selectedIdx);
        Widget[] kids;
        if (ch.tier == InstallTier.provider)
            kids ~= VectorIcon(providerGlyph(ch.provider), 14);
        kids ~= Label(ch.label, emphasize ? LabelStyle.headline : LabelStyle.secondary);
        kids ~= channelStatusIcon(ch);
        return HStack(kids).spacing(5).alignItems(AlignItems.Center);
    }

    override Widget build() @trusted
    {
        const desc = tool.description.length ? tool.description : "Install using the best available source.";
        const selIdx = selectedChannelIndex();
        const float wrapW = contentWidth() - 64f;

        // 1. Header
        auto header = HStack(
            VectorIcon(appIcon, 48),
            VStack(
                Label(toolTitle, LabelStyle.title2),
                Muted(desc, contentWidth() - 120f)
            ).spacing(4).flexGrow(1).alignItems(AlignItems.Start)
        ).spacing(14).alignItems(AlignItems.Center).width(Length.percent(100));

        // 2. Install method & availability strip (above install script activity)
        Widget[] stripKids = [
            Label("Install method:", LabelStyle.headline),
            buildMethodChip(0, selIdx),
            Label("|", LabelStyle.tertiary),
            buildMethodChip(1, selIdx),
            Label("|", LabelStyle.tertiary),
            buildMethodChip(2, selIdx),
        ];
        auto methodCard = Card(
            HStack(stripKids)
                .spacing(8)
                .alignItems(AlignItems.Center)
                .flexWrap(FlexWrap.Wrap)
                .width(Length.percent(100)),
            Muted(explanation.length ? explanation : buildMethodSummaryExplanation(channels, probing, running, finished, succeeded), wrapW)
        );

        // 3. Install script preview / live activity card
        string sectionTitle = (running || finished) ? "Install activity" : "Install script";
        Widget[] activityHeader = [Label(sectionTitle, LabelStyle.headline)];
        if (selIdx >= 0)
            activityHeader ~= Badge(channels[selIdx].label, succeeded ? BadgeVariant.accent : BadgeVariant.outline);

        Widget[] activityKids = [
            HStack(activityHeader).spacing(8).alignItems(AlignItems.Center).width(Length.percent(100)),
        ];
        if (running || finished)
        {
            const bodyText = activityLines.length
                ? activityLines.join("\n")
                : (running ? "Starting installer\u2026" : "(no output)");
            activityKids ~= CodeBlock(bodyText, 300);
            if (finished && auditLogPath.length)
                activityKids ~= Label("Audit log: " ~ auditLogPath, LabelStyle.tertiary);
            if (finished)
            {
                activityKids ~= succeeded
                    ? Alert("Installed " ~ toolTitle, explanation, AlertVariant.success)
                    : Alert("Install failed", explanation, AlertVariant.destructive);
            }
        }
        else
        {
            const previewCmd = selIdx >= 0 && channels[selIdx].method.command.length
                ? channels[selIdx].method.command
                : "(no automated install script available)";
            activityKids ~= CodeBlock(previewCmd, 120);
            if (selIdx >= 0 && channels[selIdx].method.auditNote.length)
                activityKids ~= Muted(channels[selIdx].method.auditNote, wrapW);
        }
        auto activityCard = Card(activityKids);

        // 4. Action bar (appends "Open project page" when all methods fail or are unavailable)
        Widget[] actBtns;
        if (running)
        {
            actBtns ~= PrimaryBtn("Installing\u2026", null, true);
        }
        else if (!succeeded && selIdx >= 0)
        {
            actBtns ~= PrimaryBtn("Install " ~ toolTitle, () @trusted { startInstall(); }, probing);
        }
        if (!running && !probing && !succeeded)
        {
            actBtns ~= Btn("Re-check", () @trusted { startAvailabilityCheck(); }, ButtonVariant.bordered);
        }
        const bool showProjectPage = ((finished && !succeeded) || (!probing && allUnavailable))
            && projectPageUrl.length > 0;
        if (showProjectPage)
        {
            const pageUrl = projectPageUrl;
            actBtns ~= IconLabelButton(lucideExternalLink(), "Open project page",
                () @trusted { openUrlInBrowser(pageUrl); }, ButtonVariant.accent);
        }
        auto self = this;
        actBtns ~= Btn(succeeded ? "Done" : (running ? "Close" : "Cancel"),
            () @trusted { closeModal(self); }, ButtonVariant.bordered);

        return VStack(
            header,
            methodCard,
            activityCard,
            HStack(actBtns).spacing(8).alignItems(AlignItems.Center).flexWrap(FlexWrap.Wrap).width(Length.percent(100))
        ).spacing(14).width(Length.percent(100)).alignItems(AlignItems.Stretch);
    }
}

unittest
{
    import std.algorithm : canFind;

    CliToolEntry tool;
    tool.id = "demo";
    tool.name = "Demo App";
    tool.description = "Demo installer modal";
    tool.homepage = "https://github.com/dev-centr/demo";
    CliToolInstallMethod pm;
    pm.context = "windows/winget";
    pm.command = "winget install --id DevCentr.Demo -e";
    CliToolInstallMethod gh;
    gh.context = "windows/pwsh-script";
    gh.runtime = "pwsh";
    gh.command = "Invoke-WebRequest -Uri 'https://github.com/dev-centr/demo/releases/latest/download/demo.exe' -OutFile $f";
    tool.install = [pm, gh];

    bool hasText(ref NodeStore store, string needle)
    {
        foreach (ref n; store.nodes)
            if (n.text.canFind(needle))
                return true;
        return false;
    }

    // 1. Ready state (winget & torrent unavailable, GitHub download available):
    //    no "Open project page" button yet, shows explanation & method strip.
    auto readyModal = new InstallProcessModal(tool, "Demo App", null, "windows/winget", true, "", null, false);
    readyModal.channels[0].status = InstallChannelStatus.unavailable;
    readyModal.channels[0].tooltip = "unavailable";
    readyModal.channels[1].status = InstallChannelStatus.unavailable;
    readyModal.channels[1].tooltip = "unavailable";
    readyModal.channels[2].status = InstallChannelStatus.available;
    readyModal.channels[2].tooltip = "available";
    readyModal.explanation = buildMethodSummaryExplanation(readyModal.channels, false, false, false, false);
    readyModal.refreshAvailabilityFlags();

    {
        DuiApp app;
        app.init((ref UiBuilder ui) {
            beginKitBuild(app.theme.current, 900f);
            return readyModal.build();
        }, new SoftwareBackend(960, 720));
        app.dew.resize(960, 720);
        app.frame();

        assert(hasText(app.dew.ui.store, "Install method:"));
        assert(hasText(app.dew.ui.store, "winget"));
        assert(hasText(app.dew.ui.store, "torrent"));
        assert(hasText(app.dew.ui.store, "GitHub download"));
        assert(hasText(app.dew.ui.store, "winget and torrent are unavailable; using GitHub download."));
        assert(!hasText(app.dew.ui.store, "Open project page"));

        bool sawUnavailableTooltip;
        foreach (i; 0 .. app.dew.ui.store.length)
        {
            const h = app.paintHints.lookup(NodeId(cast(uint) i));
            if (h.tooltipText == "unavailable")
                sawUnavailableTooltip = true;
        }
        assert(sawUnavailableTooltip, "Expected 'unavailable' tooltip on unavailable install method icon");
    }

    // 2. Failed state: "Open project page" button must appear.
    readyModal.channels[2].status = InstallChannelStatus.failed;
    readyModal.channels[2].tooltip = "failed";
    readyModal.finished = true;
    readyModal.succeeded = false;
    readyModal.explanation = buildMethodSummaryExplanation(readyModal.channels, false, false, true, false);
    {
        DuiApp app;
        app.init((ref UiBuilder ui) {
            beginKitBuild(app.theme.current, 900f);
            return readyModal.build();
        }, new SoftwareBackend(960, 720));
        app.dew.resize(960, 720);
        app.frame();

        assert(hasText(app.dew.ui.store, "Open project page"));
        assert(hasText(app.dew.ui.store, "Install failed"));
    }
}
