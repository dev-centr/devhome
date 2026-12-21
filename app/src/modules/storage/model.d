/// Data models, time+size threshold evaluation, aggregation, and JSON persistence
/// for Vibrato's ecosystem-driven Storage & Build Cache Monitor.
module modules.storage.model;

public import modules.storage.volume;

import std.algorithm : max, sort;
import std.conv : to;
import std.file : exists, mkdirRecurse, readText;
import std.format : format;
import std.json : JSONType, JSONValue, parseJSON;
import std.path : dirName;
import std.string : strip, toLower;
import uniconfig.core.atomic_io : atomicWriteFile;

/// Classification of a tracked storage artifact or cache directory.
enum ArtifactKind : string
{
    buildCache = "build-cache",
    dependencyTree = "dependency-tree",
    packageStore = "package-store",
    vcsHistory = "vcs-history",
    virtualenv = "virtualenv",
    recycleBin = "recycle-bin",
    other = "other",
}

/// How a tool/ecosystem deduplicates dependencies or compiled artifacts across projects.
enum DedupModel : string
{
    none = "none",
    isolated = "isolated",
    sharedCache = "shared-cache",
    hardlinkStore = "hardlink-store",
    reflinkStore = "reflink-store",
}

/// Declarative per-project artifact rule loaded from a profile's `storage { artifact { ... } }` block.
struct ArtifactRule
{
    string id;
    string label;
    ArtifactKind kind = ArtifactKind.buildCache;
    string path;                 /// Basename (e.g. "target") or relative subpath (e.g. "src-tauri/target")
    string detectBy;             /// Pipe-separated sibling markers/globs in owning dir (empty = match by path alone)
    bool recursive = true;
    bool reclaimable = true;
    bool rebuildsAutomatically = true;
    bool deduped = false;
    string cleanCommand;         /// Safe CLI command run in owning project dir (empty = direct safe removal)
    ulong defaultWarnSizeMb = 2048;
    uint defaultWarnStaleDays = 14;
    string notes;
}

/// Declarative shared package store rule loaded from a profile's `storage { store { ... } }` block.
struct StoreRule
{
    string id;
    string label;
    string scope_;               /// "per-volume" | "user-home"
    string pathPattern;          /// Volume-root or user-home relative path
    bool multiVersionCheck = false;
    string pruneCommand;
    ulong defaultWarnSizeMb = 8192;
    uint defaultWarnStaleDays = 30;
    string notes;
}

/// Storage profile parsed from a tool/ecosystem KDL file.
struct EcosystemStorageProfile
{
    string id;
    string name;
    string stackRef;
    DedupModel dedupModel = DedupModel.isolated;
    string dedupNotes;
    ArtifactRule[] artifacts;
    StoreRule[] stores;
}

/// One discovered directory, store, or Recycle Bin entry with measured usage and threshold verdict.
struct StorageFinding
{
    string id;
    string profileId;
    string profileName;
    string ruleId;
    string label;
    ArtifactKind kind = ArtifactKind.buildCache;
    DedupModel dedupModel = DedupModel.isolated;
    string path;
    string repoRoot;
    ulong logicalBytes;
    ulong fileCount;
    uint ageDays;
    bool deduped;
    bool reclaimable = true;
    bool rebuildsAutomatically = true;
    bool isLegacyStoreVersion;
    string cleanCommand;
    string notes;
    StorageSeverity severity = StorageSeverity.ok;
    string triggerReason;
}

/// Aggregated disk usage for one ecosystem profile.
struct EcosystemSummary
{
    string profileId;
    string profileName;
    DedupModel dedupModel = DedupModel.isolated;
    string dedupNotes;
    ulong logicalBytes;
    ulong reclaimableBytes;
    ulong dedupedBytes;
    size_t findingCount;
    size_t alertCount;
}

