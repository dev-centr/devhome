module modules.cli_tools.catalog;

import modules.cli_tools.model;
import std.file : readText, exists;
import std.json : JSONValue, parseJSON, JSONType;
import std.string : indexOf, lastIndexOf, startsWith, strip, toLower;
import std.algorithm : canFind, filter;
import std.array : array, split, join;

private string jsonStr(JSONValue j, string key)
{
    if (key !in j || j[key].type == JSONType.null_)
        return "";
    if (j[key].type == JSONType.string)
        return j[key].str;
    return "";
}

private bool jsonBool(JSONValue j, string key, bool defaultVal)
{
    if (key !in j)
        return defaultVal;
    if (j[key].type == JSONType.true_)
        return true;
    if (j[key].type == JSONType.false_)
        return false;
    if (j[key].type == JSONType.string)
    {
        auto s = j[key].str.toLower;
        if (s == "true" || s == "yes" || s == "1")
            return true;
        if (s == "false" || s == "no" || s == "0")
            return false;
    }
    return defaultVal;
}

private string[] jsonStrList(JSONValue j, string key)
{
    string[] result;
    if (key !in j)
        return result;
    if (j[key].type == JSONType.string)
    {
        result ~= j[key].str;
        return result;
    }
    if (j[key].type == JSONType.array)
    {
        foreach (v; j[key].array)
            if (v.type == JSONType.string)
                result ~= v.str;
    }
    return result;
}

private string quoteArgForDisplay(string arg) @safe pure
{
    if (arg.canFind(' ') || arg.canFind('\t'))
        return "\"" ~ arg ~ "\"";
    return arg;
}

private string joinArgsForDisplay(const(string)[] args) @safe pure
{
    string[] quoted;
    quoted.reserve(args.length);
    foreach (a; args)
        quoted ~= quoteArgForDisplay(a);
    return quoted.join(" ");
}

CliToolsCatalog loadCliToolsCatalogFromJson(string jsonPath)
{
    CliToolsCatalog cat;
    if (!exists(jsonPath))
        return cat;
    auto root = parseJSON(readText(jsonPath));
    if ("version" in root && root["version"].type == JSONType.integer)
        cat.version_ = cast(int) root["version"].integer;
    else if ("version" in root && root["version"].type == JSONType.float_)
        cat.version_ = cast(int) root["version"].floating;

    if ("contexts" in root && root["contexts"].type == JSONType.array)
    {
        foreach (ctx; root["contexts"].array)
        {
            CliToolContext c;
            c.id = jsonStr(ctx, "id");
            c.label = jsonStr(ctx, "label");
            c.family = jsonStr(ctx, "family");
            c.packageManager = jsonStr(ctx, "packageManager");
            c.mutableInstall = jsonBool(ctx, "mutable", true);
            c.detect = jsonStr(ctx, "detect");
            c.inherits = jsonStr(ctx, "inherits");
            if (c.id.length)
                cat.contexts ~= c;
        }
    }

    if ("tools" in root && root["tools"].type == JSONType.array)
    {
        foreach (tool; root["tools"].array)
        {
            CliToolEntry t;
            t.id = jsonStr(tool, "id");
            t.name = jsonStr(tool, "name");
            t.description = jsonStr(tool, "description");
            t.categories = jsonStrList(tool, "categories");
            t.homepage = jsonStr(tool, "homepage");
            t.docs = jsonStr(tool, "docs");
            t.verifyCommand = jsonStr(tool, "verifyCommand");
            t.launchCommand = jsonStr(tool, "launchCommand");
            if ("install" in tool && tool["install"].type == JSONType.array)
            {
                foreach (m; tool["install"].array)
                {
                    CliToolInstallMethod im;
                    im.context = jsonStr(m, "context");
                    im.runtime = jsonStr(m, "runtime");
                    im.url = jsonStr(m, "url");
                    if (!im.url.length)
                        im.url = jsonStr(m, "torrent");
                    if (!im.url.length)
                        im.url = jsonStr(m, "magnet");
                    if ("command" in m)
                    {
                        if (m["command"].type == JSONType.string)
                        {
                            im.command = m["command"].str;
                        }
                        else if (m["command"].type == JSONType.array)
                        {
                            string[] cmdParts;
                            foreach (v; m["command"].array)
                                if (v.type == JSONType.string)
                                    cmdParts ~= v.str;
                            im.commandArgs = cmdParts;
                            im.command = joinArgsForDisplay(cmdParts);
                        }
                    }
                    im.interactive = jsonBool(m, "interactive", true);
                    im.mutableInstall = jsonBool(m, "mutable", true);
                    im.fallback = jsonBool(m, "fallback", false);
                    im.auditNote = jsonStr(m, "auditNote");
                    if (im.command.length || im.url.length)
                        t.install ~= im;
                }
            }
            if (t.id.length)
                cat.tools ~= t;
        }
    }
    return cat;
}

