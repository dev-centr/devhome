/**
 * Declarative update configuration bridge (`AppEssentials` + `update-config.kdl` / `installer.kdl`)
 * and per-user self-install into %LOCALAPPDATA%\Programs\DevCentr.
 *
 * All update checks, feed probing, SHA-256 verification, and quit-first installer apply
 * flow through the single canonical `app_essentials.AppEssentials` engine.
 */
module modules.infra.self_update;

import app_essentials : applyDeclarativeUpdateConfig, BuildInfo, ensureUpdaterRunning,
    loadBundledUpdateConfig, updaterExePath, updaterReachable;
import std.file : copy, dirEntries, exists, isFile, mkdirRecurse, SpanMode, thisExePath;
import std.path : baseName, buildNormalizedPath, buildPath, dirName;
import std.process : Config, environment, execute, spawnProcess;
import std.string : strip, toLower;

import modules.infra.logging : logInfo, logWarning;

/// Version of this build (last released tag; bump with each release).
/// Release CI overwrites vibrato-version.txt from the tag before building,
/// so the update check compares against the real build version.
enum vibratoVersion = () {
    import std.string : strip;

    return import("vibrato-version.txt").strip;
}();

alias devcentrVersion = vibratoVersion;

/// Embedded copy of the canonical `installer.kdl` declarative manifest (fallback if no sidecar file exists).
enum embeddedInstallerKdl = import("installer.kdl");

enum releasesPageUrl = "https://github.com/dev-centr/devhome/releases";
enum defaultRepoSlug = "dev-centr/devhome";
enum wingetPackageId = "DevCentr.DevHome";

/**
 * Construct canonical `BuildInfo` for `AppEssentials`, loading declarative update paths from
 * `<exeDir>/update-config.kdl`, then `<exeDir>/../installer.kdl`, then embedded `installer.kdl`.
 */
BuildInfo buildVibratoBuildInfo(string dataRootPath) @trusted
{
    string exePath;
    try
        exePath = thisExePath();
    catch (Exception)
        exePath = "";

    BuildInfo binfo;
    binfo.appId = "devhome";
    binfo.appName = "DevHome";
    binfo.appVersion = vibratoVersion;
    binfo.toolkit = "D + dui / dew / tgc";
    binfo.issuesUrl = "https://github.com/dev-centr/devhome/issues";
    binfo.homepageUrl = "https://devcentr.org/devhome";
    binfo.logsDir = buildPath(dataRootPath, "logs");
    binfo.configDir = dataRootPath;
    binfo.dataDir = dataRootPath;
    binfo.executablePath = exePath;
    binfo.quietInstallerArgs = ["/S"];
    binfo.relaunchAfterInstall = true;

    auto decl = loadBundledUpdateConfig(exePath, embeddedInstallerKdl);
    applyDeclarativeUpdateConfig(binfo, decl);

    // Defensive fallbacks only if the declarative config was somehow empty.
    if (!binfo.repoSlug.length)
        binfo.repoSlug = defaultRepoSlug;
    if (!binfo.wingetId.length)
        binfo.wingetId = wingetPackageId;
    return binfo;
}

/// Per-user install directory: %LOCALAPPDATA%\Programs\DevCentr.
string installDir()
{
    auto la = environment.get("LOCALAPPDATA");
    if (!la.length)
        la = buildPath(environment.get("USERPROFILE", "."), "AppData", "Local");
    return buildPath(la, "Programs", "DevCentr");
}

/// All recognized DevHome installation directories (per-user and Program Files machine scope).
string[] allInstallDirs()
{
    string[] dirs;
    static string normDir(string p) @safe
    {
        auto r = p.strip().toLower();
        while (r.length && (r[$ - 1] == '\\' || r[$ - 1] == '/'))
            r = r[0 .. $ - 1];
        return r;
    }
    dirs ~= normDir(installDir());
    version (Windows)
    {
        foreach (envName; ["ProgramFiles", "ProgramW6432"])
        {
            auto pf = environment.get(envName, "");
            if (pf.length)
            {
                auto d1 = normDir(buildPath(pf, "DevCentr"));
                auto d2 = normDir(buildPath(pf, "DevHome"));
                bool dup1 = false, dup2 = false;
                foreach (e; dirs)
                {
                    if (e == d1) dup1 = true;
                    if (e == d2) dup2 = true;
                }
                if (!dup1) dirs ~= d1;
                if (!dup2) dirs ~= d2;
            }
        }
    }
    return dirs;
}

