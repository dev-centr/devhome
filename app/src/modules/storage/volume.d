/// Zero-UI, zero-external-dependency volume capacity and storage threshold helpers.
/// Shared between Vibrato GUI (`app`), headless CLI, and `helpersd`.
module modules.storage.volume;

import std.algorithm : clamp;
import std.conv : to;
import std.file : exists, readText;
import std.format : format;
import std.json : JSONType, JSONValue, parseJSON;
import std.path : buildPath, driveName;
import std.string : strip, toUpper;

/// Alert severity for a volume or storage finding.
enum StorageSeverity : int
{
    ok = 0,
    warning = 1,
    critical = 2,
}

/// Live disk capacity snapshot for a filesystem volume.
struct VolumeUsage
{
    string volumeRoot; /// e.g. `Z:\` or `/`
    string label;      /// e.g. `Code`
    string fileSystem; /// e.g. `ReFS`, `NTFS`, `ext4`
    ulong totalBytes;
    ulong freeBytes;
    ulong usedBytes;
    double usedPercent = 0.0;
    StorageSeverity severity = StorageSeverity.ok;
    bool valid = false;
}

/// User-configurable warning thresholds for drive capacity and stale artifacts.
struct StorageThresholds
{
    bool warningsEnabled = true;
    uint driveWarnPercent = 85;
    uint driveCriticalPercent = 95;
    ulong artifactWarnSizeMb = 2048;
    uint staleWarnDays = 14;
}

/// Lightweight summary loaded from `<dataRoot>/storage-snapshot.json` (no full scan required).
struct CachedStorageSummary
{
    bool available = false;
    string scannedAtIso;
    string codeRoot;
    ulong totalReclaimableBytes;
    size_t warningCount;
    size_t criticalCount;
    size_t findingCount;
}

/// Canonical path to the persisted storage scan snapshot.
string storageSnapshotPath(string dataRoot) @safe pure nothrow
{
    return buildPath(dataRoot, "storage-snapshot.json");
}

/// Evaluate drive capacity severity against user thresholds.
StorageSeverity evaluateVolumeSeverity(double usedPercent, bool valid, const ref StorageThresholds t) @safe pure nothrow
{
    if (!valid || !t.warningsEnabled)
        return StorageSeverity.ok;
    if (usedPercent >= cast(double) t.driveCriticalPercent)
        return StorageSeverity.critical;
    if (usedPercent >= cast(double) t.driveWarnPercent)
        return StorageSeverity.warning;
    return StorageSeverity.ok;
}

