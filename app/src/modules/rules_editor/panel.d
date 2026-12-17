/// Rules editor: source on the left, installed templates on the right.
module modules.rules_editor.panel;

import dui;
import ui.kit;
import ui.context;
import std.algorithm : canFind, sort;
import std.conv : to;
import std.file : exists;

import modules.extensions_catalog.catalog;
import modules.infra.ui : openUrlInBrowser;
import modules.repo_tools.hallmark_toolbar : showEditorSelectorDialog;
import modules.rules_editor.highlight;
import modules.rules_editor.layers;
import modules.rules_editor.manager_launch;

class RulesEditorPanel
{
    ExtensionEntry[] _installed;
    string _catalogPath;
    string _codeRoot;
    size_t _selected = size_t.max;
    string _source;
    string _sourcePath;
    string _status;
    bool _layersMode;
    string _repoPath;
    RuleLayer[] _layers;
    bool _catalogLoading;
    bool _layersLoading;
    size_t _layerIndex;
    bool[string] _openBranches;
    string _layerStatus;

    this(string catalogPath, string codeRoot)
    {
        _catalogPath = catalogPath;
        _codeRoot = codeRoot;
        reloadAsync();
    }

    void reloadAsync()
    {
        if (_catalogLoading)
            return;
        _catalogLoading = true;
        ExtensionEntry[] entries;
        size_t selIdx;
        string src;
        string srcPath;
        const catPath = _catalogPath;
        const root = _codeRoot;
        runAsync("rules-reload", () {
            entries = loadOrSeed(catPath);
            if (entries.length)
            {
                selIdx = 0;
                auto e = entries[0];
                srcPath = e.install.pointer;
                src = readLocalTemplate(root, e);
                if (src.length == 0)
                {
                    src = "The catalog stores a link, not a copy of this template.\n\n"
                        ~ e.install.pointer ~ "\n\n"
                        ~ "Open the template file to read it on GitHub. "
                        ~ "If the agent-rules clone is in your code hive, this window shows that file.";
                    srcPath = "";
                }
            }
            else
            {
                selIdx = size_t.max;
                src = "No templates yet. Install more templates to add a link.";
                srcPath = "";
            }
        }, (string err) {
            _catalogLoading = false;
            if (err.length)
                return;
            _installed = entries;
            _selected = selIdx;
            _source = src;
            _sourcePath = srcPath;
        });
    }

    void reload()
    {
        _installed = loadOrSeed(_catalogPath);
        if (_installed.length)
            showIndex(0);
        else
        {
            _selected = size_t.max;
            _source = "No templates yet. Install more templates to add a link.";
            _sourcePath = "";
        }
    }

    void showIndex(size_t idx)
    {
        if (idx >= _installed.length)
            return;
        _selected = idx;
        auto e = _installed[idx];
        _sourcePath = e.install.pointer;
        string body = readLocalTemplate(_codeRoot, e);
        if (body.length == 0)
        {
            body = "The catalog stores a link, not a copy of this template.\n\n"
                ~ e.install.pointer ~ "\n\n"
                ~ "Open the template file to read it on GitHub. "
                ~ "If the agent-rules clone is in your code hive, this window shows that file.";
            _sourcePath = "";
        }
        _source = body;
    }

    void setRepo(string repoPath)
    {
        if (repoPath == _repoPath && (_layers.length || _layersLoading))
            return;
        _repoPath = repoPath;
        reloadLayersAsync();
    }

    void reloadLayersAsync()
    {
        if (_layersLoading)
            return;
        _layersLoading = true;
        RuleLayer[] nextLayers;
        const root = _codeRoot;
        const repo = _repoPath;
        runAsync("rules-layers", () {
            nextLayers = resolveRuleLayers(root, repo);
        }, (string err) {
            _layersLoading = false;
            if (err.length)
                return;
            _layers = nextLayers;
            if (_layerIndex >= _layers.length)
                _layerIndex = 0;
            _openBranches = null;
        });
    }

    private ClickHandler makeTemplateRowClick(size_t idx) @trusted
    {
        return () @trusted { showIndex(idx); uiRebuild(); };
    }

    Widget build() @trusted
    {
        auto modes = Chips(["Templates", "Layers"], _layersMode ? 1 : 0, (size_t i) @trusted {
            _layersMode = i == 1;
            uiRebuild();
        });
        auto topBar = Row(modes, Btn("Open Agent Rules Manager", () @trusted {
            if (!openAgentRulesManager())
            {
                _status = "Agent Rules Manager is not installed yet.";
                uiRebuild();
            }
        })).spacing(12);
        auto body = _layersMode ? buildLayers() : buildTemplates();
        return Col(topBar, body).spacing(12);
    }