/// Complete persisted scan snapshot (`storage-snapshot.json`).
struct StorageSnapshot
{
    string schemaVersion = "1.0.0";
    string scannedAtIso;
    string codeRoot;
    VolumeUsage volume;
    StorageThresholds thresholds;
    ulong totalLogicalBytes;
    ulong totalReclaimableBytes;
    ulong totalDedupedBytes;
    size_t warningCount;
    size_t criticalCount;
    StorageFinding[] findings;
    EcosystemSummary[] byEcosystem;
}

ArtifactKind parseArtifactKind(string s) @safe pure
{
    switch (s.strip().toLower())
    {
    case "build-cache":
        return ArtifactKind.buildCache;
    case "dependency-tree":
        return ArtifactKind.dependencyTree;
    case "package-store":
        return ArtifactKind.packageStore;
    case "vcs-history":
        return ArtifactKind.vcsHistory;
    case "virtualenv":
        return ArtifactKind.virtualenv;
    case "recycle-bin":
        return ArtifactKind.recycleBin;
    default:
        return ArtifactKind.other;
    }
}

DedupModel parseDedupModel(string s) @safe pure
{
    switch (s.strip().toLower())
    {
    case "none":
        return DedupModel.none;
    case "isolated":
        return DedupModel.isolated;
    case "shared-cache":
        return DedupModel.sharedCache;
    case "hardlink-store":
        return DedupModel.hardlinkStore;
    case "reflink-store":
        return DedupModel.reflinkStore;
    default:
        return DedupModel.isolated;
    }
}

string dedupModelBadge(DedupModel m) @safe pure nothrow
{
    final switch (m)
    {
    case DedupModel.none:
        return "NO DEDUP";
    case DedupModel.isolated:
        return "ISOLATED";
    case DedupModel.sharedCache:
        return "SHARED CACHE";
    case DedupModel.hardlinkStore:
        return "HARDLINKED";
    case DedupModel.reflinkStore:
        return "REFLINKED";
    }
}

