module modules.cli_tools.ui;

import dui;
import ui.kit;
import ui.context;
import modules.cli_tools.model;
import modules.cli_tools.catalog;
import modules.cli_tools.context;
import modules.cli_tools.install_runner;
import modules.infra.ui : openUrlInBrowser;
import std.conv : to;
import std.algorithm : canFind, sort;
import std.array : array, join;
import std.file : getcwd;
import std.string : toLower;

/// Catalog of installable CLI tools (equivalence-rules-cli profiles).
class CliToolsCatalogPanel
{
    CliToolsCatalog _catalog;
    string _contextId;
    bool _preferImmutable;
    string _dataRoot;
    void delegate() _onChange;
    State!string filter;
    bool[string] installed;
    bool probed;
    string busyTool;

    this(CliToolsCatalog catalog, string contextId, bool preferImmutable, string dataRoot, void delegate() onChange = null)
    {
        _catalog = catalog;
        _contextId = contextId;
        _preferImmutable = preferImmutable;
        _dataRoot = dataRoot;
        _onChange = onChange;
        probe();
    }

    static string bundledFallbackJsonPath()
    {
        import std.path : buildPath, dirName;
        import std.file : exists, thisExePath;

        string p = buildPath(getcwd(), "src", "modules", "cli_tools", "fallback-tools.json");
        if (exists(p))
            return p;
        return buildPath(dirName(thisExePath()), "fallback-tools.json");
    }

    /// PATH checks for every tool, off the UI thread.
    void probe()
    {
        bool[string] map;
        auto tools = _catalog.tools.dup;
        runAsync("cli-tools-probe", () {
            foreach (t; tools)
                map[t.id] = isToolInstalled(t.verifyCommand);
        }, (string err) {
            installed = map;
            probed = true;
            uiRebuild();
        });
    }

    /// Look up the catalog entry and resolved host install method for preview modals.
    bool lookupInstallPreview(string toolId, out CliToolEntry entry, out CliToolInstallMethod method) @trusted
    {
        foreach (t; _catalog.tools)
        {
            if (t.id == toolId)
            {
                entry = t;
                method = resolveInstallMethod(t, _contextId, _preferImmutable);
                return true;
            }
        }
        return false;
    }

    /// Run install immediately (caller already presented an explicit confirmation modal).
    bool installConfirmed(string toolId) @trusted
    {
        foreach (t; _catalog.tools)
        {
            if (t.id == toolId)
            {
                runInstallTask(t, resolveInstallMethod(t, _contextId, _preferImmutable));
                return true;
            }
        }
        return false;
    }

    /// Trigger the interactive script install flow for a single tool ID.
    bool installById(string toolId) @trusted
    {
        foreach (t; _catalog.tools)
        {
            if (t.id == toolId)
            {
                install(t);
                return true;
            }
        }
        return false;
    }

    private void install(CliToolEntry tool)
    {
        auto method = resolveInstallMethod(tool, _contextId, _preferImmutable);
        if (method.command.length == 0)
        {
            uiMessage("Install " ~ tool.name, "No install method for this host context.");
            return;
        }
        if (!uiConfirm("Install " ~ tool.name, "Run this command?\n\n" ~ method.command
                ~ (method.auditNote.length ? "\n\n" ~ method.auditNote : "")))
            return;
        runInstallTask(tool, method);
    }

    private void runInstallTask(CliToolEntry tool, CliToolInstallMethod method)
    {
        if (method.command.length == 0)
        {
            uiMessage("Install " ~ tool.name, "No install method for this host context.");
            return;
        }
        busyTool = tool.id;
        InstallAuditResult r;
        const dataRoot = _dataRoot;
        runAsync("install-" ~ tool.id, () {
            r = runInteractiveInstall(dataRoot, tool.id, tool.name, method, tool.verifyCommand);
        }, (string err) {
            busyTool = null;
            if (err.length)
                uiMessage("Install " ~ tool.name, "Install failed: " ~ err);
            else
                uiMessage("Install " ~ tool.name, (r.success ? "Installed." : "Install did not succeed.")
                    ~ "\n\nAudit log: " ~ r.auditLogPath);
            probe();
            if (_onChange !is null)
                _onChange();
        });
    }

    private Widget card(CliToolEntry t)
    {
        const isInst = installed.get(t.id, false);
        Widget[] kids = [WideRow(Label(t.name, LabelStyle.headline), Spacer(),
            !probed ? Badge("Checking…", BadgeVariant.secondary)
                : isInst ? Badge("Installed", BadgeVariant.accent) : Badge("Not installed", BadgeVariant.outline))];
        if (t.description.length)
            kids ~= Muted(t.description, contentWidth() - 60);
        if (t.categories.length)
            kids ~= Label(t.categories.join(" \u2022 "), LabelStyle.tertiary);
        Act[] acts;
        if (probed && !isInst)
            acts ~= Act(busyTool == t.id ? "Installing…" : "Install", () @trusted { install(t); }, ButtonVariant.accent,
                busyTool.length > 0);
        if (t.docs.length)
            acts ~= Act("Docs", () @trusted { openUrlInBrowser(t.docs); });
        if (acts.length)
            kids ~= Actions(acts);
        return Card(kids);
    }

    Widget build() @trusted
    {
        string q = toLower(filter.value);
        string[] categories;
        foreach (t; _catalog.tools)
            foreach (c; t.categories)
                if (!categories.canFind(c))
                    categories ~= c;
        sort(categories);

        Widget[] kids = [Muted("Host context: " ~ contextLabel(_catalog, _contextId)), Field(&filter, "Filter tools…")];
        size_t shown;
        foreach (cat; categories)
        {
            CliToolEntry[] inCat;
            foreach (t; _catalog.tools)
            {
                if (!t.categories.canFind(cat))
                    continue;
                if (q.length > 0 && !toLower(t.name).canFind(q) && !toLower(t.id).canFind(q)
                    && !toLower(t.description).canFind(q) && !toLower(cat).canFind(q))
                    continue;
                inCat ~= t;
            }
            if (!inCat.length)
                continue;
            kids ~= Label(cat ~ " (" ~ to!string(inCat.length) ~ ")", LabelStyle.title3);
            Widget[] cards;
            foreach (t; inCat)
                cards ~= card(t);
            shown += inCat.length;
            kids ~= LongCol(cards, 8);
        }
        if (!shown)
            kids ~= Muted("No tools match the filter.");
        return LongCol(kids, 10);
    }
}