CliToolEntry* findTool(CliToolsCatalog* cat, string toolId)
{
    if (cat is null)
        return null;
    foreach (ref t; cat.tools)
        if (t.id == toolId)
            return &t;
    return null;
}

/// Extract the first `https://` or `http://` URL from a shell/command string.
string extractFirstHttpUrl(string text) @safe pure
{
    if (!text.length)
        return "";
    auto idx = text.indexOf("https://");
    if (idx < 0)
        idx = text.indexOf("http://");
    if (idx < 0)
        return "";

    size_t end = cast(size_t) idx;
    while (end < text.length)
    {
        const ch = text[end];
        if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n'
            || ch == '\'' || ch == '"' || ch == ';' || ch == ')' || ch == ',' || ch == '>' || ch == '<')
            break;
        end++;
    }
    string u = text[cast(size_t) idx .. end];
    while (u.length && (u[$ - 1] == '.' || u[$ - 1] == ',' || u[$ - 1] == ';'))
        u = u[0 .. $ - 1];
    return u;
}

/// Extract a winget package ID from `commandArgs` or `command`.
string extractWingetPackageId(const ref CliToolInstallMethod m) @safe pure
{
    string[] parts;
    if (m.commandArgs.length)
        parts = m.commandArgs.dup;
    else if (m.command.length)
        parts = m.command.split();

    foreach (i, p; parts)
    {
        if (p == "--id" && i + 1 < parts.length)
            return parts[i + 1].strip("\"'");
    }
    // Positional form: `winget install Vendor.App`
    for (size_t i = 0; i < parts.length; i++)
    {
        if (parts[i].toLower == "install" && i + 1 < parts.length)
        {
            const cand = parts[i + 1].strip("\"'");
            if (!cand.startsWith("-"))
                return cand;
        }
    }
    return "";
}

/// Detect the hosting git provider for a download/repository URL.
GitProviderKind detectGitProvider(string url) @safe pure
{
    const lo = url.toLower;
    if (lo.canFind("github.com") || lo.canFind("githubusercontent.com"))
        return GitProviderKind.github;
    if (lo.canFind("gitlab.com"))
        return GitProviderKind.gitlab;
    if (lo.canFind("codeberg.org"))
        return GitProviderKind.codeberg;
    if (lo.canFind("bitbucket.org"))
        return GitProviderKind.bitbucket;
    if (lo.canFind("gitea."))
        return GitProviderKind.gitea;
    return GitProviderKind.generic;
}

string gitProviderDisplayName(GitProviderKind p) @safe @nogc pure nothrow
{
    final switch (p)
    {
    case GitProviderKind.github:
        return "GitHub";
    case GitProviderKind.gitlab:
        return "GitLab";
    case GitProviderKind.codeberg:
        return "Codeberg";
    case GitProviderKind.bitbucket:
        return "Bitbucket";
    case GitProviderKind.gitea:
        return "Gitea";
    case GitProviderKind.generic:
        return "Direct";
    }
}

/// Extract `owner/repo` from a `https://github.com/<owner>/<repo>...` URL.
string extractGitHubRepoSlug(string url) @safe pure
{
    const lo = url.toLower;
    const marker = "github.com/";
    const pos = lo.indexOf(marker);
    if (pos < 0)
        return "";
    string rest = url[cast(size_t) pos + marker.length .. $];
    auto q = rest.indexOf('?');
    if (q >= 0)
        rest = rest[0 .. cast(size_t) q];
    auto hash = rest.indexOf('#');
    if (hash >= 0)
        rest = rest[0 .. cast(size_t) hash];
    auto segs = rest.split("/");
    if (segs.length < 2)
        return "";
    string owner = segs[0].strip;
    string repo = segs[1].strip;
    if (repo.length > 4 && repo[$ - 4 .. $].toLower == ".git")
        repo = repo[0 .. $ - 4];
    if (!owner.length || !repo.length)
        return "";
    return owner ~ "/" ~ repo;
}