    Widget buildTemplates() @trusted
    {
        const wide = contentWidth() >= 900;
        auto editor = Col(PageHeader("Rules editor",
            "Templates on this computer are links to files in their repositories. Select one to read the source."),
            HighlightedSource(_source, _sourcePath, 600),
            Row(Btn("Open the template file", () @trusted {
                if (_selected < _installed.length)
                    openUrlInBrowser(_installed[_selected].install.pointer);
            }))).spacing(10);

        Widget[] side = [Label("Templates on this computer", LabelStyle.headline)];
        foreach (i, e; _installed)
            side ~= TextRow(e.name, _selected == i, makeTemplateRowClick(i));
        if (_selected < _installed.length)
        {
            auto e = _installed[_selected];
            side ~= Muted(e.description, wide ? 280 : contentWidth() - 40);
            side ~= Muted("Link: " ~ e.install.pointer, wide ? 280 : contentWidth() - 40);
        }
        if (_status.length)
            side ~= Muted(_status, wide ? 280 : contentWidth() - 40);
        side ~= PrimaryBtn("Install more templates", () @trusted {
            openUrlInBrowser(onlineStoreUrl);
            _status = "Opened the extensions store in your browser. Rules templates are one section of that store.";
            uiRebuild();
        });
        auto sideCard = Card(side);
        if (wide)
            return HStack(VStack(editor).flexGrow(1).alignItems(AlignItems.Stretch),
                VStack(sideCard).width(320).alignItems(AlignItems.Stretch))
                .spacing(16).alignItems(AlignItems.Start).width(Length.percent(100));
        return Col(editor, sideCard);
    }

    Widget buildLayers() @trusted
    {
        if (!_layers.length)
        {
            reloadLayersAsync();
            return Muted("Resolving rule layers…");
        }
        const wide = contentWidth() >= 900;
        string repoLine = _repoPath.length ? _repoPath : "No repository selected. The stack rows that need one stay empty.";
        RuleLayer layer;
        if (_layerIndex < _layers.length)
            layer = _layers[_layerIndex];
        string shownPath = layer.path;
        bool showingFile = layer.present && shownPath.length && existsFile(shownPath);
        string body = showingFile ? readTextFile(shownPath) : layer.detail;
        auto editor = Col(PageHeader("Rule layers",
            "Three rows are the stack, in the order they are applied. Org wins over Portable. Project only adds. The other rows are not ranks above that stack."),
            Muted(repoLine),
            Label(layer.title ~ " — " ~ layer.place, LabelStyle.headline),
            Muted(layer.detail),
            shownPath.length ? Muted(shownPath) : Muted("No file for this row."),
            HighlightedSource(body, showingFile ? shownPath : "", 400),
            Row(Btn("Edit in your editor", () @trusted {
                if (_layerIndex >= _layers.length)
                    return;
                auto current = _layers[_layerIndex];
                if (!current.present && current.canCreate)
                {
                    _layerStatus = createLayerFile(current);
                    _layers = resolveRuleLayers(_codeRoot, _repoPath);
                    if (_layerIndex < _layers.length && _layers[_layerIndex].present)
                        showEditorSelectorDialog(_layers[_layerIndex].path);
                    uiRebuild();
                    return;
                }
                if (!current.present)
                {
                    _layerStatus = "This row has no file to open.";
                    uiRebuild();
                    return;
                }
                showEditorSelectorDialog(current.path);
            }), Btn("Reload", () @trusted {
                _layerStatus = "Reloading…";
                reloadLayersAsync();
                uiRebuild();
            }))).spacing(10);

        Widget[] side = [Label("Order applied", LabelStyle.headline),
            Muted("A caret opens the pages that file refers to. Choosing one opens it in an editor.")];
        foreach (i, row; _layers)
        {
            const idx = i;
            auto id = row.id;
            string mark = row.present ? "" : " (no file)";
            bool hasPages = row.pages.length > 0;
            bool open = hasPages && branchOpen(id);
            side ~= branchRow(row.title ~ mark, _layerIndex == i, hasPages, open,
                selectLayer(idx), toggleBranch(id), false);
            if (open)
                appendPages(side, id, row.pages, 1);
        }
        if (_layerStatus.length)
            side ~= Muted(_layerStatus, wide ? 280 : contentWidth() - 40);
        auto sideCard = Card(side);
        if (wide)
            return HStack(VStack(editor).flexGrow(1).alignItems(AlignItems.Stretch),
                VStack(sideCard).width(320).alignItems(AlignItems.Stretch))
                .spacing(16).alignItems(AlignItems.Start).width(Length.percent(100));
        return Col(editor, sideCard);
    }

