/**
 * Release update check (stable feed + GitHub Releases fallback) and
 * per-user self-install into %LOCALAPPDATA%\Programs\Vibrato.
 *
 * All network and shell work runs in child processes with
 * `Config.suppressConsole` so no console window ever appears.
 */
module modules.infra.self_update;

import std.algorithm : startsWith, endsWith, canFind;
import std.array : split;
import std.conv : to;
import std.file : exists, mkdirRecurse, copy, thisExePath, tempDir, dirEntries, SpanMode, isFile;
import std.json : parseJSON, JSONType;
import std.path : buildPath, buildNormalizedPath, dirName, baseName;
import std.process : environment, execute, Config;
import std.string : strip, toLower, indexOf;

import modules.infra.logging : logInfo, logWarning;

/// Version of this build (last released tag; bump with each release).
/// Release CI overwrites vibrato-version.txt from the tag before building,
/// so the update check compares against the real build version.
enum vibratoVersion = () {
    import std.string : strip;

    return import("vibrato-version.txt").strip;
}();

alias devcentrVersion = vibratoVersion;

/// Marketing-site stable feed (updated each ship). GitHub asset is the fallback source of truth.
enum updateFeedUrl = "https://devcentr.org/updates/vibrato/latest.json";
enum updateFeedUrlGithub = "https://github.com/dev-centr/vibrato/releases/latest/download/latest.json";
enum releasesApiUrl = "https://api.github.com/repos/dev-centr/vibrato/releases/latest";
enum releasesPageUrl = "https://github.com/dev-centr/vibrato/releases";
enum wingetPackageId = "DevCentr.Vibrato";

enum InstallChannel
{
    direct, /// Download-page / NSIS / in-app install
    winget, /// Managed by winget — do not self-replace
    portable, /// Running outside the per-user install dir
    unknown
}

struct ReleaseCheck
{
    bool ok;
    string error;
    string latestTag;
    string releaseUrl;
    /// Windows setup asset (…setup.exe), when published.
    string setupUrl;
    string setupName;
    /// Expected SHA-256 of the setup asset (lowercase hex), when known.
    string setupSha256;
    bool newer;
    InstallChannel channel;
}

/// Compare dotted numeric versions (leading `v` and pre-release suffix ignored).
int compareVersions(string a, string b) @safe pure
{
    static uint[] parts(string v) @safe pure
    {
        if (v.startsWith("v") || v.startsWith("V"))
            v = v[1 .. $];
        foreach (i, ch; v)
            if (ch == '-' || ch == '+')
            {
                v = v[0 .. i];
                break;
            }
        uint[] r;
        foreach (p; v.split("."))
        {
            uint n;
            foreach (ch; p)
            {
                if (ch < '0' || ch > '9')
                    break;
                n = n * 10 + (ch - '0');
            }
            r ~= n;
        }
        return r;
    }

    auto pa = parts(a), pb = parts(b);
    const n = pa.length > pb.length ? pa.length : pb.length;
    foreach (i; 0 .. n)
    {
        const x = i < pa.length ? pa[i] : 0;
        const y = i < pb.length ? pb[i] : 0;
        if (x != y)
            return x < y ? -1 : 1;
    }
    return 0;
}

unittest
{
    assert(compareVersions("v0.1.3", "0.1.2") > 0);
    assert(compareVersions("0.1.2", "v0.1.2") == 0);
    assert(compareVersions("0.1.10", "0.1.9") > 0);
    assert(compareVersions("0.2.0-dev", "0.1.9") > 0);
}

/// Enterprise / lab switch: set VIBRATO_UPDATE_POLICY=disabled to skip checks.
bool updatesDisabledByPolicy()
{
    auto v = environment.get("VIBRATO_UPDATE_POLICY", environment.get("UpdatePolicy", "")).toLower.strip;
    return v == "disabled" || v == "0" || v == "false" || v == "off";
}

/// Detect how this binary was installed (winget vs direct vs portable).
InstallChannel detectInstallChannel()
{
    version (Windows)
    {
        if (!runningFromInstallDir())
            return InstallChannel.portable;
        try
        {
            auto res = execute(["winget", "list", "-e", "--id", wingetPackageId, "--disable-interactivity"],
                null, Config.suppressConsole);
            if (res.status == 0 && res.output.toLower.canFind(wingetPackageId.toLower))
                return InstallChannel.winget;
        }
        catch (Exception)
        {
        }
        return InstallChannel.direct;
    }
    else
        return InstallChannel.unknown;
}