/// Resolve the best user-facing project/repository page URL for a tool.
string resolveProjectPageUrl(const ref CliToolEntry tool) @safe pure
{
    if (tool.homepage.strip.length)
        return tool.homepage.strip;
    if (tool.docs.strip.length)
    {
        string d = tool.docs.strip;
        const hash = d.lastIndexOf("#readme");
        if (hash >= 0)
            d = d[0 .. cast(size_t) hash];
        return d;
    }
    foreach (ref m; tool.install)
    {
        const u = m.url.length ? m.url : extractFirstHttpUrl(m.command);
        const slug = extractGitHubRepoSlug(u);
        if (slug.length)
            return "https://github.com/" ~ slug;
    }
    foreach (ref m; tool.install)
    {
        const u = m.url.length ? m.url : extractFirstHttpUrl(m.command);
        if (u.length)
            return u;
    }
    return "";
}

private string packageManagerLabelForContext(string hostContext) @safe pure
{
    const lo = hostContext.toLower;
    if (lo.canFind("winget"))
        return "winget";
    if (lo.canFind("scoop"))
        return "scoop";
    if (lo.canFind("choco"))
        return "choco";
    if (lo.canFind("homebrew"))
        return "brew";
    if (lo.canFind("nix"))
        return "nix";
    if (lo.canFind("guix"))
        return "guix";
    if (lo.canFind("debian") || lo.canFind("ubuntu"))
        return "apt";
    if (lo.canFind("fedora"))
        return "dnf";
    if (lo.canFind("arch"))
        return "pacman";
    if (lo.canFind("alpine"))
        return "apk";
    if (lo.canFind("npm"))
        return "npm";
    if (lo.startsWith("windows"))
        return "winget";
    if (lo.startsWith("macos"))
        return "brew";
    return "pkg";
}

private bool isDistributedMethod(const ref CliToolInstallMethod m) @safe pure
{
    const ctx = m.context.toLower;
    const rt = m.runtime.toLower;
    const urlLo = m.url.toLower;
    return ctx.canFind("torrent") || ctx.canFind("magnet") || ctx.canFind("distributed") || ctx.canFind("ipfs")
        || rt.canFind("torrent") || rt.canFind("magnet") || rt.canFind("ipfs")
        || urlLo.startsWith("magnet:") || (urlLo.length > 8 && urlLo[$ - 8 .. $] == ".torrent");
}

/// Deep-copy a `CliToolInstallMethod` so mutable slices like `commandArgs` are preserved cleanly.
CliToolInstallMethod cloneInstallMethod(const ref CliToolInstallMethod m) @safe pure
{
    CliToolInstallMethod c;
    c.context = m.context;
    c.command = m.command;
    c.commandArgs = m.commandArgs.length ? m.commandArgs.dup : null;
    c.runtime = m.runtime;
    c.url = m.url;
    c.interactive = m.interactive;
    c.mutableInstall = m.mutableInstall;
    c.fallback = m.fallback;
    c.auditNote = m.auditNote;
    return c;
}

/// Deep-copy an `InstallChannelPlan` array.
InstallChannelPlan[3] cloneChannelPlans(const ref InstallChannelPlan[3] src) @safe pure
{
    InstallChannelPlan[3] dst;
    foreach (i; 0 .. 3)
    {
        dst[i].tier = src[i].tier;
        dst[i].label = src[i].label;
        dst[i].provider = src[i].provider;
        dst[i].method = cloneInstallMethod(src[i].method);
        dst[i].probeUrl = src[i].probeUrl;
        dst[i].packageId = src[i].packageId;
        dst[i].status = src[i].status;
        dst[i].tooltip = src[i].tooltip;
        dst[i].reason = src[i].reason;
    }
    return dst;
}