/// Pure time + size threshold evaluator for a single storage finding.
void evaluateFindingSeverity(
    ref StorageFinding f,
    const ref ArtifactRule rule,
    const ref VolumeUsage vol,
    const ref StorageThresholds t
) @safe
{
    const ulong mb = 1024UL * 1024UL;
    const ulong sizeMb = f.logicalBytes / mb;

    if (!t.warningsEnabled)
    {
        f.severity = StorageSeverity.ok;
        f.triggerReason = "Storage warnings disabled in Settings.";
        return;
    }

    if (f.deduped)
    {
        f.severity = StorageSeverity.ok;
        f.triggerReason = format("Hardlinked/reflinked to shared store (%s logical; not unique disk space)",
            formatBytes(f.logicalBytes));
        return;
    }

    const ulong effectiveSizeMb = t.artifactWarnSizeMb > 0
        ? t.artifactWarnSizeMb
        : (rule.defaultWarnSizeMb > 0 ? rule.defaultWarnSizeMb : 2048UL);
    const uint effectiveStaleDays = t.staleWarnDays > 0
        ? t.staleWarnDays
        : (rule.defaultWarnStaleDays > 0 ? rule.defaultWarnStaleDays : 14u);

    if (f.kind == ArtifactKind.recycleBin)
    {
        if (sizeMb >= 4096 || (sizeMb >= 512 && vol.severity == StorageSeverity.critical))
        {
            f.severity = StorageSeverity.critical;
            f.triggerReason = format("Recycle Bin holds %s%s",
                formatBytes(f.logicalBytes),
                vol.severity == StorageSeverity.critical ? " on critical volume" : " (>= 4 GiB)");
        }
        else if (sizeMb >= 1024)
        {
            f.severity = StorageSeverity.warning;
            f.triggerReason = format("Recycle Bin holds %s (>= 1 GiB)", formatBytes(f.logicalBytes));
        }
        else
        {
            f.severity = StorageSeverity.ok;
            f.triggerReason = format("Below threshold (%s)", formatBytes(f.logicalBytes));
        }
        return;
    }

    if (f.isLegacyStoreVersion)
    {
        if (vol.severity == StorageSeverity.critical && sizeMb >= 512)
        {
            f.severity = StorageSeverity.critical;
            f.triggerReason = format("Legacy store version (%s) not shared with active version on critical volume",
                formatBytes(f.logicalBytes));
        }
        else if (sizeMb >= 512 && f.ageDays >= effectiveStaleDays)
        {
            f.severity = StorageSeverity.warning;
            f.triggerReason = format("Legacy store version: %s (>= 512 MiB) & idle %ud (>= %ud)",
                formatBytes(f.logicalBytes), f.ageDays, effectiveStaleDays);
        }
        else
        {
            f.severity = StorageSeverity.ok;
            f.triggerReason = format("Legacy store version (%s, %ud idle)", formatBytes(f.logicalBytes), f.ageDays);
        }
        return;
    }

    if (f.kind == ArtifactKind.packageStore)
    {
        const ulong storeSizeMb = max(effectiveSizeMb * 4UL, 8192UL);
        if (vol.severity == StorageSeverity.critical && sizeMb >= storeSizeMb)
        {
            f.severity = StorageSeverity.critical;
            f.triggerReason = format("Shared store %s (>= %.1f GiB) on critical volume",
                formatBytes(f.logicalBytes), cast(double) storeSizeMb / 1024.0);
        }
        else if (sizeMb >= storeSizeMb && f.ageDays >= effectiveStaleDays)
        {
            f.severity = StorageSeverity.warning;
            f.triggerReason = format("Shared store %s (>= %.1f GiB) & idle %ud (>= %ud)",
                formatBytes(f.logicalBytes), cast(double) storeSizeMb / 1024.0, f.ageDays, effectiveStaleDays);
        }
        else
        {
            f.severity = StorageSeverity.ok;
            f.triggerReason = format("Active shared store (%s, threshold %.1f GiB & %ud idle)",
                formatBytes(f.logicalBytes), cast(double) storeSizeMb / 1024.0, effectiveStaleDays);
        }
        return;
    }

    const bool meetsSize = sizeMb >= effectiveSizeMb;
    const bool meetsTime = f.ageDays >= effectiveStaleDays;

    if ((meetsSize && meetsTime && sizeMb >= effectiveSizeMb * 4UL)
        || (meetsSize && vol.severity == StorageSeverity.critical)
        || (sizeMb >= effectiveSizeMb * 8UL))
    {
        f.severity = StorageSeverity.critical;
        if (meetsSize && vol.severity == StorageSeverity.critical)
            f.triggerReason = format("%s (>= %s) on critical drive (%.1f%% full)",
                formatBytes(f.logicalBytes), formatBytes(effectiveSizeMb * mb), vol.usedPercent);
        else if (sizeMb >= effectiveSizeMb * 8UL)
            f.triggerReason = format("%s (>= 8x threshold %s)",
                formatBytes(f.logicalBytes), formatBytes(effectiveSizeMb * mb));
        else
            f.triggerReason = format("%s (>= 4x %s) & idle %ud (>= %ud)",
                formatBytes(f.logicalBytes), formatBytes(effectiveSizeMb * mb), f.ageDays, effectiveStaleDays);
    }
    else if (meetsSize && meetsTime)
    {
        f.severity = StorageSeverity.warning;
        f.triggerReason = format("%s (>= %s) & idle %ud (>= %ud)",
            formatBytes(f.logicalBytes), formatBytes(effectiveSizeMb * mb), f.ageDays, effectiveStaleDays);
    }
    else if (meetsSize && !meetsTime)
    {
        f.severity = StorageSeverity.ok;
        f.triggerReason = format("Active (%ud idle < %ud threshold) — %s",
            f.ageDays, effectiveStaleDays, formatBytes(f.logicalBytes));
    }
    else if (!meetsSize && meetsTime)
    {
        f.severity = StorageSeverity.ok;
        f.triggerReason = format("Below size threshold (%s < %s, %ud idle)",
            formatBytes(f.logicalBytes), formatBytes(effectiveSizeMb * mb), f.ageDays);
    }
    else
    {
        f.severity = StorageSeverity.ok;
        f.triggerReason = format("Within thresholds (%s, %ud idle)", formatBytes(f.logicalBytes), f.ageDays);
    }
}

