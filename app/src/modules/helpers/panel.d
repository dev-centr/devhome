module modules.helpers.panel;

import dui;
import dui.display.placeholder;
import ui.kit;
import ui.context;
import pluralize : pluralize;
import ui.page_scroll : requestScrollToAnchor;
import modules.helpers.model;
import modules.helpers.probes;
import modules.helpers.registry;
import modules.infra.ui : openUrlInBrowser;
import std.array : join;
import std.conv : to;
import std.format : format;
import std.string : strip;

/// Full-page Helpers Status, System Conditions & Case Reviewer Board.
/// Separates underlying System Conditions (OS flaws / thresholds) from Helper operational status,
/// supports 3-axis typology filtering, and includes an inline Case Reviewer with local JSONL logs
/// and one-click pre-filled GitHub compatibility issue reporting.
///
/// Sweeps (conditions + helper probes) run on a background thread; the board shows the last
/// completed sweep and a "Scanning…" badge while a new one runs.
class HelpersStatusPanel
{
    private State!string _search;
    private SystemCondition[] _conditions;
    private HelperEntry[] _allEntries;
    private string _activeReviewerHelperId;
    private void delegate(size_t attentionCount) _onAttentionCountChanged;
    private bool _loading, _loaded;
    private string _error;
    private string _busy; // helper id with a running probe
    private string _cachedOsBuild = "Detecting OS…";
    private string[][string] _cachedLogs;

    static immutable string[] quickFilters = ["All", "system", "workspace", "network", "daemon", "hook", "watcher", "fix", "guard"];

    this(void delegate(size_t attentionCount) onAttentionChanged = null)
    {
        _onAttentionCountChanged = onAttentionChanged;
        refresh();
    }

    void refresh()
    {
        if (_loading)
            return;
        _loading = true;
        SystemCondition[] conds;
        HelperEntry[] entries;
        string osSig;
        string[][string] logsMap;
        runAsync("helpers-sweep", () {
            osSig = currentOsBuildSignature();
            conds = collectSystemConditions();
            entries = collectAllHelpers();
            foreach (ref e; entries)
                logsMap[e.id] = readProbeLogLinesForHelper(e.id, 10);
        }, (string err) {
            _loading = false;
            _error = err;
            if (err.length)
            {
                uiRebuild();
                return;
            }
            if (osSig.length)
                _cachedOsBuild = osSig;
            _cachedLogs = logsMap;
            _conditions = conds;
            _allEntries = entries;
            _loaded = true;
            if (_onAttentionCountChanged !is null)
                _onAttentionCountChanged(countAttentionConditions(_conditions) + countAttentionHelpers(_allEntries));
            uiRebuild();
        });
    }

    /// Deep-link entry point (e.g. `DevCentr.exe --mode=helpers --helper=explorer-path-fix`).
    void focusHelper(string helperId)
    {
        _activeReviewerHelperId = helperId;
        _search = "";
        uiRebuild();
    }

    private void launchPlaytimeAsync(HelperEntry entry)
    {
        import std.file : exists;
        import std.path : buildPath;
        import std.process : Config, environment, spawnProcess;
        import std.algorithm : splitter;

        string sbExe;
        foreach (dir; splitter(environment.get("PATH", ""), ';'))
        {
            if (!dir.length) continue;
            auto p = buildPath(dir, "scriptbook.exe");
            if (exists(p)) { sbExe = p; break; }
        }
        if (!sbExe.length)
        {
            auto up = environment.get("USERPROFILE", "");
            foreach (cand; [
                buildPath(up, ".local", "bin", "scriptbook.exe"),
                `Z:\code\github.com\dev-centr\scriptbook\scriptbook.exe`,
            ])
                if (exists(cand)) { sbExe = cand; break; }
        }
        if (!sbExe.length)
        {
            uiMessage("Scriptbook Not Installed",
                "PlayTime playbook: " ~ entry.playtimePlaybook
                ~ "\n\nInstall `dev-centr/scriptbook` (or run `scriptbook run " ~ entry.playtimePlaybook ~ "`) to execute PlayTime setup automatically.");
            return;
        }
        _busy = entry.id;
        uiRebuild();
        string errOut;
        const pb = entry.playtimePlaybook;
        runAsync("playtime-" ~ entry.id, () {
            try
            {
                spawnProcess([sbExe, "run", pb], cast(const(string[string])) null, Config.detached | Config.suppressConsole);
            }
            catch (Exception ex)
            {
                errOut = ex.msg;
            }
        }, (string err) {
            _busy = null;
            if (errOut.length || err.length)
                uiMessage("PlayTime — " ~ entry.title, "Failed to launch Scriptbook: " ~ (errOut.length ? errOut : err));
            else
                uiMessage("PlayTime — " ~ entry.title, "Launched Scriptbook PlayTime playbook (" ~ pb ~ ") silently. Click Refresh when complete.");
            uiRebuild();
        });
    }

