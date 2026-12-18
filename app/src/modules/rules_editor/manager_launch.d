/// Locate and launch the standalone Agent Rules Manager desktop application.
module modules.rules_editor.manager_launch;

import modules.infra.os_open : launchDetached;
import std.algorithm : splitter;
import std.file : exists, isFile;
import std.path : buildPath;
import std.process : environment;

/// Resolve the installed Agent Rules Manager desktop executable, if present.
string findAgentRulesManagerExe() nothrow
{
    try
    {
        version (Windows)
        {
            string[] candidates;
            if (auto localApp = environment.get("LOCALAPPDATA"))
                candidates ~= buildPath(localApp, "Programs", "AgentRulesManager", "AgentRulesManager.exe");
            if (auto pf = environment.get("ProgramFiles"))
                candidates ~= buildPath(pf, "AgentRulesManager", "AgentRulesManager.exe");
            if (auto codeRoot = environment.get("CODE_ROOT"))
            {
                candidates ~= buildPath(codeRoot, "github.com", "dev-centr", "agent-rules-manager", "desktop",
                    "src-tauri", "target", "release", "agent-rules-manager-desktop.exe");
                candidates ~= buildPath(codeRoot, "github.com", "dev-centr", "rules-manager", "desktop",
                    "src-tauri", "target", "release", "agent-rules-manager-desktop.exe");
            }
            else if (auto codeEnv = environment.get("code"))
            {
                candidates ~= buildPath(codeEnv, "github.com", "dev-centr", "agent-rules-manager", "desktop",
                    "src-tauri", "target", "release", "agent-rules-manager-desktop.exe");
                candidates ~= buildPath(codeEnv, "github.com", "dev-centr", "rules-manager", "desktop",
                    "src-tauri", "target", "release", "agent-rules-manager-desktop.exe");
            }

            foreach (c; candidates)
            {
                if (c.exists && c.isFile)
                    return c;
            }
            if (auto pathEnv = environment.get("PATH"))
            {
                foreach (dir; splitter(pathEnv, ';'))
                {
                    if (!dir.length)
                        continue;
                    foreach (exeName; ["AgentRulesManager.exe", "agent-rules-manager-desktop.exe"])
                    {
                        auto p = buildPath(dir, exeName);
                        if (p.exists && p.isFile)
                            return p;
                    }
                }
            }
        }
        else
        {
            if (auto pathEnv = environment.get("PATH"))
            {
                foreach (dir; splitter(pathEnv, ':'))
                {
                    if (!dir.length)
                        continue;
                    foreach (exeName; ["AgentRulesManager", "agent-rules-manager-desktop"])
                    {
                        auto p = buildPath(dir, exeName);
                        if (p.exists && p.isFile)
                            return p;
                    }
                }
            }
        }
    }
    catch (Exception)
    {
    }
    return null;
}

/// Launch Agent Rules Manager detached with console suppression.
bool openAgentRulesManager() nothrow
{
    auto exe = findAgentRulesManagerExe();
    if (!exe.length)
        return false;
    return launchDetached([exe]);
}