private bool findMethodByContext(const ref CliToolEntry tool, string ctx, out CliToolInstallMethod outMethod) @safe pure
{
    foreach (ref m; tool.install)
    {
        if (m.context == ctx)
        {
            outMethod = cloneInstallMethod(m);
            return true;
        }
    }
    return false;
}

/// Build the canonical 3-tier fallback install plan:
/// `[0]` package manager -> `[1]` distributed download (torrent) -> `[2]` git provider direct download.
InstallChannelPlan[3] resolveInstallPlan(
    const ref CliToolEntry tool,
    string hostContext,
    bool preferImmutable = true
) @safe pure
{
    InstallChannelPlan[3] plan;
    const loCtx = hostContext.toLower;
    const bool isWin = loCtx.startsWith("windows") || (!loCtx.startsWith("macos") && !loCtx.startsWith("linux") && isWindowsPlatform());
    const bool isMac = loCtx.startsWith("macos");

    // --- Tier 0: package manager ---
    plan[0].tier = InstallTier.packageManager;
    plan[0].label = packageManagerLabelForContext(hostContext);
    string[] pkgCtxCandidates;
    if (isWin)
        pkgCtxCandidates = [hostContext, "windows/winget", "windows/scoop", "windows/choco", "default/npm-global"];
    else if (isMac)
        pkgCtxCandidates = preferImmutable
            ? [hostContext, "macos/nix/default", "macos/homebrew", "default/npm-global"]
            : [hostContext, "macos/homebrew", "macos/nix/default", "default/npm-global"];
    else
        pkgCtxCandidates = [hostContext, "linux/debian/default", "linux/fedora/default", "linux/arch/default", "linux/alpine/default", "linux/homebrew", "linux/nix/default", "default/npm-global"];

    bool foundPkg = false;
    foreach (cand; pkgCtxCandidates)
    {
        if (!cand.length)
            continue;
        const cLo = cand.toLower;
        // Never treat script or git-clone contexts as a package manager.
        if (cLo.canFind("script") || cLo.canFind("git-clone") || cLo.canFind("torrent") || cLo.canFind("magnet"))
            continue;
        CliToolInstallMethod pm;
        if (findMethodByContext(tool, cand, pm))
        {
            plan[0].method = pm;
            plan[0].label = packageManagerLabelForContext(cand);
            if (plan[0].label == "winget")
                plan[0].packageId = extractWingetPackageId(pm);
            foundPkg = true;
            break;
        }
    }
    if (!foundPkg)
    {
        plan[0].status = InstallChannelStatus.unavailable;
        plan[0].tooltip = "unavailable";
        plan[0].reason = "no " ~ plan[0].label ~ " package configured";
    }

    // --- Tier 1: distributed download (torrent) ---
    plan[1].tier = InstallTier.distributed;
    plan[1].label = "torrent";
    bool foundDist = false;
    foreach (ref m; tool.install)
    {
        if (isDistributedMethod(m))
        {
            plan[1].method = cloneInstallMethod(m);
            plan[1].probeUrl = m.url.length ? m.url : extractFirstHttpUrl(m.command);
            foundDist = true;
            break;
        }
    }
    if (!foundDist)
    {
        plan[1].status = InstallChannelStatus.unavailable;
        plan[1].tooltip = "unavailable";
        plan[1].reason = "no torrent source published";
    }

    // --- Tier 2: git provider / direct download ---
    plan[2].tier = InstallTier.provider;
    string[] provCtxCandidates;
    if (isWin)
        provCtxCandidates = ["windows/pwsh-script", "default/curl-script", "default/git-clone"];
    else if (isMac)
        provCtxCandidates = ["macos/curl-script", "default/curl-script", "default/git-clone"];
    else
        provCtxCandidates = ["linux/curl-script", "default/curl-script", "default/git-clone"];

    bool foundProv = false;
    foreach (cand; provCtxCandidates)
    {
        CliToolInstallMethod pr;
        if (findMethodByContext(tool, cand, pr))
        {
            plan[2].method = pr;
            plan[2].probeUrl = pr.url.length ? pr.url : extractFirstHttpUrl(pr.command);
            foundProv = true;
            break;
        }
    }

    const projectUrl = resolveProjectPageUrl(tool);
    if (!foundProv)
    {
        // Even with no explicit download script, allow GitHub Releases probing when homepage is a GitHub repo.
        const ghSlug = extractGitHubRepoSlug(projectUrl);
        if (ghSlug.length)
        {
            plan[2].provider = GitProviderKind.github;
            plan[2].label = "GitHub download";
            plan[2].probeUrl = "https://github.com/" ~ ghSlug;
        }
        else
        {
            plan[2].provider = detectGitProvider(projectUrl);
            plan[2].label = plan[2].provider == GitProviderKind.generic
                ? "Direct download"
                : gitProviderDisplayName(plan[2].provider) ~ " download";
            plan[2].status = InstallChannelStatus.unavailable;
            plan[2].tooltip = "unavailable";
            plan[2].reason = "no direct download configured";
        }
    }
    else
    {
        const urlForProvider = plan[2].probeUrl.length ? plan[2].probeUrl : projectUrl;
        plan[2].provider = detectGitProvider(urlForProvider);
        if (plan[2].provider == GitProviderKind.generic && projectUrl.length)
            plan[2].provider = detectGitProvider(projectUrl);
        plan[2].label = plan[2].provider == GitProviderKind.generic
            ? "Direct download"
            : gitProviderDisplayName(plan[2].provider) ~ " download";
        if (!plan[2].probeUrl.length && projectUrl.length)
            plan[2].probeUrl = projectUrl;
    }

    return plan;
}