/// Sort findings by severity (critical -> warning -> ok), then largest first.
void sortFindings(StorageFinding[] findings) @safe pure
{
    findings.sort!((a, b) {
        if (a.severity != b.severity)
            return cast(int) a.severity > cast(int) b.severity;
        if (a.logicalBytes != b.logicalBytes)
            return a.logicalBytes > b.logicalBytes;
        return a.path < b.path;
    });
}

/// Aggregate findings per ecosystem and compute snapshot totals.
void recomputeSnapshotTotals(ref StorageSnapshot snap, const(EcosystemStorageProfile)[] profiles) @safe
{
    snap.totalLogicalBytes = 0;
    snap.totalReclaimableBytes = 0;
    snap.totalDedupedBytes = 0;
    snap.warningCount = 0;
    snap.criticalCount = 0;

    EcosystemSummary[string] map;
    foreach (ref p; profiles)
    {
        EcosystemSummary s;
        s.profileId = p.id;
        s.profileName = p.name;
        s.dedupModel = p.dedupModel;
        s.dedupNotes = p.dedupNotes;
        map[p.id] = s;
    }

    foreach (ref f; snap.findings)
    {
        snap.totalLogicalBytes += f.logicalBytes;
        if (f.deduped)
            snap.totalDedupedBytes += f.logicalBytes;
        else if (f.reclaimable)
            snap.totalReclaimableBytes += f.logicalBytes;

        if (f.severity == StorageSeverity.warning)
            snap.warningCount++;
        else if (f.severity == StorageSeverity.critical)
            snap.criticalCount++;

        EcosystemSummary* s = f.profileId in map;
        if (s is null)
        {
            EcosystemSummary ns;
            ns.profileId = f.profileId;
            ns.profileName = f.profileName.length ? f.profileName : f.profileId;
            ns.dedupModel = f.dedupModel;
            map[f.profileId] = ns;
            s = f.profileId in map;
        }
        s.logicalBytes += f.logicalBytes;
        if (f.deduped)
            s.dedupedBytes += f.logicalBytes;
        else if (f.reclaimable)
            s.reclaimableBytes += f.logicalBytes;
        s.findingCount++;
        if (f.severity != StorageSeverity.ok)
            s.alertCount++;
    }

    EcosystemSummary[] list;
    foreach (ref v; map.byValue)
    {
        if (v.findingCount > 0)
            list ~= v;
    }
    list.sort!((a, b) {
        if (a.alertCount != b.alertCount)
            return a.alertCount > b.alertCount;
        if (a.reclaimableBytes != b.reclaimableBytes)
            return a.reclaimableBytes > b.reclaimableBytes;
        return a.logicalBytes > b.logicalBytes;
    });
    snap.byEcosystem = list;
}

/// Re-evaluate all findings in a snapshot against fresh volume usage and thresholds.
void reevaluateSnapshot(ref StorageSnapshot snap, const(VolumeUsage) vol, const(StorageThresholds) t,
    const(EcosystemStorageProfile)[] profiles) @safe
{
    snap.volume = vol;
    snap.thresholds = t;

    ArtifactRule[string] rulesByKey;
    foreach (ref p; profiles)
        foreach (ref r; p.artifacts)
            rulesByKey[p.id ~ ":" ~ r.id] = r;

    foreach (ref f; snap.findings)
    {
        ArtifactRule rule;
        if (auto rp = (f.profileId ~ ":" ~ f.ruleId) in rulesByKey)
            rule = *rp;
        evaluateFindingSeverity(f, rule, vol, t);
    }
    sortFindings(snap.findings);
    recomputeSnapshotTotals(snap, profiles);
}

