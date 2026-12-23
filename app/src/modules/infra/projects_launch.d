/// Finds and launches the separate DevCentr Projects app (dev-centr/projects, DevCentrProjects.exe).
module modules.infra.projects_launch;

import std.file : exists, isFile;
import std.path : buildPath;
import std.process : environment;

import modules.infra.os_open : launchDetached;

/// File name of the Projects executable.
enum string projectsExeName = "DevCentrProjects.exe";

/// Places the Projects exe may live, best first: an explicit override (`DEVCENTR_PROJECTS_EXE`), the per-user
/// install (`%LOCALAPPDATA%\Programs\DevCentr Projects`), then a development build in the code checkout.
string[] projectsExeCandidates(string overrideExe, string localAppData, string codeRoot) @safe
{
    string[] list;
    if (overrideExe.length)
        list ~= overrideExe;
    if (localAppData.length)
        list ~= buildPath(localAppData, "Programs", "DevCentr Projects", projectsExeName);
    if (codeRoot.length)
        list ~= buildPath(codeRoot, "github.com", "dev-centr", "projects", "bin", projectsExeName);
    return list;
}

/// The first candidate that exists, or "" when Projects is not installed.
string findProjectsExe(string codeRoot) @trusted
{
    foreach (c; projectsExeCandidates(environment.get("DEVCENTR_PROJECTS_EXE", ""),
            environment.get("LOCALAPPDATA", ""), codeRoot))
    {
        if (exists(c) && isFile(c))
            return c;
    }
    return "";
}

/// Command line for the Projects app: `--project <folder>` selects a project at start-up.
string[] projectsLaunchArgs(string exe, string projectPath) @safe
{
    string[] argv = [exe];
    if (projectPath.length)
        argv ~= ["--project", projectPath];
    return argv;
}

/// Start the Projects app detached. Returns false (and an explanation in `error`) when it is not installed or
/// could not be started.
bool launchProjectsApp(string codeRoot, string projectPath, out string error) @trusted
{
    const exe = findProjectsExe(codeRoot);
    if (!exe.length)
    {
        error = "DevCentr Projects is not installed (looked for " ~ projectsExeName ~ ")";
        return false;
    }
    if (!launchDetached(projectsLaunchArgs(exe, projectPath)))
    {
        error = "Could not start " ~ exe;
        return false;
    }
    return true;
}

unittest
{
    import std.path : buildPath;

    auto all = projectsExeCandidates("C:\\tools\\p.exe", "C:\\Users\\x\\AppData\\Local", "Z:\\code");
    assert(all.length == 3 && all[0] == "C:\\tools\\p.exe");
    assert(all[1] == buildPath("C:\\Users\\x\\AppData\\Local", "Programs", "DevCentr Projects", "DevCentrProjects.exe"));
    assert(all[2] == buildPath("Z:\\code", "github.com", "dev-centr", "projects", "bin", "DevCentrProjects.exe"));
    // Nothing known: no candidates.
    assert(projectsExeCandidates("", "", "").length == 0);
    assert(projectsLaunchArgs("a.exe", "") == ["a.exe"]);
    assert(projectsLaunchArgs("a.exe", "Z:\\code\\x") == ["a.exe", "--project", "Z:\\code\\x"]);
}

unittest
{
    // A missing install is reported, not thrown.
    import std.file : tempDir;
    string err;
    // Use an override that does not exist and an empty code root; LOCALAPPDATA may hold a real install,
    // so only assert on the pure helpers above and on the error text shape.
    if (findProjectsExe(buildPath(tempDir(), "no-such-code-root")).length == 0)
    {
        assert(!launchProjectsApp(buildPath(tempDir(), "no-such-code-root"), "", err));
        assert(err.length > 0);
    }
}