/// True when this executable already runs from a recognized per-user or Program Files install directory.
bool runningFromInstallDir()
{
    version (Windows)
    {
        try
        {
            auto cur = dirName(thisExePath()).toLower.strip("\\");
            foreach (d; allInstallDirs())
                if (cur == d)
                    return true;
            return false;
        }
        catch (Exception)
            return false;
    }
    else
        return true; // install button is Windows-only
}

/// Locate a bundled Ibex installer executable alongside the running binary (or in ../dist).
string findBundledInstaller(string exeDirOverride = "")
{
    version (Windows)
    {
        try
        {
            const base = exeDirOverride.length ? exeDirOverride : dirName(thisExePath());
            string[] candidates = [
                buildNormalizedPath(base, "DevHome-windows-x64-setup.exe"),
                buildNormalizedPath(base, "DevHome-setup.exe"),
                buildNormalizedPath(base, "setup", "DevHome-windows-x64-setup.exe"),
                buildNormalizedPath(base, "..", "dist", "DevHome-windows-x64-setup.exe"),
                buildNormalizedPath(base, "..", "dist", "upload", "DevHome-windows-x64-setup.exe"),
            ];
            foreach (c; candidates)
                if (exists(c) && isFile(c))
                    return c;
        }
        catch (Exception)
        {
        }
    }
    return "";
}

/// Files that ship next to DevHome.exe: [installed name, path in a dev checkout relative to app/].
/// Keep in sync with scripts/package-windows.ps1 and packaging/windows/Vibrato.nsi.
immutable string[2][] installFiles = [
    ["DevHome.exe", "DevHome.exe"],
    ["helpersd.exe", "helpersd.exe"],
    ["reload.exe", "reload.exe"],
    ["update-config.kdl", "../dist/payload/update-config.kdl"],
    ["devhome.ico", "assets/icons/devhome.ico"],
    ["devhome-legacy.ico", "assets/icons/history/devhome.ico"],
    ["vibrato.ico", "assets/icons/vibrato.ico"],
    ["LICENSE", "../LICENSE"],
    ["fallback-tools.json", "src/modules/cli_tools/fallback-tools.json"],
    ["fallback-advisor.kdl", "src/modules/toolchain_advisor/fallback-advisor.kdl"],
    ["fallback-advisor.json", "src/modules/toolchain_advisor/fallback-advisor.json"],
    ["distro-guide.kdl", "src/modules/wsl_manager/distro-guide.kdl"],
    ["content-types.kdl", "src/modules/content_create/content-types.kdl"],
];

/// Copy DevHome into the per-user install dir and add a Start Menu shortcut.
/// Works from a packaged payload (data beside the exe) and from a dev checkout
/// (app/DevHome.exe with data under app/src/modules). Returns the installed exe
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
            foreach (layouts; [buildPath(src, "interaction-layouts"), buildPath(src, "src", "modules", "project-visualizer", "interaction-layouts")])
            {
                if (!exists(layouts))
                    continue;
                mkdirRecurse(buildPath(dst, "interaction-layouts"));
                foreach (e; dirEntries(layouts, "*.kdl", SpanMode.shallow))
                    if (e.isFile)
                        copy(e.name, buildPath(dst, "interaction-layouts", baseName(e.name)));
                break;
            }
            const exe = buildPath(dst, "DevHome.exe");
            if (!exists(exe))
            {
                err = "DevHome.exe was not copied to " ~ dst;
                return "";
            }
            createStartMenuShortcut(exe, err);
            logInfo("Installed DevHome to " ~ dst);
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

