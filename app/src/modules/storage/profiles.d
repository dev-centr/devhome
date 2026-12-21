/// Loader for canonical `storage { ... }` blocks inside Vibrato's KDL tool/ecosystem profiles.
module modules.storage.profiles;

import modules.infra.kdl_util;
import modules.storage.model;
import std.algorithm : canFind, endsWith, sort, startsWith;
import std.file : dirEntries, exists, getcwd, isDir, isFile, SpanMode, thisExePath;
import std.path : baseName, buildPath, dirName;
import std.string : split, strip, toLower;

/// Resolve the bundled `interaction-layouts` directory across dev checkouts and installed layouts.
string findInteractionLayoutsDir() @trusted
{
    string exeDir;
    try
        exeDir = dirName(thisExePath());
    catch (Exception)
        exeDir = "";

    string cwd;
    try
        cwd = getcwd();
    catch (Exception)
        cwd = "";

    string[] candidates = [
        buildPath(cwd, "src", "modules", "project-visualizer", "interaction-layouts"),
        buildPath(cwd, "app", "src", "modules", "project-visualizer", "interaction-layouts"),
    ];
    if (exeDir.length)
    {
        candidates ~= buildPath(exeDir, "interaction-layouts");
        candidates ~= buildPath(exeDir, "src", "modules", "project-visualizer", "interaction-layouts");
    }

    foreach (cand; candidates)
    {
        if (cand.length && exists(cand) && isDir(cand))
            return cand;
    }
    return "";
}

/// Match a sibling marker spec (`"Cargo.toml"`, `"dub.json|dub.sdl"`, `"*.csproj"`, `"next.config.*"`)
/// inside `ownerDir`. Empty `detectBy` always matches.
bool matchesDetectBy(string ownerDir, string detectBy) @trusted
{
    auto spec = detectBy.strip();
    if (!spec.length)
        return true;
    if (!exists(ownerDir) || !isDir(ownerDir))
        return false;

    foreach (rawPart; spec.split("|"))
    {
        auto part = rawPart.strip();
        if (!part.length)
            continue;
        if (!part.canFind("*"))
        {
            if (exists(buildPath(ownerDir, part)))
                return true;
            continue;
        }

        // Support simple subpath + wildcard (e.g. "src-tauri/tauri.conf.json" has no *, handled above;
        // "next.config.*" or "*.csproj" scans ownerDir shallowly).
        auto subDir = dirName(part);
        auto pattern = baseName(part).toLower();
        auto searchDir = (subDir.length && subDir != ".") ? buildPath(ownerDir, subDir) : ownerDir;
        if (!exists(searchDir) || !isDir(searchDir))
            continue;

        try
        {
            foreach (e; dirEntries(searchDir, SpanMode.shallow))
            {
                if (simpleGlobMatch(baseName(e.name).toLower(), pattern))
                    return true;
            }
        }
        catch (Exception)
        {
        }
    }
    return false;
}

private bool simpleGlobMatch(string name, string pattern) @safe pure
{
    auto star = pattern.indexOfStar();
    if (star < 0)
        return name == pattern;
    auto prefix = pattern[0 .. star];
    auto suffix = pattern[star + 1 .. $];
    return name.length >= prefix.length + suffix.length
        && name.startsWith(prefix)
        && name.endsWith(suffix);
}

private ptrdiff_t indexOfStar(string s) @safe pure nothrow
{
    foreach (i, c; s)
        if (c == '*')
            return cast(ptrdiff_t) i;
    return -1;
}

