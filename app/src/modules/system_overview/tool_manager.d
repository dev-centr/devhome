module modules.system_overview.tool_manager;

import modules.cli_tools.model;
import modules.cli_tools.catalog;
import ui.context : runAsync, uiRebuild;
import std.array;
import std.algorithm;
import std.path;

struct ToolStatus {
    string name;
    string icon;
    string[] techStacks;
    bool isInstalled;
    string installLocation;
    bool onPath;
    string[] pathVariables;
    string toolId;
    string verifyCommand;
}

struct ToolStackGroup {
    string name;
    ToolStatus[] tools;
}

class ToolManager {
    ToolStatus[] allTools;
    CliToolsCatalog _catalog;
    bool loading;
    bool loaded;
    private ToolStackGroup[] _cachedInstalled;
    private ToolStackGroup[] _cachedAvailable;
    private bool _hasInstalledCache;
    private bool _hasAvailableCache;

    this(bool deferScan = false) {
        if (!deferScan)
            refresh(null);
    }

    private void invalidateGroupCache() {
        _cachedInstalled = null;
        _cachedAvailable = null;
        _hasInstalledCache = false;
        _hasAvailableCache = false;
    }

    private ToolStatus[] scanTools(const ref CliToolsCatalog cat) {
        ToolStatus[] scanned;
        if (cat.tools.length > 0) {
            foreach (t; cat.tools) {
                bool installed = isToolInstalled(t.verifyCommand);
                string icon = categoryIcon(t.categories);
                scanned ~= ToolStatus(
                    t.name.length ? t.name : t.id,
                    icon,
                    t.categories.length ? t.categories.dup : ["CLI"],
                    installed,
                    installed ? t.launchCommand : "",
                    installed,
                    installed ? ["PATH"] : [],
                    t.id,
                    t.verifyCommand
                );
            }
            return scanned;
        }
        scanned ~= ToolStatus("GitHub CLI (gh)", "terminal", ["vcs", "devops"], isToolInstalled("gh --version"), "", true, ["PATH"], "gh", "gh --version");
        scanned ~= ToolStatus("Turso CLI", "database", ["database", "backend"], isToolInstalled("turso --version"), "", false, [], "turso", "turso --version");
        return scanned;
    }

    void refresh(CliToolsCatalog* catalog) {
        invalidateGroupCache();
        _catalog = catalog !is null ? *catalog : CliToolsCatalog.init;
        allTools = scanTools(_catalog);
        loading = false;
        loaded = true;
    }

    void refreshAsync(CliToolsCatalog* catalog) {
        if (loading)
            return;
        loading = true;
        _catalog = catalog !is null ? *catalog : CliToolsCatalog.init;
        auto catCopy = _catalog;
        ToolStatus[] scanned;
        runAsync("tool-manager-scan", () {
            scanned = scanTools(catCopy);
        }, (string _) {
            invalidateGroupCache();
            allTools = scanned;
            loading = false;
            loaded = true;
            uiRebuild();
        });
    }

    private string categoryIcon(const(string)[] categories) {
        foreach (c; categories) {
            if (c == "database") return "database";
            if (c == "deployment" || c == "hosting") return "cloud";
            if (c == "vcs" || c == "git") return "terminal";
            if (c == "containers" || c == "kubernetes") return "cpu";
            if (c == "immutable" || c == "package-manager") return "settings";
        }
        return "terminal";
    }

    ToolStackGroup[] getGroupedTools(bool installedOnly) {
        if (installedOnly && _hasInstalledCache)
            return _cachedInstalled;
        if (!installedOnly && _hasAvailableCache)
            return _cachedAvailable;
        ToolStackGroup[] groups;
        string[] stacks;
        foreach (tool; allTools) {
            if (tool.isInstalled != installedOnly) continue;
            foreach (s; tool.techStacks) {
                if (!stacks.canFind(s)) stacks ~= s;
            }
        }
        sort(stacks);

        foreach (stack; stacks) {
            ToolStatus[] toolsInStack;
            foreach (tool; allTools) {
                if (tool.isInstalled != installedOnly) continue;
                if (tool.techStacks.canFind(stack))
                    toolsInStack ~= tool;
            }
            if (!toolsInStack.empty)
                groups ~= ToolStackGroup(stack, toolsInStack);
        }
        if (installedOnly) {
            _cachedInstalled = groups;
            _hasInstalledCache = true;
        } else {
            _cachedAvailable = groups;
            _hasAvailableCache = true;
        }
        return groups;
    }
}
