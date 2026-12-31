/// Registry of unbundled standalone DevCentr apps launched from Home or installed
/// via the existing `equivalence-rules-cli` scripting pipeline (`install_runner`).
module modules.infra.suite_launch;

import std.file : exists, isFile;
import std.path : buildPath;
import std.process : Config, environment, execute, spawnProcess;
import std.string : splitLines, strip;

struct SuiteAppSpec
{
    string toolId;        /// matching ID in equivalence-rules-cli catalog
    string title;         /// crisp noun title for Home square card
    string subtitle;      /// concise 2-4 word role hint
    string exeName;       /// primary Windows executable / PATH command
    string installSubDir; /// folder under %LOCALAPPDATA%\Programs\
    string devRelPath;    /// optional fallback under CODE_ROOT\github.com\dev-centr\
    string[] launchArgs;  /// optional CLI args when launching GUI (e.g. ["gui"])
}

static immutable SuiteAppSpec[] devCentrSuiteApps = [
    SuiteAppSpec("devcentr-projects", "Projects", "Workspace browser", "DevCentrProjects.exe", "DevCentr Projects", "projects/bin/DevCentrProjects.exe", null),
    SuiteAppSpec("devcentr-vibrato", "Vibrato", "AI workspace", "Vibrato.exe", "Vibrato", "vibrato/app/Vibrato.exe", null),
    SuiteAppSpec("devcentr-meditation", "Meditation", "Code editor", "meditation.exe", "Meditation", "meditation/meditation.exe", null),
    SuiteAppSpec("devcentr-uniconfig", "UniConfig", "Config panel", "uniconfig.exe", "UniConfig Config Panel", "uniconfig/uniconfig.exe", null),
    SuiteAppSpec("devcentr-font-browser", "Font Browser", "Typeface lab", "FontBrowser.exe", "FontBrowser", "font-browser/FontBrowser.exe", null),
    SuiteAppSpec("devcentr-chat-atlas", "Chat Atlas", "Chat search", "chat-atlas.exe", "ChatAtlas", "chat-atlas/chat-atlas.exe", ["gui"]),
    SuiteAppSpec("devcentr-rundock", "Rundock", "Server dock", "rundock.exe", "Rundock", "rundock/rundock.exe", null),
    SuiteAppSpec("devcentr-pathman", "Pathman", "PATH editor", "pathman-gui.exe", "DevCentr\\Pathman", "pathman/pathman-gui.exe", null),
    SuiteAppSpec("devcentr-library-toolbox", "Libraries", "Package shelves", "library-toolbox.exe", "LibraryToolbox", "library-toolbox/library-toolbox.exe", null),
    SuiteAppSpec("devcentr-themed-svg-studio", "SVG Studio", "Themed SVGs", "themed-svg-studio.exe", "ThemedSvgStudio", "themed-svg-studio/themed-svg-studio.exe", null),
    SuiteAppSpec("rules-manager", "Rules Manager", "Agent rules", "rulesd.exe", "AgentRulesManager", "agent-rules-manager/rulesd.exe", null),
    SuiteAppSpec("freecli-plush", "Plus Shell", "Structured shell", "plush.exe", "FreeCLI\\Plush", "", null),
    SuiteAppSpec("devcentr-pkgpublish", "PkgPublish", "Package publisher", "pkgpublish.exe", "PkgPublish", "pkgpublish/pkgpublish.exe", null),
    SuiteAppSpec("devcentr-gent-mail", "Gent Mail", "Agent inbox", "gent-mail.exe", "DevCentr\\GentMail", "gent-mail/gent-mail.exe", null),
    SuiteAppSpec("devcentr-repodrive", "RepoDrive", "Virtual repo drive", "repodrive-gui.exe", "RepoDrive", "repo-drive/repodrive-gui.exe", null),
    SuiteAppSpec("devcentr-keyward", "Keyward", "SSH agent & keys", "keyward.exe", "DevCentr\\Keyward", "keyward/keyward.exe", null),
];

/// Return the best existing executable path for a suite app, or "" if not installed.
/// When `probeWhere` is false, checks only local filesystem locations (safe for startup/UI thread).
string findSuiteAppExe(const ref SuiteAppSpec spec, string codeRoot, bool probeWhere = true) @trusted
{
    version (Windows)
    {
        auto localApp = environment.get("LOCALAPPDATA", "");
        if (localApp.length && spec.installSubDir.length)
        {
            const p = buildPath(localApp, "Programs", spec.installSubDir, spec.exeName);
            if (exists(p) && isFile(p))
                return p;
        }
        auto up = environment.get("USERPROFILE", "");
        if (up.length)
        {
            const shim = buildPath(up, ".local", "bin", spec.exeName);
            if (exists(shim) && isFile(shim))
                return shim;
        }
    }
    if (probeWhere)
    {
        try
        {
            const cmdStem = spec.exeName.length > 4 && spec.exeName[$ - 4 .. $] == ".exe"
                ? spec.exeName[0 .. $ - 4] : spec.exeName;
            version (Windows)
                auto r = execute(["where", cmdStem], null, Config.suppressConsole);
            else
                auto r = execute(["which", cmdStem], null, Config.suppressConsole);
            if (r.status == 0)
            {
                foreach (line; r.output.splitLines)
                {
                    const cand = line.strip;
                    if (cand.length && exists(cand) && isFile(cand))
                        return cand;
                }
            }
        }
        catch (Exception)
        {
        }
    }
    if (codeRoot.length && spec.devRelPath.length)
    {
        const devP = buildPath(codeRoot, "github.com", "dev-centr", spec.devRelPath);
        if (exists(devP) && isFile(devP))
            return devP;
    }
    return "";
}

/// Launch a suite app detached with zero console window.
bool launchSuiteApp(const ref SuiteAppSpec spec, string codeRoot, string[] extraArgs = null) @trusted
{
    const exe = findSuiteAppExe(spec, codeRoot);
    if (!exe.length)
        return false;
    string[] argv = [exe];
    foreach (a; spec.launchArgs)
        argv ~= a;
    foreach (a; extraArgs)
        argv ~= a;
    try
    {
        spawnProcess(argv, null, Config.suppressConsole | Config.detached);
        return true;
    }
    catch (Exception)
    {
        return false;
    }
}

unittest
{
    assert(devCentrSuiteApps.length >= 10);
    bool[string] seen;
    foreach (ref s; devCentrSuiteApps)
    {
        assert((s.toolId in seen) is null, "Duplicate suite toolId: " ~ s.toolId);
        seen[s.toolId] = true;
        // Noun titles: never start with imperative verb prefixes.
        assert(!(s.title.length >= 5 && s.title[0 .. 5] == "Open "), "Title must be noun: " ~ s.title);
        assert(!(s.title.length >= 4 && s.title[0 .. 4] == "Run "), "Title must be noun: " ~ s.title);
    }
}