/// Parse one KDL file into an `EcosystemStorageProfile` if it contains a `storage { ... }` block.
bool tryLoadStorageProfileFromKdl(string kdlPath, out EcosystemStorageProfile profile) @trusted
{
    KdlDocument doc;
    if (!tryParseKdlFile(kdlPath, doc))
        return false;

    auto root = doc.node("interactionLayout");
    if (root is null)
        return false;

    auto st = kdlChild(root, "storage");
    if (st is null)
        return false;

    profile.id = kdlStr(root, "id");
    if (!profile.id.length)
        return false;
    profile.name = kdlStr(root, "name", profile.id);
    profile.stackRef = kdlStr(root, "stackRef", profile.name);
    profile.dedupModel = parseDedupModel(kdlStr(st, "dedupModel", "isolated"));
    profile.dedupNotes = kdlStr(st, "dedupNotes");

    foreach (ref ch; st.children)
    {
        if (ch.name == "artifact")
        {
            ArtifactRule r;
            r.id = kdlStr(&ch, "id");
            r.label = kdlStr(&ch, "label", r.id);
            r.kind = parseArtifactKind(kdlStr(&ch, "kind", "build-cache"));
            r.path = kdlStr(&ch, "path");
            r.detectBy = kdlStr(&ch, "detectBy");
            r.recursive = kdlBool(&ch, "recursive", true);
            r.reclaimable = kdlBool(&ch, "reclaimable", true);
            r.rebuildsAutomatically = kdlBool(&ch, "rebuildsAutomatically", true);
            r.deduped = kdlBool(&ch, "deduped", false);
            r.cleanCommand = kdlStr(&ch, "cleanCommand");
            r.defaultWarnSizeMb = cast(ulong) kdlInt(&ch, "warnSizeMb", 2048);
            r.defaultWarnStaleDays = cast(uint) kdlInt(&ch, "warnStaleDays", 14);
            r.notes = kdlStr(&ch, "notes");
            if (r.path.length)
                profile.artifacts ~= r;
        }
        else if (ch.name == "store")
        {
            StoreRule s;
            s.id = kdlStr(&ch, "id");
            s.label = kdlStr(&ch, "label", s.id);
            s.scope_ = kdlStr(&ch, "scope", "user-home");
            s.pathPattern = kdlStr(&ch, "pathPattern");
            s.multiVersionCheck = kdlBool(&ch, "multiVersionCheck", false);
            s.pruneCommand = kdlStr(&ch, "pruneCommand");
            s.defaultWarnSizeMb = cast(ulong) kdlInt(&ch, "warnSizeMb", 8192);
            s.defaultWarnStaleDays = cast(uint) kdlInt(&ch, "warnStaleDays", 30);
            s.notes = kdlStr(&ch, "notes");
            if (s.pathPattern.length)
                profile.stores ~= s;
        }
    }

    return profile.artifacts.length > 0 || profile.stores.length > 0;
}

/// Load all ecosystem storage profiles from `interaction-layouts/*.kdl` (falling back to built-in core profiles).
EcosystemStorageProfile[] loadStorageProfiles(string layoutsDir = null) @trusted
{
    string dir = layoutsDir.length ? layoutsDir : findInteractionLayoutsDir();
    EcosystemStorageProfile[] list;

    if (dir.length && exists(dir) && isDir(dir))
    {
        try
        {
            foreach (e; dirEntries(dir, "*.kdl", SpanMode.shallow))
            {
                if (!e.isFile)
                    continue;
                EcosystemStorageProfile p;
                if (tryLoadStorageProfileFromKdl(e.name, p))
                    list ~= p;
            }
        }
        catch (Exception)
        {
        }
    }

    if (!list.length)
        list = fallbackCoreStorageProfiles();

    list.sort!((a, b) => a.name < b.name);
    return list;
}

