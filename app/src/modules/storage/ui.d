/// Vibrato Storage & Build Cache Monitor page panel.
module modules.storage.ui;

import dui;
import ui.context;
import ui.kit;
import modules.infra.os_open : openPath;
import modules.storage.model;
import modules.storage.profiles;
import modules.storage.scanner;
import std.algorithm : canFind, startsWith;
import std.conv : to;
import std.format : format;
import std.path : buildNormalizedPath;
import std.string : replace, strip, toLower;

/// Interactive page showing drive pressure, ecosystem dedup profiles, time+size alerts,
/// and guarded cleanup actions.
class StorageMonitorPanel
{
    private string _dataRoot;
    private string delegate() @trusted _getCodeRoot;
    private StorageThresholds delegate() @trusted _getThresholds;
    private void delegate(size_t alertCount, StorageSeverity worst) @trusted _onAlertsChanged;
    private void delegate() @trusted _onOpenSettings;

    private EcosystemStorageProfile[] _profiles;
    private StorageSnapshot _snapshot;
    private VolumeUsage _liveVolume;
    private bool _hasSnapshot;
    private bool _scanning;
    private bool _cleaning;
    private string _statusLine;
    private string _error;
    private State!string _search;
    private size_t _filterChip;
    private string _selectedEcosystem;

    static immutable string[] filterLabels = [
        "All", "Alerts", "Reclaimable", "Build Caches", "Stores", "VCS (.git)", "Deduped",
    ];

    this(
        string dataRoot,
        string delegate() @trusted getCodeRoot,
        StorageThresholds delegate() @trusted getThresholds,
        void delegate(size_t alertCount, StorageSeverity worst) @trusted onAlertsChanged = null,
        void delegate() @trusted onOpenSettings = null
    ) @trusted
    {
        _dataRoot = dataRoot;
        _getCodeRoot = getCodeRoot;
        _getThresholds = getThresholds;
        _onAlertsChanged = onAlertsChanged;
        _onOpenSettings = onOpenSettings;
        _profiles = loadStorageProfiles();
        refreshQuick();
    }

    /// Fast, non-blocking refresh: probes live volume capacity and reloads cached snapshot if present.
    void refreshQuick() @trusted
    {
        auto root = _getCodeRoot !is null ? _getCodeRoot() : `Z:\code`;
        auto t = _getThresholds !is null ? _getThresholds() : StorageThresholds.init;
        _liveVolume = probeVolumeUsage(root, t);

        StorageSnapshot loaded;
        if (loadStorageSnapshot(_dataRoot, loaded, _profiles))
        {
            reevaluateSnapshot(loaded, _liveVolume, t, _profiles);
            _snapshot = loaded;
            _hasSnapshot = true;
        }
        else
        {
            _hasSnapshot = false;
        }
        notifyAlerts();
    }

    private void notifyAlerts() @trusted
    {
        if (_onAlertsChanged is null)
            return;
        auto t = _getThresholds !is null ? _getThresholds() : StorageThresholds.init;
        if (!t.warningsEnabled)
        {
            _onAlertsChanged(0, StorageSeverity.ok);
            return;
        }
        size_t alerts = _hasSnapshot ? (_snapshot.warningCount + _snapshot.criticalCount) : 0;
        StorageSeverity worst = _liveVolume.severity;
        if (_hasSnapshot && _snapshot.criticalCount > 0)
            worst = StorageSeverity.critical;
        else if (_hasSnapshot && _snapshot.warningCount > 0 && worst == StorageSeverity.ok)
            worst = StorageSeverity.warning;
        _onAlertsChanged(alerts, worst);
    }

    ref const(StorageSnapshot) currentSnapshot() const @safe pure nothrow
    {
        return _snapshot;
    }

    version (unittest)
    {
        void loadSnapshotForTest(StorageSnapshot snap) @safe
        {
            _snapshot = snap;
            _hasSnapshot = true;
            _liveVolume = snap.volume;
        }
    }

    VolumeUsage liveVolume() const @safe pure nothrow
    {
        return _liveVolume;
    }

    bool hasSnapshot() const @safe pure nothrow
    {
        return _hasSnapshot;
    }

    size_t profileCount() const @safe pure nothrow
    {
        return _profiles.length;
    }