private bool isWindowsPlatform() @safe @nogc pure nothrow
{
    version (Windows)
        return true;
    else
        return false;
}

CliToolInstallMethod resolveInstallMethod(
    const ref CliToolEntry tool,
    string context,
    bool preferImmutable = true
)
{
    CliToolInstallMethod[] exact;
    foreach (ref m; tool.install)
        if (m.context == context)
            exact ~= cloneInstallMethod(m);

    if (exact.length > 0)
    {
        if (preferImmutable)
        {
            auto imm = exact.filter!(m => !m.mutableInstall).array;
            if (imm.length > 0)
                return imm[0];
        }
        return exact[0];
    }

    string[] parts = context.split("/");
    while (parts.length > 1)
    {
        parts = parts[0 .. $ - 1];
        string parentCtx = parts.join("/");
        CliToolInstallMethod[] inherited;
        foreach (ref m; tool.install)
            if (m.context == parentCtx)
                inherited ~= cloneInstallMethod(m);
        if (inherited.length > 0)
        {
            if (preferImmutable)
            {
                auto imm = inherited.filter!(m => !m.mutableInstall).array;
                if (imm.length > 0)
                    return imm[0];
            }
            return inherited[0];
        }
    }

    foreach (ref m; tool.install)
        if (m.fallback)
            return cloneInstallMethod(m);
    return CliToolInstallMethod.init;
}

/// First PATH-checkable binary from a catalog verify command.
/// Skips package runners (`npx`, `bunx`, `pnpm dlx`, `yarn dlx`) so we never
/// spawn network installs during dashboard refresh.
string primaryBinaryFromVerify(string verifyCommand)
{
    import std.string : strip, split, startsWith;

    auto parts = verifyCommand.strip.split();
    if (parts.length == 0)
        return "";

    size_t i = 0;
    auto first = parts[0];
    if (first == "npx" || first == "bunx")
        i = 1;
    else if (first == "pnpm" && parts.length > 1 && parts[1] == "dlx")
        i = 2;
    else if (first == "yarn" && parts.length > 1 && parts[1] == "dlx")
        i = 2;
    else
        return first;

    while (i < parts.length && parts[i].startsWith("-"))
        i++;
    if (i >= parts.length)
        return "";
    return parts[i];
}

private bool commandOnPathSilent(string name)
{
    if (name.length == 0)
        return false;
    import std.process : execute, Config;
    import std.string : strip;

    try
    {
        version (Windows)
        {
            auto r = execute(["where", name], null, Config.suppressConsole);
            return r.status == 0 && r.output.strip.length > 0;
        }
        else
        {
            auto r = execute(["which", name], null, Config.suppressConsole);
            return r.status == 0 && r.output.strip.length > 0;
        }
    }
    catch (Exception)
    {
        return false;
    }
}