private string curlGet(string url, out string err, int timeoutSec = 20)
{
    try
    {
        auto res = execute(["curl", "-sSL", "--max-time", to!string(timeoutSec),
            "-H", "Accept: application/json",
            "-H", "User-Agent: DevCentr-Vibrato-update-check",
            url], null, Config.suppressConsole);
        if (res.status != 0)
        {
            err = "curl exited with " ~ to!string(res.status) ~ ": " ~ res.output.strip;
            return "";
        }
        return res.output;
    }
    catch (Exception e)
    {
        err = e.msg;
        return "";
    }
}

private bool parseFeed(string body, string currentVersion, ref ReleaseCheck r)
{
    auto j = parseJSON(body);
    if (j.type != JSONType.object)
        return false;
    if ("version" !in j)
        return false;
    r.latestTag = j["version"].str;
    if (!r.latestTag.startsWith("v") && !r.latestTag.startsWith("V"))
        r.latestTag = "v" ~ r.latestTag;
    r.releaseUrl = ("releaseNotes" in j) ? j["releaseNotes"].str : releasesPageUrl;
    if ("artifacts" in j && j["artifacts"].type == JSONType.object
            && "windows-x64" in j["artifacts"]
            && j["artifacts"]["windows-x64"].type == JSONType.object)
    {
        auto win = j["artifacts"]["windows-x64"];
        if ("setup" in win && win["setup"].type == JSONType.object)
        {
            auto s = win["setup"];
            if ("url" in s)
                r.setupUrl = s["url"].str;
            if ("name" in s)
                r.setupName = s["name"].str;
            if ("sha256" in s)
                r.setupSha256 = s["sha256"].str.toLower.strip;
        }
    }
    if (!r.setupName.length && r.setupUrl.length)
        r.setupName = baseName(r.setupUrl);
    r.newer = compareVersions(r.latestTag, currentVersion) > 0;
    r.ok = true;
    return true;
}

private bool parseGitHubRelease(string body, string currentVersion, ref ReleaseCheck r)
{
    auto j = parseJSON(body);
    if (j.type != JSONType.object || "tag_name" !in j)
    {
        r.error = ("message" in j) ? j["message"].str : "Unexpected GitHub response.";
        return false;
    }
    r.latestTag = j["tag_name"].str;
    r.releaseUrl = ("html_url" in j) ? j["html_url"].str : releasesPageUrl;
    string sumsUrl;
    if ("assets" in j && j["assets"].type == JSONType.array)
    {
        foreach (a; j["assets"].array)
        {
            const name = a["name"].str;
            const lower = name.toLower;
            if (lower.endsWith("setup.exe") && lower.canFind("windows") && !r.setupUrl.length)
            {
                r.setupName = name;
                r.setupUrl = a["browser_download_url"].str;
            }
            else if (lower == "sha256sums")
                sumsUrl = a["browser_download_url"].str;
        }
    }
    if (sumsUrl.length && r.setupName.length)
    {
        string err;
        auto sums = curlGet(sumsUrl, err, 20);
        if (sums.length)
            r.setupSha256 = hashForFile(sums, r.setupName);
    }
    r.newer = compareVersions(r.latestTag, currentVersion) > 0;
    r.ok = true;
    return true;
}

/// Extract lowercase SHA-256 for `fileName` from a SHA256SUMS body.
string hashForFile(string sumsBody, string fileName) @safe
{
    foreach (line; sumsBody.split("\n"))
    {
        auto t = line.strip;
        if (!t.length || t.startsWith("#"))
            continue;
        // "hash  name" or "hash *name"
        auto sp = t.indexOf(" ");
        if (sp < 0)
            continue;
        auto hash = t[0 .. sp].strip.toLower;
        auto name = t[sp + 1 .. $].strip;
        if (name.startsWith("*"))
            name = name[1 .. $].strip;
        if (name == fileName || baseName(name) == fileName)
            return hash;
    }
    return "";
}

unittest
{
    auto h = hashForFile("abc123  Vibrato-windows-x64-setup.exe\n", "Vibrato-windows-x64-setup.exe");
    assert(h == "abc123");
}