    private void runProbe(HelperEntry entry, bool verify)
    {
        _busy = entry.id;
        _activeReviewerHelperId = entry.id;
        runAsync("helper-probe-" ~ entry.id, () {
            if (verify)
                runVerifyDelegate(entry);
            else
                runCompatDelegate(entry);
        }, (string err) {
            _busy = null;
            if (err.length)
                uiMessage(entry.title, "Probe failed: " ~ err);
            refresh();
        });
    }

    Widget build() @trusted
    {
        size_t condAlerts = countAttentionConditions(_conditions);
        size_t helperAlerts = countAttentionHelpers(_allEntries);
        size_t running;
        foreach (e; _allEntries)
            if (e.health == HelperHealth.healthy)
                running++;
        Widget summary;
        if (!_loaded)
            summary = Badge(_loading ? "Scanning…" : "Not scanned", BadgeVariant.secondary);
        else
            summary = summaryIndicators(condAlerts, helperAlerts, running);

        Widget[] kids = [
            PageHeader("Helpers & System Conditions",
                "System conditions (OS flaws/thresholds) are tracked separately from Helper operational health. Open Case Reviewer on any Helper to inspect compat logs or report status on GitHub."),
            Row(summary, _loaded && _loading ? Badge("Rescanning…", BadgeVariant.outline) : Spacer().width(0),
                Btn("Refresh", () @trusted { refresh(); uiRebuild(); }, ButtonVariant.secondary, _loading)),
            Field(&_search, "Filter helpers (title, tag, layer, runtime, role)…"),
        ];
        size_t chipSel = 0;
        foreach (i, f; quickFilters)
            if (i > 0 && _search.value == f)
                chipSel = i;
        kids ~= Chips(cast(const(char)[][]) quickFilters, chipSel, (size_t i) @trusted {
            _search = i == 0 ? "" : quickFilters[i];
            uiRebuild();
        });
        if (_error.length)
            kids ~= Alert("Helper sweep failed", _error, AlertVariant.warning);
        if (auto reviewer = caseReviewer())
            kids ~= *reviewer;
        kids ~= cards();
        return Col(kids).spacing(10);
    }

    private Widget* caseReviewer()
    {
        if (_activeReviewerHelperId.length == 0)
            return null;
        HelperEntry entry;
        bool found;
        foreach (e; _allEntries)
            if (e.id == _activeReviewerHelperId)
            {
                entry = e;
                found = true;
                break;
            }
        if (!found)
            return null;
        string osBuild = _cachedOsBuild;
        auto recentLogs = _cachedLogs.get(entry.id, null);
        const w = contentWidth() - 40;
        Widget[] k = [
            WideRow(Label(format("Case Reviewer — %s  [%s | OS %s]", entry.title, entry.statusBadge, osBuild), LabelStyle.title3),
                Spacer(), Btn("Close", () @trusted { _activeReviewerHelperId = ""; uiRebuild(); })),
            Muted(format("Verification: %s (%s)  |  Log: %s", cast(string) entry.verificationKind,
                cast(string) entry.verificationState, compatLogFilePath()), w),
        ];
        if (entry.verificationSummary.length)
            k ~= Para("Status: " ~ entry.verificationSummary, LabelStyle.body, w);
        if (entry.auditDetails.length)
        {
            k ~= Label("Audit Details:", LabelStyle.headline);
            foreach (line; entry.auditDetails)
                k ~= Muted("  • " ~ line, w);
        }
        k ~= Label(format("Recent Compatibility & Verification Log (%d entries):", recentLogs.length), LabelStyle.headline);
        if (!recentLogs.length)
            k ~= Muted("  (No probe runs logged yet — click Run Compat Probe or Run Self-Test below.)", w);
        else
            k ~= CodeBlock(recentLogs.join("\n"), 20);
        if (entry.verificationKind == VerificationKind.humanVisual && entry.visualCheckPrompt.length)
            k ~= Para("Visual Check Prompt: " ~ entry.visualCheckPrompt, LabelStyle.headline, w);

        Act[] acts;
        const busy = _busy.length > 0;
        if (entry.compatCommand.length)
            acts ~= Act(_busy == entry.id ? "Running…" : "Run Compat Probe", () @trusted { runProbe(entry, false); },
                ButtonVariant.secondary, busy);
        if (entry.verifyCommand.length)
            acts ~= Act("Run Self-Test", () @trusted { runProbe(entry, true); }, ButtonVariant.secondary, busy);
        if (entry.verificationKind == VerificationKind.humanVisual)
        {
            acts ~= Act("Visual: Works", () @trusted {
                recordHumanAttestation(entry.id, true, "Confirmed via DevCentr Case Reviewer");
                refresh();
            });
            acts ~= Act("Visual: Broken", () @trusted {
                recordHumanAttestation(entry.id, false, "Reported broken via DevCentr Case Reviewer");
                refresh();
            }, ButtonVariant.destructive);
        }
        acts ~= Act("Report on GitHub", () @trusted {
            auto latestLogs = _cachedLogs.get(entry.id, null);
            openUrlInBrowser(buildGitHubCompatIssueUrl(entry, _cachedOsBuild, latestLogs));
        }, ButtonVariant.bordered);
        k ~= Actions(acts);
        auto box = new Widget;
        *box = hintSurface(VStack(k).spacing(6).padding(14).alignItems(AlignItems.Stretch).width(Length.percent(100)),
            SurfaceRole.alertInfo, true);
        return box;
    }