JSONValue snapshotToJson(const ref StorageSnapshot snap) @trusted
{
    JSONValue root = JSONValue.emptyObject;
    root["schemaVersion"] = snap.schemaVersion;
    root["scannedAtIso"] = snap.scannedAtIso;
    root["codeRoot"] = snap.codeRoot;
    root["totalLogicalBytes"] = cast(long) snap.totalLogicalBytes;
    root["totalReclaimableBytes"] = cast(long) snap.totalReclaimableBytes;
    root["totalDedupedBytes"] = cast(long) snap.totalDedupedBytes;
    root["warningCount"] = cast(long) snap.warningCount;
    root["criticalCount"] = cast(long) snap.criticalCount;

    JSONValue vj = JSONValue.emptyObject;
    vj["volumeRoot"] = snap.volume.volumeRoot;
    vj["label"] = snap.volume.label;
    vj["fileSystem"] = snap.volume.fileSystem;
    vj["totalBytes"] = cast(long) snap.volume.totalBytes;
    vj["freeBytes"] = cast(long) snap.volume.freeBytes;
    vj["usedBytes"] = cast(long) snap.volume.usedBytes;
    vj["usedPercent"] = snap.volume.usedPercent;
    vj["severity"] = cast(int) snap.volume.severity;
    vj["valid"] = snap.volume.valid;
    root["volume"] = vj;

    JSONValue arr = JSONValue.emptyArray;
    foreach (ref f; snap.findings)
    {
        JSONValue fj = JSONValue.emptyObject;
        fj["id"] = f.id;
        fj["profileId"] = f.profileId;
        fj["profileName"] = f.profileName;
        fj["ruleId"] = f.ruleId;
        fj["label"] = f.label;
        fj["kind"] = cast(string) f.kind;
        fj["dedupModel"] = cast(string) f.dedupModel;
        fj["path"] = f.path;
        fj["repoRoot"] = f.repoRoot;
        fj["logicalBytes"] = cast(long) f.logicalBytes;
        fj["fileCount"] = cast(long) f.fileCount;
        fj["ageDays"] = cast(long) f.ageDays;
        fj["deduped"] = f.deduped;
        fj["reclaimable"] = f.reclaimable;
        fj["rebuildsAutomatically"] = f.rebuildsAutomatically;
        fj["isLegacyStoreVersion"] = f.isLegacyStoreVersion;
        fj["cleanCommand"] = f.cleanCommand;
        fj["notes"] = f.notes;
        fj["severity"] = cast(int) f.severity;
        fj["triggerReason"] = f.triggerReason;
        arr.array ~= fj;
    }
    root["findings"] = arr;
    return root;
}

private string jStr(const ref JSONValue j, string key) @trusted
{
    if (j.type != JSONType.object)
        return "";
    auto p = key in j;
    return (p !is null && p.type == JSONType.string) ? p.str : "";
}

private long jInt(const ref JSONValue j, string key, long def = 0) @trusted
{
    if (j.type != JSONType.object)
        return def;
    auto p = key in j;
    if (p is null)
        return def;
    if (p.type == JSONType.integer)
        return p.integer;
    if (p.type == JSONType.uinteger)
        return cast(long) p.uinteger;
    return def;
}

private bool jBool(const ref JSONValue j, string key, bool def = false) @trusted
{
    if (j.type != JSONType.object)
        return def;
    auto p = key in j;
    if (p is null)
        return def;
    if (p.type == JSONType.true_)
        return true;
    if (p.type == JSONType.false_)
        return false;
    return def;
}