/// Query the stable feed, then GitHub Releases (blocking; call from a background thread).
ReleaseCheck checkForUpdate(string currentVersion = vibratoVersion)
{
    ReleaseCheck r;
    r.channel = detectInstallChannel();
    if (updatesDisabledByPolicy())
    {
        r.ok = true;
        r.latestTag = currentVersion;
        r.releaseUrl = releasesPageUrl;
        r.newer = false;
        r.error = "Updates disabled by policy.";
        logInfo("Update check skipped (policy)");
        return r;
    }
    try
    {
        string err;
        foreach (url; [updateFeedUrl, updateFeedUrlGithub])
        {
            auto feed = curlGet(url, err, 20);
            if (feed.length && parseFeed(feed, currentVersion, r))
            {
                logInfo("Update check (feed): latest " ~ r.latestTag ~ ", running " ~ currentVersion);
                return r;
            }
            if (err.length)
                logWarning("Update feed failed (" ~ url ~ "): " ~ err);
        }

        auto api = curlGet(releasesApiUrl, err, 20);
        if (!api.length)
        {
            r.error = err.length ? err : "Empty GitHub response.";
            return r;
        }
        if (!parseGitHubRelease(api, currentVersion, r))
            return r;
        logInfo("Update check (api): latest " ~ r.latestTag ~ ", running " ~ currentVersion);
    }
    catch (Exception e)
    {
        r.error = e.msg;
        logWarning("Update check failed: " ~ e.msg);
    }
    return r;
}

/// SHA-256 of a local file (lowercase hex) via PowerShell, or "" on failure.
string fileSha256(string path, out string err)
{
    try
    {
        string ps = "(Get-FileHash -LiteralPath '" ~ psQuote(path) ~ "' -Algorithm SHA256).Hash.ToLowerInvariant()";
        auto res = execute(["powershell", "-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden",
            "-Command", ps], null, Config.suppressConsole);
        if (res.status != 0)
        {
            err = res.output.strip;
            return "";
        }
        return res.output.strip.toLower;
    }
    catch (Exception e)
    {
        err = e.msg;
        return "";
    }
}

/// Download the setup asset to %TEMP% and verify SHA-256 when known (blocking).
string downloadSetup(ReleaseCheck rc, out string err)
{
    if (!rc.setupUrl.length)
    {
        err = "This release has no Windows setup asset.";
        return "";
    }
    auto dest = buildPath(tempDir(), rc.setupName.length ? rc.setupName : "Vibrato-setup.exe");
    try
    {
        auto res = execute(["curl", "-sSL", "--max-time", "600", "-o", dest, rc.setupUrl],
            null, Config.suppressConsole);
        if (res.status != 0 || !exists(dest))
        {
            err = "Download failed: " ~ res.output.strip;
            return "";
        }
        if (rc.setupSha256.length)
        {
            string hashErr;
            auto got = fileSha256(dest, hashErr);
            if (!got.length)
            {
                err = "Could not hash downloaded installer: " ~ hashErr;
                return "";
            }
            if (got != rc.setupSha256.toLower)
            {
                err = "Installer SHA-256 mismatch (expected " ~ rc.setupSha256 ~ ", got " ~ got ~ ").";
                return "";
            }
            logInfo("Installer SHA-256 verified.");
        }
    }
    catch (Exception e)
    {
        err = e.msg;
        return "";
    }
    return dest;
}

/// Per-user install directory: %LOCALAPPDATA%\Programs\Vibrato.
string installDir()
{
    auto la = environment.get("LOCALAPPDATA");
    if (!la.length)
        la = buildPath(environment.get("USERPROFILE", "."), "AppData", "Local");
    return buildPath(la, "Programs", "Vibrato");
}

/// True when this executable already runs from the per-user install directory.
bool runningFromInstallDir()
{
    version (Windows)
    {
        try
            return dirName(thisExePath()).toLower.strip("\\") == installDir().toLower.strip("\\");
        catch (Exception)
            return false;
    }
    else
        return true; // install button is Windows-only
}