    private Widget cards()
    {
        string q = _search.value.strip();
        Widget[] out_;
        if (!_loaded)
            return LongCol([
                PlaceholderCard("System Conditions & OS Flaws", "Scanning system conditions…", 2),
                PlaceholderCard("Installed & Available Helpers", "Probing local helpers and daemons…", 3),
            ], 10);
        if (_conditions.length && q.length == 0)
        {
            out_ ~= Label("System Conditions (OS Flaws & Thresholds)", LabelStyle.title3).anchorId("helpers:conditions");
            foreach (c; _conditions)
                out_ ~= conditionBanner(c);
        }
        HelperEntry[] attention, installed, available;
        foreach (e; _allEntries)
        {
            if (!matchesHelperQuery(e, q))
                continue;
            if (e.health == HelperHealth.damaged || e.health == HelperHealth.alert)
                attention ~= e;
            else if (e.installed)
                installed ~= e;
            else
                available ~= e;
        }
        if (attention.length)
            out_ ~= section("Helpers Needing Attention", attention, "helpers:alerts");
        if (installed.length)
            out_ ~= section("Installed Helpers", installed, "helpers:installed");
        if (available.length)
            out_ ~= section("Available Helpers", available, "helpers:available");
        if (!attention.length && !installed.length && !available.length)
            out_ ~= Muted("No helpers match your filter. Try `system`, `workspace`, `daemon`, or `hook`.");
        return LongCol(out_, 10);
    }

