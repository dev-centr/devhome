module modules.content_create.launch;

import modules.content_create.ecosystem_tags : resolveInitialTags;
import modules.content_create.model : CreateContentOptions;
import modules.content_create.project_create : showNewProjectDialog;
import modules.content_create.ui : showNewFileLauncher;
import std.algorithm : startsWith;
import std.array : split;
import std.string : strip;

struct LaunchArgs
{
    string mode; /// new-file | new-project | new-installer | emit-ci | inplace-path | open | ""
    string path;
    string[] tags;
}

LaunchArgs parseLaunchArgs(string[] args)
{
    LaunchArgs la;
    foreach (a; args)
    {
        if (a.startsWith("--mode="))
            la.mode = a["--mode=".length .. $].strip();
        else if (a.startsWith("--path="))
            la.path = a["--path=".length .. $].strip();
        else if (a.startsWith("--tags="))
        {
            auto raw = a["--tags=".length .. $].strip();
            foreach (t; raw.split(","))
            {
                auto s = t.strip();
                if (s.length)
                    la.tags ~= s;
            }
        }
    }
    return la;
}

/// Window title for a specialized create mode.
string specializedModeTitle(LaunchArgs la)
{
    switch (la.mode)
    {
    case "new-project":
        return "DevHome — New Project";
    case "emit-ci":
        return "DevHome — New Installer CI pipeline";
    case "new-installer":
        return "DevHome — New Installer Project";
    case "inplace-path":
        return "DevHome — Install in-place";
    default:
        return "DevHome — New File";
    }
}

/// Push the modal for a specialized create mode (Explorer / CLI). The host runs
/// standalone and closes its window once the last modal is closed.
void runSpecializedMode(LaunchArgs la)
{
    import modules.content_create.installer_create : showNewInstallerDialog, runInPlacePath;

    if (la.mode == "inplace-path")
        runInPlacePath(la.path);
    else if (la.mode == "new-project")
        showNewProjectDialog(la.path, la.tags);
    else if (la.mode == "new-installer" || la.mode == "emit-ci")
        showNewInstallerDialog(la.path, la.mode == "emit-ci");
    else
    {
        CreateContentOptions opts;
        opts.repoPath = la.path;
        auto inferred = resolveInitialTags(la.path, la.tags);
        opts.initialTags = inferred.tags;
        opts.tagSourceHint = inferred.hint;
        showNewFileLauncher(opts);
    }
}