StorageSnapshot snapshotFromJson(const ref JSONValue root, const(EcosystemStorageProfile)[] profiles = null) @trusted
{
    StorageSnapshot snap;
    if (root.type != JSONType.object)
        return snap;
    snap.schemaVersion = jStr(root, "schemaVersion");
    snap.scannedAtIso = jStr(root, "scannedAtIso");
    snap.codeRoot = jStr(root, "codeRoot");

    if (auto vj = "volume" in root)
    {
        if (vj.type == JSONType.object)
        {
            snap.volume.volumeRoot = jStr(*vj, "volumeRoot");
            snap.volume.label = jStr(*vj, "label");
            snap.volume.fileSystem = jStr(*vj, "fileSystem");
            snap.volume.totalBytes = cast(ulong) jInt(*vj, "totalBytes");
            snap.volume.freeBytes = cast(ulong) jInt(*vj, "freeBytes");
            snap.volume.usedBytes = cast(ulong) jInt(*vj, "usedBytes");
            if (auto up = "usedPercent" in *vj)
            {
                if (up.type == JSONType.float_)
                    snap.volume.usedPercent = up.floating;
                else if (up.type == JSONType.integer)
                    snap.volume.usedPercent = cast(double) up.integer;
            }
            snap.volume.severity = cast(StorageSeverity) jInt(*vj, "severity");
            snap.volume.valid = jBool(*vj, "valid");
        }
    }

    if (auto arr = "findings" in root)
    {
        if (arr.type == JSONType.array)
        {
            foreach (ref fj; arr.array)
            {
                if (fj.type != JSONType.object)
                    continue;
                StorageFinding f;
                f.id = jStr(fj, "id");
                f.profileId = jStr(fj, "profileId");
                f.profileName = jStr(fj, "profileName");
                f.ruleId = jStr(fj, "ruleId");
                f.label = jStr(fj, "label");
                f.kind = parseArtifactKind(jStr(fj, "kind"));
                f.dedupModel = parseDedupModel(jStr(fj, "dedupModel"));
                f.path = jStr(fj, "path");
                f.repoRoot = jStr(fj, "repoRoot");
                f.logicalBytes = cast(ulong) jInt(fj, "logicalBytes");
                f.fileCount = cast(ulong) jInt(fj, "fileCount");
                f.ageDays = cast(uint) jInt(fj, "ageDays");
                f.deduped = jBool(fj, "deduped");
                f.reclaimable = jBool(fj, "reclaimable", true);
                f.rebuildsAutomatically = jBool(fj, "rebuildsAutomatically", true);
                f.isLegacyStoreVersion = jBool(fj, "isLegacyStoreVersion");
                f.cleanCommand = jStr(fj, "cleanCommand");
                f.notes = jStr(fj, "notes");
                f.severity = cast(StorageSeverity) jInt(fj, "severity");
                f.triggerReason = jStr(fj, "triggerReason");
                snap.findings ~= f;
            }
        }
    }

    recomputeSnapshotTotals(snap, profiles);
    return snap;
}

void saveStorageSnapshot(string dataRoot, const ref StorageSnapshot snap) @trusted
{
    auto path = storageSnapshotPath(dataRoot);
    auto parent = dirName(path);
    if (!exists(parent))
        mkdirRecurse(parent);
    atomicWriteFile(path, snapshotToJson(snap).toPrettyString());
}

bool loadStorageSnapshot(string dataRoot, out StorageSnapshot snap, const(EcosystemStorageProfile)[] profiles = null) @trusted
{
    auto path = storageSnapshotPath(dataRoot);
    if (!exists(path))
        return false;
    try
    {
        auto root = parseJSON(readText(path));
        snap = snapshotFromJson(root, profiles);
        return true;
    }
    catch (Exception)
    {
        return false;
    }
}