/// Core fallback profiles used only when no KDL directory is accessible.
EcosystemStorageProfile[] fallbackCoreStorageProfiles() @safe
{
    EcosystemStorageProfile rust;
    rust.id = "rust";
    rust.name = "Rust / Cargo";
    rust.stackRef = "Rust";
    rust.dedupModel = DedupModel.isolated;
    rust.dedupNotes = "Compiled target/ outputs are isolated per repo and worktree. Use sccache or shared CARGO_TARGET_DIR.";
    rust.artifacts = [ArtifactRule("cargo-target", "Cargo build artifacts (target/)", ArtifactKind.buildCache,
        "target", "Cargo.toml", true, true, true, false, "cargo clean", 2048, 14,
        "Compiled crates, incremental cache, and PDB debug symbols.")];

    EcosystemStorageProfile pnpm;
    pnpm.id = "pnpm";
    pnpm.name = "pnpm";
    pnpm.stackRef = "Node.js";
    pnpm.dedupModel = DedupModel.hardlinkStore;
    pnpm.dedupNotes = "Hardlinks/reflinks node_modules/ from a per-volume .pnpm-store.";
    pnpm.artifacts = [ArtifactRule("pnpm-node-modules", "pnpm node_modules (hardlinked)", ArtifactKind.dependencyTree,
        "node_modules", "pnpm-lock.yaml", true, true, true, true, "", 2048, 30,
        "Shared via per-volume .pnpm-store hardlinks.")];
    pnpm.stores = [StoreRule("pnpm-store", "pnpm content-addressable store", "per-volume",
        ".pnpm-store", true, "pnpm store prune", 10240, 30,
        "Legacy store versions are not shared with the active version.")];

    EcosystemStorageProfile git;
    git.id = "git";
    git.name = "Git";
    git.stackRef = "Git";
    git.dedupModel = DedupModel.isolated;
    git.dedupNotes = "Independent clones keep separate packfile histories.";
    git.artifacts = [ArtifactRule("git-history", "Git object history (.git/)", ArtifactKind.vcsHistory,
        ".git", "", false, false, false, false, "git gc --auto", 1024, 60,
        "Repository history and packfiles. Never auto-deleted.")];

    return [rust, pnpm, git];
}

/// Priority ordering so specific rules (subpath, lockfile PM, Tauri over Rust, uv over Python) win ties.
int ruleMatchPriority(const ref EcosystemStorageProfile p, const ref ArtifactRule r) @safe pure nothrow
{
    int score = 0;
    if (r.path.canFind("/") || r.path.canFind("\\"))
        score += 100;
    if (r.detectBy.length > 0)
        score += 20;
    if (p.id == "tauri")
        score += 30;
    else if (p.id == "pnpm" || p.id == "uv" || p.id == "bun" || p.id == "yarn" || p.id == "conda")
        score += 25;
    else if (p.id == "npm" || p.id == "pip" || p.id == "poetry" || p.id == "flutter")
        score += 15;
    else if (p.id == "rust" || p.id == "maven" || p.id == "gradle" || p.id == "dotnet")
        score += 10;
    else if (p.id == "node" || p.id == "python")
        score -= 10; // generic fallback
    return score;
}

unittest
{
    import std.file : mkdirRecurse, rmdirRecurse, tempDir, write;
    import std.uuid : randomUUID;

    auto tmp = buildPath(tempDir, "vibrato-profiles-test-" ~ randomUUID().toString());
    mkdirRecurse(tmp);
    scope (exit)
    {
        import std.exception : collectException;
        collectException(rmdirRecurse(tmp));
    }

    write(buildPath(tmp, "Cargo.toml"), "[package]\nname = \"demo\"\n");
    write(buildPath(tmp, "next.config.mjs"), "export default {};\n");
    assert(matchesDetectBy(tmp, "Cargo.toml"));
    assert(!matchesDetectBy(tmp, "pom.xml"));
    assert(matchesDetectBy(tmp, "dub.json|Cargo.toml"));
    assert(matchesDetectBy(tmp, "next.config.*"));
    assert(matchesDetectBy(tmp, ""));

    auto profiles = loadStorageProfiles();
    assert(profiles.length >= 10, "Expected bundled storage profiles to load");

    bool hasRust, hasPnpm, hasTauri, hasUv, hasDub, hasGit;
    foreach (ref p; profiles)
    {
        if (p.id == "rust") hasRust = true;
        if (p.id == "pnpm") hasPnpm = true;
        if (p.id == "tauri") hasTauri = true;
        if (p.id == "uv") hasUv = true;
        if (p.id == "dub") hasDub = true;
        if (p.id == "git") hasGit = true;
    }
    assert(hasRust && hasPnpm && hasTauri && hasUv && hasDub && hasGit);
}