    private Widget conditionBanner(SystemCondition c)
    {
        AlertVariant v = c.severity == ConditionSeverity.critical ? AlertVariant.destructive
            : c.severity == ConditionSeverity.warning ? AlertVariant.warning
            : c.severity == ConditionSeverity.mitigated ? AlertVariant.success : AlertVariant.info;
        SurfaceRole role = v == AlertVariant.destructive ? SurfaceRole.alertDestructive
            : v == AlertVariant.warning ? SurfaceRole.alertWarning
            : v == AlertVariant.success ? SurfaceRole.alertSuccess : SurfaceRole.alertInfo;
        const w = contentWidth() - 40;
        UiStatus gk = c.severity == ConditionSeverity.critical ? UiStatus.error
            : c.severity == ConditionSeverity.warning ? UiStatus.warning
            : c.severity == ConditionSeverity.mitigated ? UiStatus.success : UiStatus.info;
        Widget[] titleKids = [StatusIcon(gk, 16), Label(c.title, LabelStyle.headline)];
        string handledBy;
        foreach (hid; c.remediationHelperIds)
            foreach (e; _allEntries)
                if (e.id == hid && helperPrimaryEnabled(e))
                    handledBy = e.title;
        if (handledBy.length)
            titleKids ~= Tooltip(CircularCheckGlyph(true, CircularCheckAlign.capHeight, 16), "Handled by " ~ handledBy ~ " (enabled)");
        titleKids ~= Spacer();
        titleKids ~= Badge(c.badge, v == AlertVariant.destructive ? BadgeVariant.destructive : BadgeVariant.outline);
        Widget[] k = [HStack(titleKids).spacing(8).alignItems(AlignItems.Center).width(Length.percent(100)),
            Para(c.summary, LabelStyle.body, w)];
        if (handledBy.length)
            k ~= Muted("Handled by " ~ handledBy ~ ", which is enabled. The condition itself is unchanged until it drops below the threshold.", w);
        else if (c.severity == ConditionSeverity.warning || c.severity == ConditionSeverity.critical)
        {
            string handler;
            foreach (hid; c.remediationHelperIds)
                foreach (e; _allEntries)
                    if (e.id == hid)
                        handler = e.title;
            if (handler.length)
                k ~= Muted(handler ~ " is not enabled, so this condition is not being handled.", w);
        }
        k ~= Muted("Fallback: " ~ c.fallbackAction, w);
        Act[] acts;
        if (c.remediationHelperIds.length)
        {
            const targetId = c.remediationHelperIds[0];
            acts ~= Act("Inspect Helper (" ~ targetId ~ ")", () @trusted { _activeReviewerHelperId = targetId; uiRebuild(); });
        }
        if (c.docsUrl.length)
            acts ~= Act("Read Docs", () @trusted { openUrlInBrowser(c.docsUrl); });
        if (acts.length)
            k ~= Actions(acts);
        return hintSurface(VStack(k).spacing(6).padding(12).alignItems(AlignItems.Stretch).width(Length.percent(100)), role, true);
    }

    private Widget section(string heading, HelperEntry[] entries, string anchor = null)
    {
        auto head = Label(heading, LabelStyle.title3);
        if (anchor.length)
            head = head.anchorId(anchor);
        Widget[] rows = [head];
        const twoCol = contentWidth() >= 900;
        if (twoCol)
        {
            const colW = (contentWidth() - 16) / 2;
            for (size_t i = 0; i < entries.length; i += 2)
            {
                auto a = VStack(helperCard(entries[i], colW)).flexGrow(1).alignItems(AlignItems.Stretch);
                auto b = i + 1 < entries.length ? VStack(helperCard(entries[i + 1], colW)).flexGrow(1).alignItems(AlignItems.Stretch)
                    : Spacer().flexGrow(1);
                rows ~= HStack(a, b).spacing(16).alignItems(AlignItems.Stretch).width(Length.percent(100));
            }
        }
        else
            foreach (e; entries)
                rows ~= helperCard(e, contentWidth());
        return LongCol(rows, 10);
    }

    private Widget helperCard(HelperEntry entry, float colW)
    {
        const w = colW - 40;
        BadgeVariant bv = entry.health == HelperHealth.damaged ? BadgeVariant.destructive
            : entry.health == HelperHealth.alert ? BadgeVariant.outline
            : entry.health == HelperHealth.healthy ? BadgeVariant.accent : BadgeVariant.secondary;
        string[] runChips;
        foreach (r; entry.taxonomy.runtimes)
            runChips ~= cast(string) r;
        string[] roleChips;
        foreach (rl; entry.taxonomy.roles)
            roleChips ~= cast(string) rl;
        const primaryOn = helperPrimaryEnabled(entry);
        Widget[] k = [
            HStack(
                Label(entry.title, LabelStyle.headline),
                Tooltip(CircularCheckGlyph(entry.installed, CircularCheckAlign.capHeight, 16), entry.installed ? "Installed" : "Not installed"),
                Spacer(),
                primaryStatusBadge(entry, primaryOn),
            ).spacing(8).alignItems(AlignItems.Center).flexWrap(FlexWrap.Wrap).width(Length.percent(100)),
            secondaryStatusRow(entry),
            Muted("Layer: " ~ entry.taxonomy.layers.join(", ") ~ "  |  Runtime: " ~ runChips.join(", ")
                ~ "  |  Role: " ~ roleChips.join(", "), w),
            Para(entry.shortDescription, LabelStyle.body, w),
        ];
        if (entry.verificationSummary.length)
            k ~= Muted("Check: " ~ entry.verificationSummary, w);
        if (entry.problemSummary.length)
            k ~= HStack(StatusIcon(entry.health == HelperHealth.damaged ? UiStatus.error : UiStatus.warning, 16),
                Para(entry.problemSummary, LabelStyle.body, w - 28)).spacing(8).alignItems(AlignItems.Start);

        Act[] acts = [Act("Case Reviewer", () @trusted { _activeReviewerHelperId = entry.id; resetScroll("page"); uiRebuild(); })];
        if (entry.verifyCommand.length)
            acts ~= Act("Verify", () @trusted { runProbe(entry, true); }, ButtonVariant.secondary, _busy.length > 0);
        else if (entry.playtimePlaybook.length)
            acts ~= Act(entry.installed ? "Re-run PlayTime" : "Install (PlayTime)", () @trusted {
                launchPlaytimeAsync(entry);
            });
        else if (entry.docsUrl.length)
            acts ~= Act("Docs", () @trusted { openUrlInBrowser(entry.docsUrl); });
        k ~= Actions(acts);
        if (entry.supportsToggle)
            k ~= Toggle(entry.enabled ? "Enabled" : "Disabled", entry.enabled, (bool on) @trusted {
                string msg = toggleHelperEnabled(entry, on);
                refresh();
                if (msg.length)
                    uiMessage(entry.title, msg);
            });
        return Card(k);
    }

