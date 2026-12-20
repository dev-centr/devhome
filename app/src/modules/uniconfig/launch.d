module modules.uniconfig.launch;

import std.file : exists;
import std.path : baseName, buildPath, extension;
import std.process : Config, environment, execute, spawnProcess;
import std.string : strip, toLower;

/// Locate the installed UniConfig Config Panel executable (without flashing a console).
string findUniConfigExe() @trusted
{
    version (Windows)
    {
        auto localApp = environment.get("LOCALAPPDATA", "");
        if (localApp.length)
        {
            auto p = buildPath(localApp, "Programs", "UniConfig Config Panel", "uniconfig.exe");
            if (exists(p))
                return p;
        }
    }
    try
    {
        version (Windows)
            auto r = execute(["where", "uniconfig"], null, Config.suppressConsole);
        else
            auto r = execute(["which", "uniconfig"], null, Config.suppressConsole);
        if (r.status == 0 && r.output.strip.length > 0)
        {
            import std.string : splitLines;
            foreach (line; r.output.splitLines)
            {
                auto cand = line.strip;
                if (cand.length && exists(cand))
                    return cand;
            }
        }
    }
    catch (Exception)
    {
    }
    version (Windows)
    {
        enum devFallback = `Z:\code\github.com\dev-centr\uniconfig\uniconfig.exe`;
        if (exists(devFallback))
            return devFallback;
    }
    return "";
}

/// True when `uniconfig` is installed locally or available on PATH.
bool uniConfigOnPath() @trusted
{
    return findUniConfigExe().length > 0;
}

bool looksLikeConfigFile(string path) @safe pure
{
    auto ext = extension(path).toLower;
    switch (ext)
    {
    case ".json", ".json5", ".yml", ".yaml", ".toml", ".ini", ".cfg", ".kdl", ".sdl", ".tfvars", ".hcl":
        return true;
    default:
        auto b = baseName(path).toLower;
        return b == ".gitconfig" || b == ".editorconfig" || b == "dub.sdl" || b == "gitconfig";
    }
}

/// Spawn the standalone UniConfig Config Panel Home UI detached with no console window.
bool openUniConfigHome() @trusted
{
    auto exe = findUniConfigExe();
    if (!exe.length)
        return false;
    try
    {
        spawnProcess([exe], null, Config.suppressConsole | Config.detached);
        return true;
    }
    catch (Exception)
    {
        return false;
    }
}

/// Spawn the standalone UniConfig Config Panel targeting a specific config file.
bool openWithUniConfig(string path) @trusted
{
    auto exe = findUniConfigExe();
    if (!exists(path) || !exe.length)
        return false;
    try
    {
        spawnProcess([exe, path], null, Config.suppressConsole | Config.detached);
        return true;
    }
    catch (Exception)
    {
        return false;
    }
}