/// Extract normalized volume root (e.g. `Z:\` on Windows, `/` on POSIX).
string volumeRootForPath(string path) @safe pure
{
    auto p = path.strip();
    version (Windows)
    {
        if (p.length >= 2 && p[1] == ':')
            return [cast(char)(p[0] >= 'a' && p[0] <= 'z' ? p[0] - 32 : p[0]), ':', '\\'].idup;
        auto dn = driveName(p);
        if (dn.length >= 2)
            return dn.toUpper() ~ `\`;
        return `C:\`;
    }
    else
    {
        return "/";
    }
}

/// Query live capacity, filesystem label, and FS type for the volume hosting `path`.
VolumeUsage probeVolumeUsage(string path, StorageThresholds t = StorageThresholds.init) @trusted
{
    VolumeUsage v;
    v.volumeRoot = volumeRootForPath(path);

    version (Windows)
    {
        import core.sys.windows.windows : BOOL, DWORD, GetDiskFreeSpaceExW, GetVolumeInformationW,
            ULARGE_INTEGER;
        import std.utf : toUTF16z, toUTF8;

        auto rootW = v.volumeRoot.toUTF16z;
        ULARGE_INTEGER freeAvail, totalBytes, totalFree;
        if (GetDiskFreeSpaceExW(rootW, &freeAvail, &totalBytes, &totalFree) == 0)
            return v;

        v.totalBytes = totalBytes.QuadPart;
        v.freeBytes = freeAvail.QuadPart;
        v.usedBytes = v.totalBytes > v.freeBytes ? v.totalBytes - v.freeBytes : 0;
        v.usedPercent = v.totalBytes > 0
            ? (cast(double) v.usedBytes * 100.0 / cast(double) v.totalBytes)
            : 0.0;
        v.valid = v.totalBytes > 0;

        wchar[256] volNameBuf;
        wchar[64] fsNameBuf;
        DWORD serial = 0, maxComp = 0, flags = 0;
        if (GetVolumeInformationW(rootW, volNameBuf.ptr, cast(DWORD) volNameBuf.length,
                &serial, &maxComp, &flags, fsNameBuf.ptr, cast(DWORD) fsNameBuf.length) != 0)
        {
            size_t vl = 0;
            while (vl < volNameBuf.length && volNameBuf[vl] != 0) vl++;
            v.label = toUTF8(volNameBuf[0 .. vl]);
            size_t fl = 0;
            while (fl < fsNameBuf.length && fsNameBuf[fl] != 0) fl++;
            v.fileSystem = toUTF8(fsNameBuf[0 .. fl]);
        }
    }
    else
    {
        import core.sys.posix.sys.statvfs : statvfs, statvfs_t;
        import std.string : toStringz;

        statvfs_t st;
        if (statvfs(v.volumeRoot.toStringz, &st) != 0)
            return v;
        v.totalBytes = cast(ulong) st.f_blocks * cast(ulong) st.f_frsize;
        v.freeBytes = cast(ulong) st.f_bavail * cast(ulong) st.f_frsize;
        v.usedBytes = v.totalBytes > v.freeBytes ? v.totalBytes - v.freeBytes : 0;
        v.usedPercent = v.totalBytes > 0
            ? (cast(double) v.usedBytes * 100.0 / cast(double) v.totalBytes)
            : 0.0;
        v.valid = v.totalBytes > 0;
    }

    v.severity = evaluateVolumeSeverity(v.usedPercent, v.valid, t);
    return v;
}

/// Load `storage*` threshold fields from `<dataRoot>/ui-settings.json` with safe defaults.
StorageThresholds loadStorageThresholds(string dataRoot) @trusted
{
    StorageThresholds t;
    auto path = buildPath(dataRoot, "ui-settings.json");
    if (!exists(path))
        return t;
    try
    {
        auto j = parseJSON(readText(path));
        if (j.type != JSONType.object)
            return t;
        if ("storageWarningsEnabled" in j)
        {
            if (j["storageWarningsEnabled"].type == JSONType.true_)
                t.warningsEnabled = true;
            else if (j["storageWarningsEnabled"].type == JSONType.false_)
                t.warningsEnabled = false;
        }
        if ("storageDriveWarnPercent" in j && j["storageDriveWarnPercent"].type == JSONType.integer)
            t.driveWarnPercent = cast(uint) clamp(j["storageDriveWarnPercent"].integer, 50L, 98L);
        if ("storageDriveCriticalPercent" in j && j["storageDriveCriticalPercent"].type == JSONType.integer)
            t.driveCriticalPercent = cast(uint) clamp(j["storageDriveCriticalPercent"].integer, 60L, 99L);
        if (t.driveCriticalPercent <= t.driveWarnPercent)
            t.driveCriticalPercent = cast(uint) clamp(cast(int) t.driveWarnPercent + 5, 60, 99);
        if ("storageArtifactWarnSizeMb" in j && j["storageArtifactWarnSizeMb"].type == JSONType.integer)
            t.artifactWarnSizeMb = cast(ulong) clamp(j["storageArtifactWarnSizeMb"].integer, 128L, 102400L);
        if ("storageStaleWarnDays" in j && j["storageStaleWarnDays"].type == JSONType.integer)
            t.staleWarnDays = cast(uint) clamp(j["storageStaleWarnDays"].integer, 1L, 365L);
    }
    catch (Exception)
    {
    }
    return t;
}

/// Load compact summary metadata from `<dataRoot>/storage-snapshot.json`.
CachedStorageSummary loadCachedStorageSummary(string dataRoot) @trusted
{
    CachedStorageSummary s;
    auto path = storageSnapshotPath(dataRoot);
    if (!exists(path))
        return s;
    try
    {
        auto j = parseJSON(readText(path));
        if (j.type != JSONType.object)
            return s;
        s.available = true;
        if ("scannedAtIso" in j && j["scannedAtIso"].type == JSONType.string)
            s.scannedAtIso = j["scannedAtIso"].str;
        if ("codeRoot" in j && j["codeRoot"].type == JSONType.string)
            s.codeRoot = j["codeRoot"].str;
        if ("totalReclaimableBytes" in j && j["totalReclaimableBytes"].type == JSONType.integer)
            s.totalReclaimableBytes = cast(ulong) j["totalReclaimableBytes"].integer;
        else if ("totalReclaimableBytes" in j && j["totalReclaimableBytes"].type == JSONType.uinteger)
            s.totalReclaimableBytes = j["totalReclaimableBytes"].uinteger;
        if ("warningCount" in j && j["warningCount"].type == JSONType.integer)
            s.warningCount = cast(size_t) j["warningCount"].integer;
        if ("criticalCount" in j && j["criticalCount"].type == JSONType.integer)
            s.criticalCount = cast(size_t) j["criticalCount"].integer;
        if ("findings" in j && j["findings"].type == JSONType.array)
            s.findingCount = j["findings"].array.length;
    }
    catch (Exception)
    {
    }
    return s;
}

/// Human-readable binary byte size (GiB / MiB / KiB / B).
string formatBytes(ulong bytes) @safe
{
    enum double KiB = 1024.0;
    enum double MiB = 1024.0 * 1024.0;
    enum double GiB = 1024.0 * 1024.0 * 1024.0;
    enum double TiB = 1024.0 * 1024.0 * 1024.0 * 1024.0;

    if (bytes >= cast(ulong) TiB)
        return format("%.2f TiB", cast(double) bytes / TiB);
    if (bytes >= cast(ulong) GiB)
        return format("%.2f GiB", cast(double) bytes / GiB);
    if (bytes >= cast(ulong) MiB)
        return format("%.1f MiB", cast(double) bytes / MiB);
    if (bytes >= cast(ulong) KiB)
        return format("%.0f KiB", cast(double) bytes / KiB);
    return to!string(bytes) ~ " B";
}

/// Human-readable badge for a `StorageSeverity`.
string storageSeverityBadge(StorageSeverity s) @safe pure nothrow
{
    final switch (s)
    {
    case StorageSeverity.ok:
        return "OK";
    case StorageSeverity.warning:
        return "WARNING";
    case StorageSeverity.critical:
        return "CRITICAL";
    }
}

unittest
{
    StorageThresholds t;
    t.warningsEnabled = true;
    t.driveWarnPercent = 85;
    t.driveCriticalPercent = 95;
    assert(evaluateVolumeSeverity(70.0, true, t) == StorageSeverity.ok);
    assert(evaluateVolumeSeverity(85.0, true, t) == StorageSeverity.warning);
    assert(evaluateVolumeSeverity(94.9, true, t) == StorageSeverity.warning);
    assert(evaluateVolumeSeverity(95.0, true, t) == StorageSeverity.critical);
    assert(evaluateVolumeSeverity(99.3, false, t) == StorageSeverity.ok);
    t.warningsEnabled = false;
    assert(evaluateVolumeSeverity(99.3, true, t) == StorageSeverity.ok);

    assert(formatBytes(0) == "0 B");
    assert(formatBytes(512) == "512 B");
    assert(formatBytes(2048) == "2 KiB");
    assert(formatBytes(5 * 1024 * 1024) == "5.0 MiB");
    assert(formatBytes(2UL * 1024 * 1024 * 1024) == "2.00 GiB");
}