unittest
{
    enum ulong GiB = 1024UL * 1024 * 1024;
    StorageThresholds t;
    t.warningsEnabled = true;
    t.artifactWarnSizeMb = 2048;
    t.staleWarnDays = 14;

    VolumeUsage healthyVol;
    healthyVol.valid = true;
    healthyVol.usedPercent = 60.0;
    healthyVol.severity = StorageSeverity.ok;

    VolumeUsage criticalVol;
    criticalVol.valid = true;
    criticalVol.usedPercent = 99.3;
    criticalVol.severity = StorageSeverity.critical;

    ArtifactRule rustRule;
    rustRule.id = "cargo-target";
    rustRule.defaultWarnSizeMb = 2048;
    rustRule.defaultWarnStaleDays = 14;

    // 1. Time only (small + stale) -> ok
    StorageFinding f;
    f.kind = ArtifactKind.buildCache;
    f.logicalBytes = 500UL * 1024 * 1024;
    f.ageDays = 45;
    evaluateFindingSeverity(f, rustRule, healthyVol, t);
    assert(f.severity == StorageSeverity.ok);

    // 2. Size only on healthy drive (large + fresh) -> ok
    f.logicalBytes = 4UL * GiB;
    f.ageDays = 2;
    evaluateFindingSeverity(f, rustRule, healthyVol, t);
    assert(f.severity == StorageSeverity.ok);

    // 3. Time + size both met -> warning
    f.logicalBytes = 4UL * GiB;
    f.ageDays = 20;
    evaluateFindingSeverity(f, rustRule, healthyVol, t);
    assert(f.severity == StorageSeverity.warning);

    // 4. Size met + critical drive -> critical
    f.logicalBytes = 3UL * GiB;
    f.ageDays = 1;
    evaluateFindingSeverity(f, rustRule, criticalVol, t);
    assert(f.severity == StorageSeverity.critical);

    // 5. Huge runaway artifact (>= 8x threshold) -> critical even on healthy drive
    f.logicalBytes = 20UL * GiB;
    f.ageDays = 0;
    evaluateFindingSeverity(f, rustRule, healthyVol, t);
    assert(f.severity == StorageSeverity.critical);

    // 6. Deduped pnpm node_modules -> ok and excluded from reclaimable totals
    StorageFinding pnpmNm;
    pnpmNm.profileId = "pnpm";
    pnpmNm.kind = ArtifactKind.dependencyTree;
    pnpmNm.logicalBytes = 5UL * GiB;
    pnpmNm.ageDays = 60;
    pnpmNm.deduped = true;
    pnpmNm.reclaimable = true;
    evaluateFindingSeverity(pnpmNm, rustRule, criticalVol, t);
    assert(pnpmNm.severity == StorageSeverity.ok);

    // 7. Legacy store version -> warning when >= 512 MiB & stale
    StorageFinding legacyStore;
    legacyStore.profileId = "pnpm";
    legacyStore.kind = ArtifactKind.packageStore;
    legacyStore.isLegacyStoreVersion = true;
    legacyStore.logicalBytes = 14UL * GiB;
    legacyStore.ageDays = 30;
    evaluateFindingSeverity(legacyStore, rustRule, healthyVol, t);
    assert(legacyStore.severity == StorageSeverity.warning);

    // 8. Aggregation & JSON round-trip
    StorageSnapshot snap;
    snap.scannedAtIso = "2026-12-20T20:00:00Z";
    snap.codeRoot = `Z:\code`;
    snap.volume = criticalVol;
    f.profileId = "rust";
    f.reclaimable = true;
    snap.findings = [f, pnpmNm, legacyStore];
    recomputeSnapshotTotals(snap, null);
    assert(snap.totalDedupedBytes == 5UL * GiB);
    assert(snap.totalReclaimableBytes == 34UL * GiB);

    auto jSnap = snapshotToJson(snap);
    auto roundTrip = snapshotFromJson(jSnap);
    assert(roundTrip.findings.length == 3);
    assert(roundTrip.totalDedupedBytes == 5UL * GiB);
    assert(roundTrip.totalReclaimableBytes == 34UL * GiB);
}
