/// Fast, reparse-safe workspace storage scanner and safe cleanup executor.
module modules.storage.scanner;

import modules.storage.model;
import modules.storage.profiles;
import std.algorithm : canFind, endsWith, sort, startsWith;
import std.conv : ConvException, to;
import std.datetime.systime : Clock, SysTime;
import std.file : dirEntries, exists, getSize, isDir, isFile, rmdirRecurse, setAttributes, SpanMode, timeLastModified;
import std.format : format;
import std.path : baseName, buildNormalizedPath, buildPath, dirName;
import std.process : Config, execute;
import std.string : replace, strip, toLower;

version (Windows)
{
    import core.sys.windows.windows;
    import std.utf : toUTF16z;

    pragma(lib, "shell32");

    private enum uint SHERB_NOCONFIRMATION = 0x00000001;
    private enum uint SHERB_NOPROGRESSUI = 0x00000002;
    private enum uint SHERB_NOSOUND = 0x00000004;
    private enum DWORD FIND_FIRST_EX_LARGE_FETCH = 2;
    private extern (Windows) HRESULT SHEmptyRecycleBinW(HWND hwnd, LPCWSTR pszRootPath, DWORD dwFlags);

    private string toLongPath(string p) @safe pure
    {
        if (p.startsWith(`\\?\`))
            return p;
        if (p.startsWith(`\\`))
            return `\\?\UNC\` ~ p[2 .. $];
        if (p.length >= 2 && p[1] == ':')
            return `\\?\` ~ p.replace("/", `\`);
        return p;
    }

    private ulong filetimeToUlong(const FILETIME ft) @safe pure nothrow @nogc
    {
        return (cast(ulong) ft.dwHighDateTime << 32) | cast(ulong) ft.dwLowDateTime;
    }

    private uint filetimeToAgeDays(ulong latestFt, ulong nowFt) @safe pure nothrow @nogc
    {
        if (latestFt == 0 || nowFt <= latestFt)
            return 0;
        enum ulong ticksPerDay = 86400UL * 10_000_000UL;
        return cast(uint)((nowFt - latestFt) / ticksPerDay);
    }

    private ulong currentFiletime() @trusted nothrow
    {
        FILETIME ft;
        GetSystemTimeAsFileTime(&ft);
        return filetimeToUlong(ft);
    }
}

/// Measured directory stats returned by `measureDirectoryFast`.
struct DirMeasure
{
    ulong bytes;
    ulong fileCount;
    ulong latestWriteFt;
    uint ageDays;
}

/// Fast recursive directory sizing that skips symlinks/junctions (`FILE_ATTRIBUTE_REPARSE_POINT`)
/// and supports Windows `\\?\` extended-length paths.
DirMeasure measureDirectoryFast(string dirPath) @trusted
{
    DirMeasure m;
    if (!dirPath.length || !exists(dirPath))
        return m;

    version (Windows)
    {
        ulong nowFt = currentFiletime();

        void walk(string rawDir)
        {
            string pattern = toLongPath(rawDir);
            if (!pattern.endsWith(`\`))
                pattern ~= `\`;
            pattern ~= "*";

            WIN32_FIND_DATAW fd;
            HANDLE h = FindFirstFileExW(
                pattern.toUTF16z,
                FINDEX_INFO_LEVELS.FindExInfoBasic,
                &fd,
                FINDEX_SEARCH_OPS.FindExSearchNameMatch,
                null,
                FIND_FIRST_EX_LARGE_FETCH
            );
            if (h == INVALID_HANDLE_VALUE)
                return;
            scope (exit)
                FindClose(h);

            do
            {
                if (fd.cFileName[0] == '.' && (fd.cFileName[1] == 0
                        || (fd.cFileName[1] == '.' && fd.cFileName[2] == 0)))
                    continue;
                if (fd.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT)
                    continue;

                size_t len = 0;
                while (len < fd.cFileName.length && fd.cFileName[len] != 0) len++;
                import std.utf : toUTF8;
                string name = toUTF8(fd.cFileName[0 .. len]);
                string child = rawDir.endsWith(`\`) ? (rawDir ~ name) : (rawDir ~ `\` ~ name);

                if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)
                {
                    walk(child);
                }
                else
                {
                    m.bytes += (cast(ulong) fd.nFileSizeHigh << 32) | cast(ulong) fd.nFileSizeLow;
                    m.fileCount++;
                    ulong wft = filetimeToUlong(fd.ftLastWriteTime);
                    if (wft > m.latestWriteFt)
                        m.latestWriteFt = wft;
                }
            }
            while (FindNextFileW(h, &fd) != 0);
        }

        walk(dirPath);
        m.ageDays = filetimeToAgeDays(m.latestWriteFt, nowFt);
    }
    else
    {
        auto now = Clock.currTime();
        SysTime newest = SysTime.fromUnixTime(0);
        try
        {
            foreach (e; dirEntries(dirPath, SpanMode.depth, false))
            {
                if (e.isSymlink || !e.isFile)
                    continue;
                m.bytes += e.size;
                m.fileCount++;
                auto mod = e.timeLastModified;
                if (mod > newest)
                    newest = mod;
            }
        }
        catch (Exception)
        {
        }
        if (newest.toUnixTime() > 0 && now > newest)
            m.ageDays = cast(uint)((now - newest).total!"days");
    }
    return m;
}

/// Detect whether a `node_modules` (or venv) directory is actually hardlinked to a shared store.
bool isHardlinkedDirectory(string dirPath) @trusted
{
    if (!exists(dirPath) || !isDir(dirPath))
        return false;
    if (exists(buildPath(dirPath, ".pnpm")))
        return true;

    version (Windows)
    {
        size_t checked = 0;
        size_t linked = 0;
        try
        {
            foreach (e; dirEntries(dirPath, SpanMode.depth, false))
            {
                if (!e.isFile || e.isSymlink || e.size < 1024)
                    continue;
                HANDLE h = CreateFileW(
                    toLongPath(e.name).toUTF16z,
                    0, // metadata only
                    FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                    null,
                    OPEN_EXISTING,
                    FILE_ATTRIBUTE_NORMAL,
                    null
                );
                if (h == INVALID_HANDLE_VALUE)
                    continue;
                BY_HANDLE_FILE_INFORMATION info;
                bool ok = GetFileInformationByHandle(h, &info) != 0;
                CloseHandle(h);
                if (!ok)
                    continue;
                checked++;
                if (info.nNumberOfLinks > 1)
                    linked++;
                if (checked >= 5)
                    break;
            }
        }
        catch (Exception)
        {
        }
        return checked > 0 && linked >= (checked + 1) / 2;
    }
    else
    {
        return false;
    }
}

private struct IndexedRule
{
    size_t profileIdx;
    size_t ruleIdx;
    string normPath;
    bool isSubpath;
    string leafLower;
    int priority;
}

private string findOwningRepoRoot(string dirPath, string codeRoot) @safe pure
{
    auto norm = dirPath.replace(`\`, "/");
    auto normRoot = codeRoot.replace(`\`, "/");
    if (!normRoot.endsWith("/"))
        normRoot ~= "/";
    if (!norm.toLower().startsWith(normRoot.toLower()))
        return dirPath;

    string cur = dirPath;
    while (cur.length > codeRoot.length)
    {
        auto parent = dirName(cur);
        if (parent == cur)
            break;
        if (parent.length <= codeRoot.length)
            return cur;
        cur = parent;
    }
    return dirPath;
}

/// Resolve the actual repository directory (checking `.git` upward up to `codeRoot`).
private string findGitRepoRoot(string startDir, string codeRoot) @trusted
{
    string cur = startDir;
    while (cur.length >= codeRoot.length)
    {
        if (exists(buildPath(cur, ".git")))
            return cur;
        auto parent = dirName(cur);
        if (parent == cur || parent.length < codeRoot.length)
            break;
        cur = parent;
    }
    return findOwningRepoRoot(startDir, codeRoot);
}

private bool parseStoreVersionNumber(string name, out int ver) @safe pure
{
    auto s = name.strip().toLower();
    if (s.length < 2 || s[0] != 'v')
        return false;
    try
    {
        ver = to!int(s[1 .. $]);
        return ver >= 0;
    }
    catch (ConvException)
    {
        return false;
    }
}

/// Perform a full ecosystem-profile-driven storage scan of `codeRoot`, volume stores, and Recycle Bin.
/// Saves the resulting snapshot to `<dataRoot>/storage-snapshot.json` when `persist` is true.
StorageSnapshot scanWorkspaceStorage(
    string codeRoot,
    string dataRoot,
    StorageThresholds thresholds,
    const(EcosystemStorageProfile)[] profiles = null,
    bool persist = true,
    bool includeRecycleBin = true,
    bool includeStores = true,
    void delegate(string status) onProgress = null
) @trusted
{
    StorageSnapshot snap;
    snap.scannedAtIso = Clock.currTime().toISOExtString();
    snap.codeRoot = codeRoot;
    snap.thresholds = thresholds;

    const(EcosystemStorageProfile)[] profs = profiles.length ? profiles : loadStorageProfiles();
    snap.volume = probeVolumeUsage(codeRoot, thresholds);

    // Index rules by leaf basename for fast matching during directory walk.
    IndexedRule[][string] rulesByLeaf;
    foreach (pi, ref p; profs)
    {
        foreach (ri, ref r; p.artifacts)
        {
            auto normP = r.path.replace(`\`, "/").strip("/");
            if (!normP.length)
                continue;
            IndexedRule ir;
            ir.profileIdx = pi;
            ir.ruleIdx = ri;
            ir.normPath = normP.toLower();
            ir.isSubpath = normP.canFind("/");
            ir.leafLower = baseName(normP).toLower();
            ir.priority = ruleMatchPriority(p, r);
            rulesByLeaf[ir.leafLower] ~= ir;
        }
    }
    foreach (ref arr; rulesByLeaf.byValue)
        arr.sort!((a, b) => a.priority > b.priority);

    // Track visited dirs so nested subpath artifacts don't get matched twice.
    enum uint maxWalkDepth = 8;

    bool tryMatchArtifact(string dirPath, uint depth, out IndexedRule matched, out string markerDir)
    {
        auto leaf = baseName(dirPath).toLower();
        auto bucket = leaf in rulesByLeaf;
        if (bucket is null)
            return false;

        auto normFull = dirPath.replace(`\`, "/").toLower();
        foreach (ref ir; *bucket)
        {
            const auto r = &profs[ir.profileIdx].artifacts[ir.ruleIdx];
            string owner = dirName(dirPath);
            if (ir.isSubpath)
            {
                auto suffix = "/" ~ ir.normPath;
                if (!normFull.endsWith(suffix))
                    continue;
                owner = dirPath[0 .. dirPath.length - ir.normPath.length - 1];
            }
            if (!r.recursive && depth > 5)
                continue;
            if (!matchesDetectBy(owner, r.detectBy))
                continue;
            matched = ir;
            markerDir = owner;
            return true;
        }
        return false;
    }

    void walkCodeRoot(string curDir, uint depth)
    {
        if (depth > maxWalkDepth)
            return;

        version (Windows)
        {
            string pattern = toLongPath(curDir);
            if (!pattern.endsWith(`\`))
                pattern ~= `\`;
            pattern ~= "*";

            WIN32_FIND_DATAW fd;
            HANDLE h = FindFirstFileExW(
                pattern.toUTF16z,
                FINDEX_INFO_LEVELS.FindExInfoBasic,
                &fd,
                FINDEX_SEARCH_OPS.FindExSearchNameMatch,
                null,
                FIND_FIRST_EX_LARGE_FETCH
            );
            if (h == INVALID_HANDLE_VALUE)
                return;
            scope (exit)
                FindClose(h);

            string[] subDirs;
            do
            {
                if (!(fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY))
                    continue;
                if (fd.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT)
                    continue;
                if (fd.cFileName[0] == '.' && (fd.cFileName[1] == 0
                        || (fd.cFileName[1] == '.' && fd.cFileName[2] == 0)))
                    continue;

                size_t len = 0;
                while (len < fd.cFileName.length && fd.cFileName[len] != 0) len++;
                import std.utf : toUTF8;
                string name = toUTF8(fd.cFileName[0 .. len]);
                string child = curDir.endsWith(`\`) ? (curDir ~ name) : (curDir ~ `\` ~ name);
                subDirs ~= child;
            }
            while (FindNextFileW(h, &fd) != 0);

            foreach (child; subDirs)
            {
                IndexedRule ir;
                string markerDir;
                if (tryMatchArtifact(child, depth + 1, ir, markerDir))
                {
                    const auto p = &profs[ir.profileIdx];
                    const auto r = &p.artifacts[ir.ruleIdx];
                    if (onProgress !is null)
                        onProgress("Measuring " ~ child);
                    auto dm = measureDirectoryFast(child);
                    if (dm.bytes >= 1024UL * 1024UL) // skip < 1 MiB noise
                    {
                        StorageFinding f;
                        f.id = p.id ~ ":" ~ r.id ~ ":" ~ child.toLower();
                        f.profileId = p.id;
                        f.profileName = p.name;
                        f.ruleId = r.id;
                        f.label = r.label;
                        f.kind = r.kind;
                        f.dedupModel = p.dedupModel;
                        f.path = child;
                        f.repoRoot = findGitRepoRoot(markerDir, codeRoot);
                        f.logicalBytes = dm.bytes;
                        f.fileCount = dm.fileCount;
                        f.ageDays = dm.ageDays;
                        f.deduped = r.deduped;
                        if (!f.deduped && (r.path.toLower() == "node_modules" || r.kind == ArtifactKind.virtualenv))
                            f.deduped = isHardlinkedDirectory(child);
                        f.reclaimable = r.reclaimable;
                        f.rebuildsAutomatically = r.rebuildsAutomatically;
                        f.cleanCommand = r.cleanCommand;
                        f.notes = r.notes;
                        evaluateFindingSeverity(f, *r, snap.volume, thresholds);
                        snap.findings ~= f;
                    }
                    continue; // Do not descend into matched build/dep/git trees
                }

                // Skip scanning inside hidden system dirs other than .forks/.clones/.worktrees
                auto bn = baseName(child).toLower();
                if (bn.startsWith(".") && bn != ".forks" && bn != ".clones" && bn != ".worktrees")
                    continue;

                walkCodeRoot(child, depth + 1);
            }
        }
        else
        {
            try
            {
                foreach (e; dirEntries(curDir, SpanMode.shallow, false))
                {
                    if (!e.isDir || e.isSymlink)
                        continue;
                    IndexedRule ir;
                    string markerDir;
                    if (tryMatchArtifact(e.name, depth + 1, ir, markerDir))
                    {
                        const auto p = &profs[ir.profileIdx];
                        const auto r = &p.artifacts[ir.ruleIdx];
                        auto dm = measureDirectoryFast(e.name);
                        if (dm.bytes >= 1024UL * 1024UL)
                        {
                            StorageFinding f;
                            f.id = p.id ~ ":" ~ r.id ~ ":" ~ e.name.toLower();
                            f.profileId = p.id;
                            f.profileName = p.name;
                            f.ruleId = r.id;
                            f.label = r.label;
                            f.kind = r.kind;
                            f.dedupModel = p.dedupModel;
                            f.path = e.name;
                            f.repoRoot = findGitRepoRoot(markerDir, codeRoot);
                            f.logicalBytes = dm.bytes;
                            f.fileCount = dm.fileCount;
                            f.ageDays = dm.ageDays;
                            f.deduped = r.deduped;
                            f.reclaimable = r.reclaimable;
                            f.rebuildsAutomatically = r.rebuildsAutomatically;
                            f.cleanCommand = r.cleanCommand;
                            f.notes = r.notes;
                            evaluateFindingSeverity(f, *r, snap.volume, thresholds);
                            snap.findings ~= f;
                        }
                        continue;
                    }
                    auto bn = baseName(e.name).toLower();
                    if (bn.startsWith(".") && bn != ".forks" && bn != ".clones" && bn != ".worktrees")
                        continue;
                    walkCodeRoot(e.name, depth + 1);
                }
            }
            catch (Exception)
            {
            }
        }
    }

    if (codeRoot.length && exists(codeRoot) && isDir(codeRoot))
        walkCodeRoot(codeRoot, 0);

    // Scan per-volume stores (e.g. Z:\.pnpm-store with v3, v10, v11 detection).
    if (includeStores && snap.volume.volumeRoot.length)
    {
        foreach (ref p; profs)
        {
            foreach (ref st; p.stores)
            {
                if (st.scope_ != "per-volume")
                    continue;
                string storePath = buildPath(snap.volume.volumeRoot, st.pathPattern);
                if (!exists(storePath) || !isDir(storePath))
                    continue;

                if (st.multiVersionCheck)
                {
                    int maxVer = -1;
                    string[] verDirs;
                    int[] verNums;
                    try
                    {
                        foreach (e; dirEntries(storePath, SpanMode.shallow))
                        {
                            if (!e.isDir)
                                continue;
                            int vn;
                            if (parseStoreVersionNumber(baseName(e.name), vn))
                            {
                                verDirs ~= e.name;
                                verNums ~= vn;
                                if (vn > maxVer)
                                    maxVer = vn;
                            }
                        }
                    }
                    catch (Exception)
                    {
                    }

                    if (verDirs.length > 0)
                    {
                        foreach (i, vd; verDirs)
                        {
                            if (onProgress !is null)
                                onProgress("Measuring " ~ vd);
                            auto dm = measureDirectoryFast(vd);
                            if (dm.bytes < 1024UL * 1024UL)
                                continue;
                            bool isLegacy = verNums[i] < maxVer;
                            ArtifactRule dummy;
                            dummy.defaultWarnSizeMb = st.defaultWarnSizeMb;
                            dummy.defaultWarnStaleDays = st.defaultWarnStaleDays;

                            StorageFinding f;
                            f.id = p.id ~ ":" ~ st.id ~ ":" ~ baseName(vd).toLower();
                            f.profileId = p.id;
                            f.profileName = p.name;
                            f.ruleId = st.id;
                            f.label = st.label ~ " (" ~ baseName(vd) ~ (isLegacy ? " · legacy)" : " · active)");
                            f.kind = ArtifactKind.packageStore;
                            f.dedupModel = p.dedupModel;
                            f.path = vd;
                            f.repoRoot = storePath;
                            f.logicalBytes = dm.bytes;
                            f.fileCount = dm.fileCount;
                            f.ageDays = dm.ageDays;
                            f.deduped = false;
                            f.reclaimable = true;
                            f.rebuildsAutomatically = true;
                            f.isLegacyStoreVersion = isLegacy;
                            f.cleanCommand = isLegacy ? "" : st.pruneCommand;
                            f.notes = isLegacy
                                ? "Legacy store format not deduplicated with active " ~ format("v%d", maxVer) ~ ". Remove only if no repo pins this older version."
                                : st.notes;
                            evaluateFindingSeverity(f, dummy, snap.volume, thresholds);
                            snap.findings ~= f;
                        }
                        continue;
                    }
                }

                // Single-version per-volume store fallback.
                auto dm = measureDirectoryFast(storePath);
                if (dm.bytes >= 1024UL * 1024UL)
                {
                    ArtifactRule dummy;
                    dummy.defaultWarnSizeMb = st.defaultWarnSizeMb;
                    dummy.defaultWarnStaleDays = st.defaultWarnStaleDays;
                    StorageFinding f;
                    f.id = p.id ~ ":" ~ st.id ~ ":" ~ storePath.toLower();
                    f.profileId = p.id;
                    f.profileName = p.name;
                    f.ruleId = st.id;
                    f.label = st.label;
                    f.kind = ArtifactKind.packageStore;
                    f.dedupModel = p.dedupModel;
                    f.path = storePath;
                    f.repoRoot = storePath;
                    f.logicalBytes = dm.bytes;
                    f.fileCount = dm.fileCount;
                    f.ageDays = dm.ageDays;
                    f.reclaimable = true;
                    f.rebuildsAutomatically = true;
                    f.cleanCommand = st.pruneCommand;
                    f.notes = st.notes;
                    evaluateFindingSeverity(f, dummy, snap.volume, thresholds);
                    snap.findings ~= f;
                }
            }
        }
    }

    // Scan volume Recycle Bin safely on Windows.
    version (Windows)
    {
        if (includeRecycleBin && snap.volume.volumeRoot.length)
        {
            string binPath = buildPath(snap.volume.volumeRoot, "$RECYCLE.BIN");
            if (exists(binPath) && isDir(binPath))
            {
                if (onProgress !is null)
                    onProgress("Measuring Recycle Bin");
                auto dm = measureDirectoryFast(binPath);
                if (dm.bytes >= 1024UL * 1024UL)
                {
                    ArtifactRule dummy;
                    StorageFinding f;
                    f.id = "system:recycle-bin:" ~ snap.volume.volumeRoot.toLower();
                    f.profileId = "system";
                    f.profileName = "Windows System";
                    f.ruleId = "recycle-bin";
                    f.label = "Recycle Bin (" ~ snap.volume.volumeRoot ~ ")";
                    f.kind = ArtifactKind.recycleBin;
                    f.dedupModel = DedupModel.none;
                    f.path = binPath;
                    f.repoRoot = snap.volume.volumeRoot;
                    f.logicalBytes = dm.bytes;
                    f.fileCount = dm.fileCount;
                    f.ageDays = dm.ageDays;
                    f.reclaimable = true;
                    f.rebuildsAutomatically = false;
                    f.notes = "Deleted files still occupying space on " ~ snap.volume.volumeRoot ~ ".";
                    evaluateFindingSeverity(f, dummy, snap.volume, thresholds);
                    snap.findings ~= f;
                }
            }
        }
    }

    sortFindings(snap.findings);
    recomputeSnapshotTotals(snap, profs);

    if (persist && dataRoot.length)
        saveStorageSnapshot(dataRoot, snap);

    return snap;
}

private void clearReadOnlyAndRemoveDir(string dirPath) @trusted
{
    version (Windows)
    {
        void clearAttrs(string cur)
        {
            string pattern = toLongPath(cur);
            if (!pattern.endsWith(`\`))
                pattern ~= `\`;
            pattern ~= "*";
            WIN32_FIND_DATAW fd;
            HANDLE h = FindFirstFileExW(pattern.toUTF16z, FINDEX_INFO_LEVELS.FindExInfoBasic,
                &fd, FINDEX_SEARCH_OPS.FindExSearchNameMatch, null, FIND_FIRST_EX_LARGE_FETCH);
            if (h == INVALID_HANDLE_VALUE)
                return;
            scope (exit)
                FindClose(h);
            do
            {
                if (fd.cFileName[0] == '.' && (fd.cFileName[1] == 0
                        || (fd.cFileName[1] == '.' && fd.cFileName[2] == 0)))
                    continue;
                if (fd.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT)
                    continue;
                size_t len = 0;
                while (len < fd.cFileName.length && fd.cFileName[len] != 0) len++;
                import std.utf : toUTF8;
                string name = toUTF8(fd.cFileName[0 .. len]);
                string child = cur.endsWith(`\`) ? (cur ~ name) : (cur ~ `\` ~ name);
                if (fd.dwFileAttributes & FILE_ATTRIBUTE_READONLY)
                    SetFileAttributesW(toLongPath(child).toUTF16z, fd.dwFileAttributes & ~FILE_ATTRIBUTE_READONLY);
                if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)
                    clearAttrs(child);
            }
            while (FindNextFileW(h, &fd) != 0);
        }

        clearAttrs(dirPath);
        SetFileAttributesW(toLongPath(dirPath).toUTF16z, FILE_ATTRIBUTE_NORMAL);
    }
    rmdirRecurse(dirPath);
}

/// Dry-run plan entry returned by `planFindingCleanup` and `planBatchCleanup`.
struct CleanupPlanItem
{
    string findingId;
    string profileId;
    string label;
    string path;
    string action;        /// "empty-recycle-bin" | "run-command" | "remove-dir" | "skip" | "refused"
    string command;
    string workingDir;
    ulong estimatedBytes;
    bool allowed;
    string reason;
}

/// Options controlling batch storage cleanup selection.
struct BatchCleanupOptions
{
    bool allTargets = false;           /// Select all reclaimable build-cache/virtualenv targets >= minSizeMb
    bool includeRecycleBin = false;
    bool includeLegacyStores = false;
    bool pruneStores = false;          /// Run prune commands on active stores (e.g. `pnpm store prune`)
    ulong minSizeMb = 100;
    string filterText;
    string findingId;
}

private bool isPathWithinSafeScope(string targetPath, string codeRoot) @trusted
{
    auto normTarget = buildNormalizedPath(targetPath).replace(`\`, "/").toLower();
    auto normCode = buildNormalizedPath(codeRoot).replace(`\`, "/").toLower();
    auto volRoot = volumeRootForPath(codeRoot).replace(`\`, "/").toLower();
    return normTarget.startsWith(normCode ~ "/")
        || normTarget.startsWith(volRoot ~ ".pnpm-store/");
}

/// Evaluate cleanup eligibility and exact action without modifying the filesystem.
CleanupPlanItem planFindingCleanup(const ref StorageFinding f, string codeRoot) @trusted
{
    CleanupPlanItem p;
    p.findingId = f.id;
    p.profileId = f.profileId;
    p.label = f.label;
    p.path = f.path;
    p.estimatedBytes = f.deduped ? 0 : f.logicalBytes;

    if (!f.path.length)
    {
        p.action = "refused";
        p.allowed = false;
        p.reason = "Refused: empty target path.";
        return p;
    }

    if (f.kind == ArtifactKind.recycleBin)
    {
        version (Windows)
        {
            p.action = "empty-recycle-bin";
            p.allowed = true;
            p.workingDir = volumeRootForPath(f.path);
            p.reason = "Empty Recycle Bin on " ~ p.workingDir ~ " via SHEmptyRecycleBinW.";
        }
        else
        {
            p.action = "refused";
            p.allowed = false;
            p.reason = "Recycle Bin emptying is Windows-only.";
        }
        return p;
    }

    if (f.kind == ArtifactKind.vcsHistory)
    {
        if (!f.cleanCommand.length)
        {
            p.action = "refused";
            p.allowed = false;
            p.reason = "Refused: .git histories are never auto-deleted.";
            return p;
        }
        p.action = "run-command";
        p.command = f.cleanCommand;
        p.workingDir = dirName(f.path);
        p.allowed = exists(p.workingDir) && isDir(p.workingDir);
        p.reason = p.allowed ? ("Run `" ~ f.cleanCommand ~ "` safely (preserves history).") : ("Missing working dir: " ~ p.workingDir);
        return p;
    }

    if (f.deduped)
    {
        p.action = "skip";
        p.allowed = false;
        p.estimatedBytes = 0;
        p.reason = "Hardlinked/reflinked to shared store; prune store instead.";
        return p;
    }

    if (f.cleanCommand.length)
    {
        string workDir = f.path;
        if (f.kind == ArtifactKind.buildCache || f.kind == ArtifactKind.dependencyTree)
            workDir = dirName(f.path);
        p.action = "run-command";
        p.command = f.cleanCommand;
        p.workingDir = workDir;
        p.allowed = exists(workDir) && isDir(workDir);
        p.reason = p.allowed
            ? ("Run `" ~ f.cleanCommand ~ "` in " ~ workDir ~ ".")
            : ("Target working directory no longer exists: " ~ workDir);
        return p;
    }

    if (!f.reclaimable)
    {
        p.action = "refused";
        p.allowed = false;
        p.reason = "Refused: finding is marked non-reclaimable.";
        return p;
    }

    if (!isPathWithinSafeScope(f.path, codeRoot))
    {
        p.action = "refused";
        p.allowed = false;
        p.reason = "Refused: path is outside workspace root and per-volume store (" ~ f.path ~ ").";
        return p;
    }

    p.action = "remove-dir";
    p.allowed = true;
    p.workingDir = dirName(f.path);
    p.reason = f.isLegacyStoreVersion
        ? "Remove legacy store version (hardlinked files in active node_modules remain intact on ReFS/NTFS)."
        : "Remove reclaimable directory within workspace scope.";
    return p;
}

/// Build a non-destructive batch cleanup plan from a `StorageSnapshot`.
CleanupPlanItem[] planBatchCleanup(const ref StorageSnapshot snap, string codeRoot, BatchCleanupOptions opts) @trusted
{
    CleanupPlanItem[] plan;
    const ulong minBytes = opts.minSizeMb * 1024UL * 1024UL;
    const q = opts.filterText.strip().toLower();

    foreach (ref f; snap.findings)
    {
        if (opts.findingId.length)
        {
            if (f.id != opts.findingId)
                continue;
            plan ~= planFindingCleanup(f, codeRoot);
            continue;
        }

        if (q.length)
        {
            auto hay = (f.label ~ " " ~ f.path ~ " " ~ f.profileId ~ " " ~ f.profileName).toLower();
            if (!hay.canFind(q))
                continue;
        }

        bool selected = false;
        if (f.kind == ArtifactKind.recycleBin)
        {
            selected = opts.includeRecycleBin && f.logicalBytes > 0;
        }
        else if (f.kind == ArtifactKind.vcsHistory)
        {
            selected = false; // Never included in automated batch cleanup
        }
        else if (f.isLegacyStoreVersion)
        {
            selected = opts.includeLegacyStores && f.logicalBytes >= minBytes;
        }
        else if (f.kind == ArtifactKind.packageStore)
        {
            selected = opts.pruneStores && f.cleanCommand.length > 0 && f.logicalBytes >= minBytes;
        }
        else if (f.deduped)
        {
            selected = false; // Shared via hardlinks; never batch-delete
        }
        else if (f.reclaimable && (f.kind == ArtifactKind.buildCache || f.kind == ArtifactKind.virtualenv))
        {
            if (opts.allTargets)
                selected = f.logicalBytes >= minBytes;
            else
                selected = f.severity != StorageSeverity.ok && f.logicalBytes >= minBytes;
        }

        if (selected)
            plan ~= planFindingCleanup(f, codeRoot);
    }

    return plan;
}

/// Safely execute cleanup for a single finding (never deletes `.git` or arbitrary paths outside scope).
bool executeFindingCleanup(const ref StorageFinding f, string codeRoot, out string message) @trusted
{
    auto plan = planFindingCleanup(f, codeRoot);
    if (!plan.allowed)
    {
        message = plan.reason;
        return false;
    }

    if (plan.action == "empty-recycle-bin")
    {
        version (Windows)
        {
            auto root = volumeRootForPath(f.path);
            auto hr = SHEmptyRecycleBinW(null, root.toUTF16z,
                SHERB_NOCONFIRMATION | SHERB_NOPROGRESSUI | SHERB_NOSOUND);
            if (hr == 0 || hr == cast(HRESULT) 0x8000FFFF)
            {
                message = "Emptied Recycle Bin on " ~ root ~ ".";
                return true;
            }
            message = format("SHEmptyRecycleBinW returned 0x%08X for %s", cast(uint) hr, root);
            return false;
        }
        else
        {
            message = "Recycle Bin emptying is Windows-only.";
            return false;
        }
    }

    if (plan.action == "run-command")
    {
        import std.string : split;
        auto argv = plan.command.split(" ");
        try
        {
            auto res = execute(argv, null, Config.suppressConsole, size_t.max, plan.workingDir);
            if (res.status == 0)
            {
                message = format("Ran `%s` in %s.", plan.command, plan.workingDir);
                return true;
            }
            // Safe fallback for reclaimable build-cache dirs (e.g. broken Cargo workspace members)
            if (f.kind == ArtifactKind.buildCache && f.reclaimable && !f.deduped
                && isPathWithinSafeScope(f.path, codeRoot) && exists(f.path))
            {
                clearReadOnlyAndRemoveDir(f.path);
                message = format("`%s` exited %d; fell back to safe removal of %s (%s).",
                    plan.command, res.status, f.path, formatBytes(f.logicalBytes));
                return true;
            }
            message = format("`%s` exited %d: %s", plan.command, res.status, res.output.strip());
            return false;
        }
        catch (Exception e)
        {
            if (f.kind == ArtifactKind.buildCache && f.reclaimable && !f.deduped
                && isPathWithinSafeScope(f.path, codeRoot) && exists(f.path))
            {
                try
                {
                    clearReadOnlyAndRemoveDir(f.path);
                    message = format("`%s` failed (%s); fell back to safe removal of %s (%s).",
                        plan.command, e.msg, f.path, formatBytes(f.logicalBytes));
                    return true;
                }
                catch (Exception re)
                {
                    message = "Fallback removal failed: " ~ re.msg;
                    return false;
                }
            }
            message = format("Failed to run `%s`: %s", plan.command, e.msg);
            return false;
        }
    }

    if (!exists(f.path))
    {
        message = "Already removed: " ~ f.path;
        return true;
    }

    try
    {
        clearReadOnlyAndRemoveDir(f.path);
        message = format("Removed %s (%s).", f.path, formatBytes(f.logicalBytes));
        return true;
    }
    catch (Exception e)
    {
        message = "Removal failed: " ~ e.msg;
        return false;
    }
}

unittest
{
    import std.file : mkdirRecurse, tempDir, write;
    import std.uuid : randomUUID;

    auto tmpRoot = buildPath(tempDir, "vibrato-storage-scan-" ~ randomUUID().toString());
    auto dataDir = buildPath(tmpRoot, ".data");
    auto rustRepo = buildPath(tmpRoot, "github.com", "acme", "rust-app");
    auto rustTarget = buildPath(rustRepo, "target");
    auto pnpmRepo = buildPath(tmpRoot, "github.com", "acme", "web-app");
    auto pnpmNm = buildPath(pnpmRepo, "node_modules");

    mkdirRecurse(rustTarget);
    mkdirRecurse(buildPath(pnpmNm, ".pnpm"));
    mkdirRecurse(dataDir);
    scope (exit)
    {
        import std.exception : collectException;
        collectException(rmdirRecurse(tmpRoot));
    }

    // Write > 1 MiB dummy files so scanner includes them
    auto bigBuf = new ubyte[2 * 1024 * 1024];
    write(buildPath(rustRepo, "Cargo.toml"), "[package]\nname = \"demo\"\n");
    write(buildPath(rustTarget, "blob.bin"), bigBuf);
    write(buildPath(pnpmRepo, "pnpm-lock.yaml"), "lockfileVersion: '9.0'\n");
    write(buildPath(pnpmNm, "pkg.bin"), bigBuf);

    StorageThresholds t;
    t.warningsEnabled = true;
    t.artifactWarnSizeMb = 1;
    t.staleWarnDays = 0;

    auto snap = scanWorkspaceStorage(buildPath(tmpRoot, "github.com"), dataDir, t,
        loadStorageProfiles(), true, false, false);

    bool foundRust, foundPnpm;
    StorageFinding rustFinding;
    foreach (ref f; snap.findings)
    {
        if (f.profileId == "rust" && f.ruleId == "cargo-target")
        {
            foundRust = true;
            rustFinding = f;
        }
        if (f.profileId == "pnpm" && f.ruleId == "pnpm-node-modules")
        {
            foundPnpm = true;
            assert(f.deduped, "pnpm node_modules should be marked deduped");
            assert(f.severity == StorageSeverity.ok, "deduped pnpm node_modules should not warn");
        }
    }
    assert(foundRust, "Expected scanner to detect fake Rust target/");
    assert(foundPnpm, "Expected scanner to detect fake pnpm node_modules/");

    // Refuse deleting .git without cleanCommand
    StorageFinding fakeGit;
    fakeGit.kind = ArtifactKind.vcsHistory;
    fakeGit.path = buildPath(rustRepo, ".git");
    string msg;
    assert(!planFindingCleanup(fakeGit, buildPath(tmpRoot, "github.com")).allowed);
    assert(!executeFindingCleanup(fakeGit, buildPath(tmpRoot, "github.com"), msg));

    // Refuse removing path outside workspace scope
    StorageFinding outside;
    outside.kind = ArtifactKind.buildCache;
    outside.reclaimable = true;
    outside.path = buildPath(tmpRoot, "outside-dir");
    assert(!planFindingCleanup(outside, buildPath(tmpRoot, "github.com")).allowed);

    // Dry-run planner selects rust target (cargo clean), skips deduped pnpm node_modules, leaves files on disk
    BatchCleanupOptions opts;
    opts.allTargets = true;
    opts.minSizeMb = 1;
    auto plan = planBatchCleanup(snap, buildPath(tmpRoot, "github.com"), opts);
    assert(plan.length == 1);
    assert(plan[0].profileId == "rust");
    assert(plan[0].action == "run-command");
    assert(plan[0].command == "cargo clean");
    assert(plan[0].allowed);
    assert(exists(rustTarget), "Dry-run plan must never modify disk");

    // Safe direct removal of a reclaimable folder inside codeRoot
    StorageFinding removable = rustFinding;
    removable.cleanCommand = "";
    assert(executeFindingCleanup(removable, buildPath(tmpRoot, "github.com"), msg));
    assert(!exists(rustTarget));
}