/// True when the tool's primary binary is on PATH.
/// Does **not** run `verifyCommand` (no `npx … --version`, no console flashes).
bool isToolInstalled(string verifyCommand)
{
    return commandOnPathSilent(primaryBinaryFromVerify(verifyCommand));
}

unittest
{
    import std.file : remove, tempDir, write;
    import std.path : buildPath;

    // 1. JSON array command + runtime + url parsing
    const tmp = buildPath(tempDir(), "devhome-catalog-test.json");
    scope (exit)
        if (exists(tmp))
            remove(tmp);
    write(tmp, `{
        "version": 1,
        "contexts": [{"id": "windows/winget", "label": "Windows (winget)", "family": "windows"}],
        "tools": [{
            "id": "demo",
            "name": "Demo",
            "homepage": "https://github.com/dev-centr/demo",
            "docs": "https://github.com/dev-centr/demo#readme",
            "install": [
                {"context": "windows/winget", "command": ["winget", "install", "--id", "DevCentr.Demo", "-e"]},
                {"context": "windows/pwsh-script", "runtime": "pwsh", "command": "Invoke-WebRequest -Uri 'https://github.com/dev-centr/demo/releases/latest/download/demo.exe' -OutFile $f"}
            ]
        }]
    }`);

    auto cat = loadCliToolsCatalogFromJson(tmp);
    assert(cat.tools.length == 1);
    assert(cat.tools[0].install.length == 2);
    assert(cat.tools[0].install[0].commandArgs == ["winget", "install", "--id", "DevCentr.Demo", "-e"]);
    assert(cat.tools[0].install[0].command == "winget install --id DevCentr.Demo -e");
    assert(cat.tools[0].install[1].runtime == "pwsh");

    // 2. Helpers
    assert(extractWingetPackageId(cat.tools[0].install[0]) == "DevCentr.Demo");
    assert(extractFirstHttpUrl(cat.tools[0].install[1].command)
        == "https://github.com/dev-centr/demo/releases/latest/download/demo.exe");
    assert(detectGitProvider("https://github.com/dev-centr/demo") == GitProviderKind.github);
    assert(detectGitProvider("https://gitlab.com/org/repo") == GitProviderKind.gitlab);
    assert(detectGitProvider("https://codeberg.org/org/repo") == GitProviderKind.codeberg);
    assert(detectGitProvider("https://bitbucket.org/org/repo") == GitProviderKind.bitbucket);
    assert(detectGitProvider("https://example.com/app.exe") == GitProviderKind.generic);
    assert(extractGitHubRepoSlug("https://github.com/dev-centr/demo.git") == "dev-centr/demo");
    assert(resolveProjectPageUrl(cat.tools[0]) == "https://github.com/dev-centr/demo");

    // 3. 3-tier resolveInstallPlan ordering
    auto plan = resolveInstallPlan(cat.tools[0], "windows/winget", true);
    assert(plan[0].tier == InstallTier.packageManager);
    assert(plan[0].label == "winget");
    assert(plan[0].packageId == "DevCentr.Demo");
    assert(plan[0].status == InstallChannelStatus.pending);

    assert(plan[1].tier == InstallTier.distributed);
    assert(plan[1].label == "torrent");
    assert(plan[1].status == InstallChannelStatus.unavailable);
    assert(plan[1].tooltip == "unavailable");

    assert(plan[2].tier == InstallTier.provider);
    assert(plan[2].provider == GitProviderKind.github);
    assert(plan[2].label == "GitHub download");
    assert(plan[2].probeUrl == "https://github.com/dev-centr/demo/releases/latest/download/demo.exe");
    assert(plan[2].status == InstallChannelStatus.pending);

    // 4. GitLab repo with no explicit download script -> still creates GitLab/generic provider slot
    CliToolEntry glTool;
    glTool.id = "gl";
    glTool.name = "GL";
    glTool.homepage = "https://gitlab.com/group/app";
    auto glPlan = resolveInstallPlan(glTool, "windows/winget", true);
    assert(glPlan[0].status == InstallChannelStatus.unavailable);
    assert(glPlan[1].status == InstallChannelStatus.unavailable);
    assert(glPlan[2].provider == GitProviderKind.gitlab);
    assert(glPlan[2].label == "GitLab download");
    assert(glPlan[2].status == InstallChannelStatus.unavailable);
}