/// Create %APPDATA%\Microsoft\Windows\Start Menu\Programs\DevCentr\DevHome.lnk
/// and register App Paths aliases so Start Menu search matches both DevHome and DevCentr.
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
        auto dir = buildPath(appData, "Microsoft", "Windows", "Start Menu", "Programs", "DevCentr");
        mkdirRecurse(dir);
        auto lnk = buildPath(dir, "DevHome.lnk");
        auto legacy1 = buildPath(dir, "DevCentr.lnk");
        auto legacy2 = buildPath(appData, "Microsoft", "Windows", "Start Menu", "Programs", "DevCentr Home.lnk");
        auto legacy3Dir = buildPath(appData, "Microsoft", "Windows", "Start Menu", "Programs", "DevCentr Home");
        auto legacy3 = buildPath(legacy3Dir, "DevCentr Home.lnk");
        auto exeDir = dirName(exe);
        string ps = "$sh=New-Object -ComObject WScript.Shell;"
            ~ "foreach($o in @('" ~ psQuote(legacy1) ~ "','" ~ psQuote(legacy2) ~ "','" ~ psQuote(legacy3) ~ "')){Remove-Item -LiteralPath $o -Force -ErrorAction SilentlyContinue};"
            ~ "if(Test-Path -LiteralPath '" ~ psQuote(legacy3Dir) ~ "'){try{if(!(Get-ChildItem -LiteralPath '" ~ psQuote(legacy3Dir) ~ "' -Force)){Remove-Item -LiteralPath '" ~ psQuote(legacy3Dir) ~ "' -Force}}catch{}};"
            ~ "$s=$sh.CreateShortcut('" ~ psQuote(lnk) ~ "');"
            ~ "$s.TargetPath='" ~ psQuote(exe) ~ "';"
            ~ "$s.WorkingDirectory='" ~ psQuote(exeDir) ~ "';"
            ~ "$s.Description='DevCentr - Development Orchestration Suite and ecosystem launcher';"
            ~ "$s.IconLocation='" ~ psQuote(exe) ~ ",0';$s.Save();"
            ~ "foreach($a in @('DevHome.exe','DevCentr.exe')){$k='HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\App Paths\\'+$a;New-Item -Path $k -Force | Out-Null;Set-ItemProperty -Path $k -Name '(Default)' -Value '" ~ psQuote(exe) ~ "';Set-ItemProperty -Path $k -Name 'Path' -Value '" ~ psQuote(exeDir) ~ "'};";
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

/// Start the installed App Updater, or install a copy bundled beside DevHome.
void ensureSuiteUpdater() @trusted
{
    version (Windows)
    {
        if (environment.get("CI", "").length || environment.get("RUNDOCK", "").length
            || environment.get("APP_ESSENTIALS_SKIP_UPDATER", "").length)
            return;
        if (updaterReachable())
            return;
        if (updaterExePath().length)
        {
            ensureUpdaterRunning();
            return;
        }
        string bundled;
        try
        {
            auto beside = buildPath(dirName(thisExePath()), "app-updater.exe");
            if (exists(beside))
                bundled = beside;
        }
        catch (Exception)
        {
        }
        if (!bundled.length)
            return;
        auto destDir = buildPath(environment.get("LOCALAPPDATA", ""), "Programs", "DevCentr App Updater");
        auto dest = buildPath(destDir, "app-updater.exe");
        auto keysSrc = buildPath(dirName(bundled), "feed-keys.kdl");
        try
        {
            mkdirRecurse(destDir);
            copy(bundled, dest);
            if (exists(keysSrc))
                copy(keysSrc, buildPath(destDir, "feed-keys.kdl"));
            execute([dest, "install-startup"], null, Config.suppressConsole);
            spawnProcess([dest, "daemon"], null, Config.suppressConsole | Config.detached);
            logInfo("Installed and started App Updater from the DevHome payload.");
        }
        catch (Exception e)
        {
            logWarning("Could not install App Updater: " ~ e.msg);
        }
    }
}

unittest
{
    auto info = buildVibratoBuildInfo(".");
    assert(info.appId == "devhome");
    assert(info.appName == "DevHome");
    assert(info.repoSlug == "dev-centr/devhome");
    assert(info.wingetId == "DevCentr.DevHome");
    assert(info.updateConfigSource.length > 0);
    assert(info.feedUrls.length > 0);

    auto dirs = allInstallDirs();
    assert(dirs.length >= 1);
    version (Windows)
    {
        import std.algorithm : canFind;
        import std.file : rmdirRecurse, tempDir, write;
        assert(dirs.length >= 2);
        assert(dirs[0].canFind("devcentr"));
        auto tmp = buildPath(tempDir(), "devhome-bundled-inst-test");
        if (exists(tmp)) rmdirRecurse(tmp);
        mkdirRecurse(tmp);
        scope (exit) if (exists(tmp)) rmdirRecurse(tmp);
        assert(findBundledInstaller(tmp) == "");
        auto fakeSetup = buildPath(tmp, "DevHome-windows-x64-setup.exe");
        write(fakeSetup, "MZ");
        assert(findBundledInstaller(tmp) == buildNormalizedPath(fakeSetup));
    }
}