/// Files copied by "Install Vibrato" (anything that exists beside the exe).
/// Files that ship next to Vibrato.exe: [installed name, path in a dev checkout relative to app/].
/// Keep in sync with scripts/package-windows.ps1 and packaging/windows/Vibrato.nsi.
immutable string[2][] installFiles = [
    ["Vibrato.exe", "Vibrato.exe"],
    ["helpersd.exe", "helpersd.exe"],
    ["vibrato.ico", "assets/icons/vibrato.ico"],
    ["LICENSE", "../LICENSE"],
    ["fallback-tools.json", "src/modules/cli_tools/fallback-tools.json"],
    ["fallback-advisor.kdl", "src/modules/toolchain_advisor/fallback-advisor.kdl"],
    ["fallback-advisor.json", "src/modules/toolchain_advisor/fallback-advisor.json"],
    ["distro-guide.kdl", "src/modules/wsl_manager/distro-guide.kdl"],
    ["content-types.kdl", "src/modules/content_create/content-types.kdl"],
    ["ai_stack_domain_pack.kdl", "src/modules/services/ai_stack_domain_pack.kdl"],
    ["agent_shell_registry.kdl", "src/modules/services/agent_shell_registry.kdl"],
];

/// Copy Vibrato into the per-user install dir and add a Start Menu shortcut.
/// Works from a packaged payload (data beside the exe) and from a dev checkout
/// (app/Vibrato.exe with data under app/src/modules). Returns the installed exe
/// path, or "" with `err` set.
string installSelf(out string err)
{
    version (Windows)
    {
        try
        {
            const src = dirName(thisExePath());
            const dst = installDir();
            mkdirRecurse(dst);
            foreach (f; installFiles)
            {
                foreach (cand; [buildPath(src, f[0]), buildNormalizedPath(src, f[1])])
                {
                    if (exists(cand))
                    {
                        copy(cand, buildPath(dst, f[0]));
                        break;
                    }
                }
            }
            foreach (langs; [buildPath(src, "languages"), buildPath(src, "src", "modules", "languages")])
            {
                if (!exists(langs))
                    continue;
                mkdirRecurse(buildPath(dst, "languages"));
                foreach (e; dirEntries(langs, "*.kdl", SpanMode.shallow))
                    if (e.isFile)
                        copy(e.name, buildPath(dst, "languages", baseName(e.name)));
                break;
            }
            const exe = buildPath(dst, "Vibrato.exe");
            if (!exists(exe))
            {
                err = "Vibrato.exe was not copied to " ~ dst;
                return "";
            }
            createStartMenuShortcut(exe, err);
            logInfo("Installed DevCentr Vibrato to " ~ dst);
            return exe;
        }
        catch (Exception e)
        {
            err = e.msg;
            logWarning("Install failed: " ~ e.msg);
            return "";
        }
    }
    else
    {
        err = "Install is only available on Windows.";
        return "";
    }
}

/// Create %APPDATA%\Microsoft\Windows\Start Menu\Programs\DevCentr Vibrato\DevCentr Vibrato.lnk.
bool createStartMenuShortcut(string exe, out string err)
{
    version (Windows)
    {
        auto appData = environment.get("APPDATA");
        if (!appData.length)
        {
            err = "APPDATA is not set.";
            return false;
        }
        auto dir = buildPath(appData, "Microsoft", "Windows", "Start Menu", "Programs", "DevCentr Vibrato");
        mkdirRecurse(dir);
        auto lnk = buildPath(dir, "DevCentr Vibrato.lnk");
        string ps = "$s=(New-Object -ComObject WScript.Shell).CreateShortcut('" ~ psQuote(lnk) ~ "');"
            ~ "$s.TargetPath='" ~ psQuote(exe) ~ "';"
            ~ "$s.WorkingDirectory='" ~ psQuote(dirName(exe)) ~ "';"
            ~ "$s.IconLocation='" ~ psQuote(exe) ~ ",0';$s.Save()";
        auto res = execute(["powershell", "-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden",
            "-Command", ps], null, Config.suppressConsole);
        if (res.status != 0)
        {
            err = "Shortcut creation failed: " ~ res.output.strip;
            return false;
        }
        return true;
    }
    else
    {
        err = "Shortcuts are Windows-only.";
        return false;
    }
}

private string psQuote(string s) @safe pure
{
    string o;
    foreach (ch; s)
    {
        if (ch == '\'')
            o ~= "''";
        else
            o ~= ch;
    }
    return o;
}