    /// Primary status: what the user controls (enabled / disabled).
    private bool helperPrimaryEnabled(const ref HelperEntry e) const
    {
        if (!e.installed)
            return false;
        if (e.supportsToggle)
            return e.enabled;
        // Daemons the user starts/stops: "stopped" means not enabled.
        if (e.health == HelperHealth.inactive && e.statusBadge == "STOPPED")
            return false;
        return true;
    }

    private Widget primaryStatusBadge(const ref HelperEntry e, bool on)
    {
        if (!e.installed)
            return Badge(e.statusBadge == "WINDOWS ONLY" ? "Not available here" : "Not installed", BadgeVariant.outline);
        return Badge(on ? "Enabled" : "Disabled", on ? BadgeVariant.accent : BadgeVariant.secondary);
    }

    /// Secondary status: operational state and exceptions the user does not directly control.
    private Widget secondaryStatusRow(const ref HelperEntry e)
    {
        UiStatus st;
        switch (e.health)
        {
        case HelperHealth.healthy:
            st = UiStatus.success;
            break;
        case HelperHealth.damaged:
            st = UiStatus.error;
            break;
        case HelperHealth.alert:
            st = UiStatus.warning;
            break;
        case HelperHealth.inactive:
            st = e.id == "explorer-path-fix" ? UiStatus.warning : UiStatus.stopped;
            break;
        default:
            st = UiStatus.neutral;
            break;
        }
        string text = e.statusBadge;
        if (e.id == "explorer-path-fix" && e.installed && !e.enabled && e.health == HelperHealth.inactive)
        {
            st = UiStatus.warning;
            text = "Installed, hook not active in the current Explorer session";
        }
        else if (!e.installed && e.statusBadge == "AVAILABLE")
            text = "Not installed (available to install)";
        return HStack(StatusIcon(st, 14), Label(text, LabelStyle.secondary).wrap(true)).spacing(6)
            .alignItems(AlignItems.Center).flexWrap(FlexWrap.Wrap).width(Length.percent(100));
    }

    /// Top status line: one clickable LED indicator per status, in sequence.
    private Widget summaryIndicators(size_t condAlerts, size_t helperAlerts, size_t running)
    {
        ClickHandler jump(string anchor)
        {
            return () @trusted {
                _search = "";
                requestScrollToAnchor(anchor);
            };
        }
        Widget[] chips = [
            LedStatusItem(condAlerts ? UiStatus.warning : UiStatus.success,
                pluralize(cast(long) condAlerts, "condition"), jump("helpers:conditions")),
            LedStatusItem(helperAlerts ? UiStatus.error : UiStatus.success,
                pluralize(cast(long) helperAlerts, "helper alert"), jump("helpers:alerts")),
            LedStatusItem(running ? UiStatus.running : UiStatus.stopped,
                to!string(running) ~ " running", jump("helpers:installed")),
        ];
        Widget strip = LedStatusStrip(chips);
        if (_loaded)
            strip = HStack(strip, Label("OS " ~ _cachedOsBuild, LabelStyle.tertiary)).spacing(8)
                .alignItems(AlignItems.Center).flexWrap(FlexWrap.Wrap);
        return strip;
    }
}
