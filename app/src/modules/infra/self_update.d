/**
 * Declarative update configuration bridge (`AppEssentials` + `update-config.kdl` / `installer.kdl`)
 * and per-user self-install into %LOCALAPPDATA%\Programs\DevCentr.
 *
 * All update checks, feed probing, SHA-256 verification, and quit-first installer apply
 * flow through the single canonical `app_essentials.AppEssentials` engine.
 */
module modules.infra.self_update;

import app_essentials : applyDeclarativeUpdateConfig, BuildInfo, loadBundledUpdateConfig;
import std.file : copy, dirEntries, exists, isFile, mkdirRecurse, SpanMode, thisExePath;
import std.path : baseName, buildNormalizedPath, buildPath, dirName;
import std.process : Config, environment, execute;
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

/// Files that ship next to DevHome.exe: [installed name, path in a dev checkout relative to app/].
/// Keep in sync with scripts/package-windows.ps1 and packaging/windows/Vibrato.nsi.
immutable string[2][] installFiles = [
    ["DevHome.exe", "DevHome.exe"],
    ["helpersd.exe", "helpersd.exe"],
    ["update-config.kdl", "../dist/payload/update-config.kdl"],
    ["devhome.ico", "assets/icons/devhome.ico"],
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
            ~ "$s.Description='DevCentr — Development Orchestration Suite and ecosystem launcher';"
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

unittest
{
    auto info = buildVibratoBuildInfo(".");
    assert(info.appId == "devhome");
    assert(info.appName == "DevHome");
    assert(info.repoSlug == "dev-centr/devhome");
    assert(info.wingetId == "DevCentr.DevHome");
    assert(info.updateConfigSource.length > 0);
    assert(info.feedUrls.length > 0);
}