    void appendPages(ref Widget[] side, string layerId, RulePage[] pages, int depth)
    {
        foreach (page; pages)
        {
            auto path = page.path;
            auto key = layerId ~ "\n" ~ path;
            bool hasPages = page.children.length > 0;
            bool open = hasPages && branchOpen(key);
            side ~= nest(depth, branchRow(page.label, false, hasPages, open,
                openEditor(path), toggleBranch(key), true));
            if (open)
                appendPages(side, layerId, page.children, depth + 1);
        }
    }

    bool branchOpen(string key)
    {
        return key in _openBranches && _openBranches[key];
    }

    ClickHandler toggleBranch(string key)
    {
        return () @trusted {
            _openBranches[key] = !branchOpen(key);
            uiRebuild();
        };
    }

    ClickHandler selectLayer(size_t idx)
    {
        return () @trusted {
            _layerIndex = idx;
            _layerStatus = "";
            uiRebuild();
        };
    }

    ClickHandler openEditor(string path)
    {
        return () @trusted { showEditorSelectorDialog(path); };
    }

    Widget branchRow(string label, bool selected, bool hasChildren, bool open,
        ClickHandler onActivate, ClickHandler onToggle, bool reserveCaret)
    {
        Widget[] bits;
        if (hasChildren)
            bits ~= IconButton(open ? "▾" : "▸", onToggle);
        else if (reserveCaret)
            bits ~= Container().width(28).height(28);
        bits ~= TextRow(label, selected, onActivate).flexGrow(1);
        return HStack(bits).spacing(4).alignItems(AlignItems.Center).width(Length.percent(100));
    }

    Widget nest(int depth, Widget row)
    {
        if (depth <= 0)
            return row;
        return HStack(Container().width(14f * depth), row.flexGrow(1))
            .spacing(0).alignItems(AlignItems.Center).width(Length.percent(100));
    }
}

bool existsFile(string path)
{
    import std.file : exists, isFile;
    return path.length > 0 && exists(path) && isFile(path);
}

string readTextFile(string path)
{
    import std.file : readText;
    try
        return readText(path);
    catch (Exception)
        return "";
}

class ExtensionsStorePanel
{
    State!string _search;
    size_t _kindIndex;
    string[] _kinds;
    ExtensionEntry[] _shown;
    size_t _selected = size_t.max;
    string _catalogPath;
    string _status;

    this(string catalogPath)
    {
        _catalogPath = catalogPath;
        _kinds = ["all", "rules-template"];
        foreach (e; publishedCatalog())
            if (!_kinds.canFind(e.type))
                _kinds ~= e.type;
        _kindIndex = 1; // rules-template (the old default filter)
        refresh();
    }

    void refresh()
    {
        string kind = _kindIndex < _kinds.length ? _kinds[_kindIndex] : "all";
        _shown = filterEntries(publishedCatalog(), kind, _search.value);
        if (_selected >= _shown.length)
            _selected = size_t.max;
    }

    private ClickHandler makeShownClick(size_t idx) @trusted
    {
        return () @trusted { _selected = idx; uiRebuild(); };
    }

    Widget build() @trusted
    {
        refresh();
        Widget[] kids = [PageHeader("Extensions store",
            "Browse extensions. Rules templates are one kind. Install saves a link on this computer. The template text stays in its repository."),
            Field(&_search, "Search extensions…"),
            Chips(cast(const(char)[][]) _kinds, _kindIndex, (size_t i) @trusted { _kindIndex = i; _selected = size_t.max; uiRebuild(); })];
        Widget[] rows;
        foreach (i, e; _shown)
        {
            rows ~= ClickRow(HStack(Label(e.name, LabelStyle.headline), Badge(e.type, BadgeVariant.outline))
                .spacing(8).alignItems(AlignItems.Center), _selected == i, makeShownClick(i));
        }
        kids ~= rows.length ? LongCol(rows, 2) : Muted("No extensions match that search.");
        if (_selected < _shown.length && _shown[_selected].description.length)
            kids ~= Card(Label(_shown[_selected].name, LabelStyle.title3), Muted(_shown[_selected].description));
        kids ~= Muted(_status.length ? _status : to!string(_shown.length) ~ " shown. Install saves the link only.");
        kids ~= Actions(Act("Install template", () @trusted {
            if (_selected >= _shown.length)
            {
                _status = "Select a template first.";
                uiRebuild();
                return;
            }
            string msg;
            installPointer(_catalogPath, _shown[_selected], msg);
            _status = msg;
            uiRebuild();
        }, ButtonVariant.accent), Act("Open the store in your browser", () @trusted { openUrlInBrowser(onlineStoreUrl); }));
        return Col(kids).spacing(10);
    }
}
