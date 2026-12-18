module modules.toolchain_advisor.cache;

import std.file : exists, mkdirRecurse, readText, write;
import std.path : buildPath, dirName, absolutePath;
import std.datetime : SysTime, Clock, hours;
import std.process : execute, Config;
import std.json : JSONValue, parseJSON;

/// Git-backed cache for Stack Advisor definitions (shared with devcentr.org).
class ToolchainAdvisorCache
{
    private string cacheRoot;
    private string definitionsRepoUrl;

    enum defaults {
        repoUrl = "https://github.com/dev-centr/stack-advisor.git",
        catalogKdlPath = "catalog/advisor.kdl",
        catalogSdlPath = "catalog/advisor.sdl",
        catalogJsonPath = "catalog/advisor.json",
    }

    this(string cacheRoot, string definitionsRepoUrl = defaults.repoUrl)
    {
        this.cacheRoot = absolutePath(cacheRoot);
        this.definitionsRepoUrl = definitionsRepoUrl;
    }

    @property string cacheRootPath() const { return cacheRoot; }

    @property string repoPath() const
    {
        return buildPath(cacheRoot, "repo");
    }

    @property string cachedCatalogKdlPath() const
    {
        return buildPath(repoPath, defaults.catalogKdlPath);
    }

    @property string cachedCatalogSdlPath() const
    {
        return buildPath(repoPath, defaults.catalogSdlPath);
    }

    @property string cachedCatalogJsonPath() const
    {
        return buildPath(repoPath, defaults.catalogJsonPath);
    }

    /// Ensures clone/pull; returns true if catalog file exists after sync attempt.
    bool updateCache(bool forceful = false)
    {
        auto metadataPath = buildPath(cacheRoot, "metadata.json");
        bool needsUpdate = forceful;

        if (!needsUpdate && exists(metadataPath))
        {
            try
            {
                auto json = parseJSON(readText(metadataPath));
                auto lastStr = json["lastUpdated"].str;
                auto last = SysTime.fromISOExtString(lastStr);
                if (Clock.currTime() - last > hours(24))
                    needsUpdate = true;
            }
            catch (Exception)
            {
                needsUpdate = true;
            }
        }
        else if (!exists(metadataPath))
        {
            needsUpdate = true;
        }

        if (needsUpdate)
            performSync();

        return exists(cachedCatalogKdlPath) || exists(cachedCatalogSdlPath) || exists(cachedCatalogJsonPath);
    }

    private bool performSync()
    {
        auto path = repoPath;
        if (!exists(path))
        {
            mkdirRecurse(cacheRoot);
            auto result = execute(["git", "clone", "--depth", "1", definitionsRepoUrl, path], null, Config.suppressConsole);
            if (result.status != 0)
                return false;
        }
        else
        {
            auto result = execute(["git", "-C", path, "pull", "--ff-only"], null, Config.suppressConsole);
            if (result.status != 0)
            {
                // Shallow clone may need reset; try fetch + reset
                execute(["git", "-C", path, "fetch", "origin"], null, Config.suppressConsole);
                execute(["git", "-C", path, "reset", "--hard", "origin/main"], null, Config.suppressConsole);
            }
        }

        JSONValue metadata;
        metadata["lastUpdated"] = JSONValue(Clock.currTime().toISOExtString());
        metadata["remoteUrl"] = JSONValue(definitionsRepoUrl);
        write(buildPath(cacheRoot, "metadata.json"), metadata.toString());
        return exists(cachedCatalogKdlPath) || exists(cachedCatalogSdlPath) || exists(cachedCatalogJsonPath);
    }

    /// Prefer KDL from git (falling back to legacy SDL); else bundled fallback KDL.
    string resolveCatalogKdlPath(string fallbackKdlPath)
    {
        if (exists(cachedCatalogKdlPath))
            return cachedCatalogKdlPath;
        if (exists(cachedCatalogSdlPath))
            return cachedCatalogSdlPath;
        if (exists(fallbackKdlPath))
            return fallbackKdlPath;
        return cachedCatalogKdlPath;
    }

    alias resolveCatalogSdlPath = resolveCatalogKdlPath;

    string resolveCatalogJsonPath(string fallbackJsonPath)
    {
        if (exists(cachedCatalogJsonPath))
            return cachedCatalogJsonPath;
        return fallbackJsonPath;
    }

    @property string remoteUrl() const { return definitionsRepoUrl; }
}