    /// Findings belonging to a specific repository root (used in Browse Projects › Overview).
    StorageFinding[] findingsForRepo(string repoPath) const @trusted
    {
        if (!_hasSnapshot || !repoPath.length)
            return null;
        auto normRepo = buildNormalizedPath(repoPath).replace(`\`, "/").toLower();
        StorageFinding[] outList;
        foreach (ref f; _snapshot.findings)
        {
            auto normFinding = buildNormalizedPath(f.repoRoot).replace(`\`, "/").toLower();
            auto normPath = buildNormalizedPath(f.path).replace(`\`, "/").toLower();
            if (normFinding == normRepo || normPath.startsWith(normRepo ~ "/"))
                outList ~= f;
        }
        return outList;
    }

    void startFullScanAsync() @trusted
    {
        if (_scanning || _cleaning)
            return;
        _scanning = true;
        _error = null;
        _statusLine = "Scanning workspace artifacts, stores, and Recycle Bin…";
        uiRebuild();

        auto root = _getCodeRoot !is null ? _getCodeRoot() : `Z:\code`;
        auto dataDir = _dataRoot;
        auto t = _getThresholds !is null ? _getThresholds() : StorageThresholds.init;
        auto profs = _profiles;
        StorageSnapshot res;

        runAsync("storage-scan", () @trusted {
            res = scanWorkspaceStorage(root, dataDir, t, profs, true, true, true);
        }, (string err) @trusted {
            _scanning = false;
            if (err.length)
            {
                _error = err;
                _statusLine = "Scan failed.";
            }
            else
            {
                _snapshot = res;
                _liveVolume = res.volume;
                _hasSnapshot = true;
                _statusLine = format("Scanned %d item(s) — %s reclaimable, %d alert(s).",
                    res.findings.length, formatBytes(res.totalReclaimableBytes),
                    res.warningCount + res.criticalCount);
            }
            notifyAlerts();
            uiRebuild();
        });
    }

    void cleanFindingInteractive(StorageFinding f) @trusted
    {
        if (_cleaning || _scanning)
            return;
        string actionDesc = f.cleanCommand.length
            ? format("Run `%s` for:\n\n%s\n%s (%s, %ud idle)", f.cleanCommand, f.label, f.path, formatBytes(f.logicalBytes), f.ageDays)
            : format("Remove:\n\n%s\n%s (%s, %ud idle)%s", f.label, f.path, formatBytes(f.logicalBytes), f.ageDays,
                f.rebuildsAutomatically ? "\n\nThis rebuilds automatically next time you build." : "\n\nThis cannot be undone.");
        if (!uiConfirm("Confirm Storage Cleanup", actionDesc))
            return;

        _cleaning = true;
        _statusLine = "Cleaning " ~ f.label ~ "…";
        uiRebuild();

        auto root = _getCodeRoot !is null ? _getCodeRoot() : `Z:\code`;
        string msg;
        bool ok;
        runAsync("storage-clean-one", () @trusted {
            ok = executeFindingCleanup(f, root, msg);
        }, (string err) @trusted {
            _cleaning = false;
            if (err.length || !ok)
                uiMessage("Cleanup Issue", err.length ? err : msg);
            else
                _statusLine = msg;
            refreshQuick();
            if (ok)
                startFullScanAsync();
            else
                uiRebuild();
        });
    }

    private void cleanStaleInteractive() @trusted
    {
        if (!_hasSnapshot || _cleaning || _scanning)
            return;
        StorageFinding[] targets;
        ulong totalBytes;
        foreach (ref f; _snapshot.findings)
        {
            if (f.severity == StorageSeverity.ok)
                continue;
            if (!f.reclaimable || f.deduped || f.isLegacyStoreVersion)
                continue;
            if (f.kind == ArtifactKind.vcsHistory || f.kind == ArtifactKind.recycleBin || f.kind == ArtifactKind.packageStore)
                continue;
            targets ~= f;
            totalBytes += f.logicalBytes;
        }
        if (!targets.length)
        {
            uiMessage("Nothing to Clean", "No reclaimable stale build/dependency caches currently exceed your thresholds.");
            return;
        }
        auto confirmMsg = format(
            "Clean %d stale project artifact(s) totaling %s?\n\nLegacy package stores, .git histories, and Recycle Bin are excluded from batch cleanup. Everything selected rebuilds automatically when you next build each project.",
            targets.length, formatBytes(totalBytes));
        if (!uiConfirm("Clean Stale Caches", confirmMsg))
            return;

        _cleaning = true;
        _statusLine = format("Cleaning %d stale cache(s)…", targets.length);
        uiRebuild();

        auto root = _getCodeRoot !is null ? _getCodeRoot() : `Z:\code`;
        size_t okCount, failCount;
        string lastErr;
        runAsync("storage-clean-batch", () @trusted {
            foreach (ref t; targets)
            {
                string m;
                if (executeFindingCleanup(t, root, m))
                    okCount++;
                else
                {
                    failCount++;
                    lastErr = m;
                }
            }
        }, (string err) @trusted {
            _cleaning = false;
            if (err.length || failCount > 0)
                uiMessage("Batch Cleanup Completed", format("Cleaned %d, failed %d.%s",
                    okCount, failCount, lastErr.length ? ("\nLast error: " ~ lastErr) : ""));
            else
                _statusLine = format("Cleaned %d stale cache(s) (%s).", okCount, formatBytes(totalBytes));
            refreshQuick();
            startFullScanAsync();
        });
    }

    private void emptyRecycleBinInteractive() @trusted
    {
        if (!_hasSnapshot || _cleaning || _scanning)
            return;
        foreach (ref f; _snapshot.findings)
        {
            if (f.kind == ArtifactKind.recycleBin)
            {
                cleanFindingInteractive(f);
                return;
            }
        }
    }

    Widget build() @trusted
    {
        const w = contentWidth() - 48f;
        auto t = _getThresholds !is null ? _getThresholds() : StorageThresholds.init;

        Widget[] kids = [
            PageHeader("Storage & Build Cache Monitor",
                "Tracks volume pressure, ecosystem deduplication models, and stale caches against your time + size thresholds."),
        ];

        // 1. Drive health & threshold summary card
        kids ~= buildDriveCard(w, t);

        if (_error.length)
            kids ~= Alert("Storage scan error", _error, AlertVariant.warning);

        if (!_hasSnapshot)
        {
            kids ~= hintSurface(
                VStack(
                    Label("No workspace scan saved yet", LabelStyle.headline),
                    Muted(format("Loaded %d ecosystem storage profile(s). Click Scan Workspace to measure build caches, dependency trees, package stores, .git histories, and Recycle Bin usage.",
                        _profiles.length), w)
                ).spacing(4).padding(12).alignItems(AlignItems.Stretch).width(Length.percent(100)),
                SurfaceRole.alertInfo, true
            );
            kids ~= buildProfileOverviewCard(w);
            return Col(kids).spacing(12);
        }

        // 2. Ecosystem breakdown card
        if (_snapshot.byEcosystem.length)
            kids ~= buildEcosystemBreakdown(w);

        // 3. Filter bar
        kids ~= Field(&_search, "Filter findings by path, repo, ecosystem, or rule…");
        kids ~= Chips(cast(const(char)[][]) filterLabels, _filterChip, (size_t idx) @trusted {
            _filterChip = idx;
            uiRebuild();
        }, contentWidth() - 24f);
        if (_selectedEcosystem.length)
        {
            kids ~= Row(
                Badge("Ecosystem: " ~ _selectedEcosystem, BadgeVariant.accent),
                Btn("Clear ecosystem filter", () @trusted {
                    _selectedEcosystem = "";
                    uiRebuild();
                }, ButtonVariant.plain)
            );
        }

        // 4. Findings list
        auto filtered = filterFindings();
        if (!filtered.length)
        {
            kids ~= Card(Muted("No findings match the current filter.", w));
        }
        else
        {
            Widget[] cards;
            size_t limit = filtered.length > 60 ? 60 : filtered.length;
            foreach (i; 0 .. limit)
                cards ~= buildFindingCard(filtered[i], w);
            if (filtered.length > limit)
                cards ~= Muted(format("Showing top %d of %d matching findings. Narrow the filter to inspect the rest.",
                    limit, filtered.length), w);
            kids ~= LongCol(cards, 8);
        }

        return Col(kids).spacing(12);
    }

    private Widget buildDriveCard(float w, const ref StorageThresholds t) @trusted
    {
        auto root = _getCodeRoot !is null ? _getCodeRoot() : `Z:\code`;
        BadgeVariant bv = _liveVolume.severity == StorageSeverity.critical ? BadgeVariant.destructive
            : (_liveVolume.severity == StorageSeverity.warning ? BadgeVariant.accent : BadgeVariant.secondary);

        string driveTitle = _liveVolume.valid
            ? format("Drive %s %s", _liveVolume.volumeRoot,
                _liveVolume.label.length ? ("(" ~ _liveVolume.label ~ ")") : "")
            : ("Workspace " ~ root);

        Widget[] hdr = [
            Label(driveTitle, LabelStyle.title3),
            Spacer(),
            Badge(_liveVolume.valid ? format("%.1f%% full · %s", _liveVolume.usedPercent, storageSeverityBadge(_liveVolume.severity))
                : "Volume unavailable", bv),
        ];

        string metrics = _liveVolume.valid
            ? format("%s used of %s · %s free · %s",
                formatBytes(_liveVolume.usedBytes), formatBytes(_liveVolume.totalBytes),
                formatBytes(_liveVolume.freeBytes),
                _liveVolume.fileSystem.length ? _liveVolume.fileSystem : "local FS")
            : ("Could not query volume statistics for " ~ root);

        string threshLine = format("Thresholds: Drive warn >= %u%% / crit >= %u%% · Artifacts >= %s & idle >= %ud · Warnings %s",
            t.driveWarnPercent, t.driveCriticalPercent,
            formatBytes(t.artifactWarnSizeMb * 1024UL * 1024UL), t.staleWarnDays,
            t.warningsEnabled ? "enabled" : "muted");

        bool hasBatchTargets = false;
        bool hasRecycleBin = false;
        if (_hasSnapshot)
        {
            foreach (ref f; _snapshot.findings)
            {
                if (f.kind == ArtifactKind.recycleBin && f.logicalBytes > 0)
                    hasRecycleBin = true;
                else if (f.severity != StorageSeverity.ok && f.reclaimable && !f.deduped
                    && !f.isLegacyStoreVersion && f.kind != ArtifactKind.vcsHistory && f.kind != ArtifactKind.packageStore)
                    hasBatchTargets = true;
            }
        }

        Act[] acts = [
            Act(_scanning ? "Scanning…" : "Scan Workspace", () @trusted { startFullScanAsync(); },
                ButtonVariant.accent, _scanning || _cleaning),
            Act("Clean Stale Caches…", () @trusted { cleanStaleInteractive(); },
                ButtonVariant.secondary, _scanning || _cleaning || !hasBatchTargets),
        ];
        if (hasRecycleBin)
            acts ~= Act("Empty Recycle Bin…", () @trusted { emptyRecycleBinInteractive(); },
                ButtonVariant.secondary, _scanning || _cleaning);
        if (_onOpenSettings !is null)
            acts ~= Act("Thresholds…", () @trusted { _onOpenSettings(); });

        Widget[] k = [
            WideRow(hdr),
            Para(metrics, LabelStyle.body, w),
            Muted(threshLine, w),
        ];
        if (_hasSnapshot)
        {
            k ~= Muted(format("Last scan: %s · %s reclaimable · %s deduped/hardlinked · %d warning(s) · %d critical",
                _snapshot.scannedAtIso, formatBytes(_snapshot.totalReclaimableBytes),
                formatBytes(_snapshot.totalDedupedBytes), _snapshot.warningCount, _snapshot.criticalCount), w);
        }
        if (_statusLine.length)
            k ~= Muted(_statusLine, w);
        k ~= Actions(acts);
        return Card(k);
    }

    private Widget buildProfileOverviewCard(float w) @trusted
    {
        Widget[] rows = [Label("Tracked Ecosystem Storage Profiles", LabelStyle.headline)];
        size_t shown = 0;
        foreach (ref p; _profiles)
        {
            if (shown >= 14)
                break;
            rows ~= Muted(format("• %s [%s] — %s", p.name, dedupModelBadge(p.dedupModel), p.dedupNotes), w);
            shown++;
        }
        if (_profiles.length > shown)
            rows ~= Muted(format("…and %d more tool profiles loaded from interaction-layouts/*.kdl.", _profiles.length - shown), w);
        return Card(rows);
    }

    private Widget buildEcosystemBreakdown(float w) @trusted
    {
        Widget[] rows = [Label("By Ecosystem (click to filter)", LabelStyle.headline)];
        size_t limit = _snapshot.byEcosystem.length > 10 ? 10 : _snapshot.byEcosystem.length;
        foreach (i; 0 .. limit)
        {
            const eco = _snapshot.byEcosystem[i];
            const id = eco.profileId;
            string line = format("%s  [%s]  ·  %s reclaimable",
                eco.profileName, dedupModelBadge(eco.dedupModel), formatBytes(eco.reclaimableBytes));
            if (eco.dedupedBytes > 0)
                line ~= format("  ·  %s deduped", formatBytes(eco.dedupedBytes));
            if (eco.alertCount > 0)
                line ~= format("  ·  %d alert(s)", eco.alertCount);
            rows ~= TextRow(line, _selectedEcosystem == id, () @trusted {
                _selectedEcosystem = (_selectedEcosystem == id) ? "" : id;
                uiRebuild();
            });
        }
        return Card(rows);
    }

    private StorageFinding[] filterFindings() @trusted
    {
        auto q = _search.value.strip().toLower();
        StorageFinding[] outList;
        foreach (ref f; _snapshot.findings)
        {
            if (_selectedEcosystem.length && f.profileId != _selectedEcosystem)
                continue;
            switch (_filterChip)
            {
            case 1: // Alerts
                if (f.severity == StorageSeverity.ok) continue;
                break;
            case 2: // Reclaimable
                if (!f.reclaimable || f.deduped) continue;
                break;
            case 3: // Build Caches
                if (f.kind != ArtifactKind.buildCache && f.kind != ArtifactKind.virtualenv) continue;
                break;
            case 4: // Stores
                if (f.kind != ArtifactKind.packageStore) continue;
                break;
            case 5: // VCS (.git)
                if (f.kind != ArtifactKind.vcsHistory) continue;
                break;
            case 6: // Deduped
                if (!f.deduped) continue;
                break;
            default:
                break;
            }
            if (q.length)
            {
                auto hay = (f.label ~ " " ~ f.path ~ " " ~ f.profileName ~ " " ~ f.profileId ~ " " ~ f.triggerReason).toLower();
                if (!hay.canFind(q))
                    continue;
            }
            outList ~= f;
        }
        return outList;
    }

    private Widget buildFindingCard(const StorageFinding f, float w) @trusted
    {
        BadgeVariant bv = f.severity == StorageSeverity.critical ? BadgeVariant.destructive
            : (f.severity == StorageSeverity.warning ? BadgeVariant.accent : BadgeVariant.secondary);

        string badgeText = f.deduped ? "DEDUPED" : storageSeverityBadge(f.severity);
        Widget[] top = [
            Badge(badgeText, bv),
            Badge(f.profileName, BadgeVariant.outline),
            Spacer(),
            Label(formatBytes(f.logicalBytes), LabelStyle.title3),
        ];

        string meta = format("%d file(s) · %ud idle · %s",
            f.fileCount, f.ageDays, dedupModelBadge(f.dedupModel));

        const copy = f;
        Act[] acts;
        if (f.kind == ArtifactKind.recycleBin)
            acts ~= Act("Empty Recycle Bin…", () @trusted { cleanFindingInteractive(copy); },
                ButtonVariant.secondary, _cleaning || _scanning);
        else if (f.kind == ArtifactKind.vcsHistory && f.cleanCommand.length)
            acts ~= Act("Run git gc…", () @trusted { cleanFindingInteractive(copy); },
                ButtonVariant.secondary, _cleaning || _scanning);
        else if (f.reclaimable && !f.deduped)
            acts ~= Act(f.cleanCommand.length ? "Clean…" : "Remove…",
                () @trusted { cleanFindingInteractive(copy); },
                ButtonVariant.secondary, _cleaning || _scanning);

        acts ~= Act("Open Folder", () @trusted { openPath(copy.path); });

        Widget[] k = [
            WideRow(top),
            Para(f.label, LabelStyle.headline, w),
            Muted(f.path, w),
            Muted(meta, w),
        ];
        if (f.triggerReason.length)
            k ~= Para(f.triggerReason, LabelStyle.secondary, w);
        k ~= Actions(acts);
        return Card(k);
    }
}
