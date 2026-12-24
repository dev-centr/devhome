module modules.repo_tools.hallmark_toolbar;

import dui;
import ui.kit;
import ui.context;
import ui.modal;
import std.file : exists, dirEntries, SpanMode;
import std.format : format;
import std.path : baseName, buildPath;
import std.string : endsWith;

import modules.infra.os_open : openPath;
import modules.repo_tools.editor_detector;
import modules.repo_tools.readme_i18n : detectSystemLocale, discoverReadmes, resolveReadmeIndex;
import modules.repo_tools.readme_viewer_modal : showReadmeViewer;
import modules.repo_tools.repo_init;
import modules.repo_tools.gitignore_viewer_widget : showGitignoreViewer;
import modules.template_installer.installer;
import modules.repo_tools.registry;

/// Segmented "compound button": a label plus targeted actions (View / Edit / Open With).
Widget CompoundButton(const(char)[] label, ClickHandler onView, ClickHandler onEdit, ClickHandler onOpenWith) @trusted
{
    Widget[] parts = [Label(label, LabelStyle.headline)];
    if (onView !is null)
        parts ~= Btn("View", onView, ButtonVariant.plain);
    if (onEdit !is null)
        parts ~= Btn("Edit", onEdit, ButtonVariant.plain);
    if (onOpenWith !is null)
        parts ~= Btn("Open With", onOpenWith, ButtonVariant.plain);
    return hintSurface(HStack(parts).spacing(2).alignItems(AlignItems.Center).padding(4), SurfaceRole.muted, true, 6);
}

/// Discovers all VS Code multi-root workspace files in the repo.
string[] findWorkspaceFiles(string repoPath)
{
    string[] wksps;
    try
        foreach (entry; dirEntries(repoPath, SpanMode.shallow))
            if (entry.name.endsWith(".code-workspace"))
                wksps ~= entry.name;
    catch (Exception)
    {
    }
    return wksps;
}

/// Pick a detected VS Code fork (or UniConfig) to open `targetPath`.
private final class EditorSelectorModal : Modal
{
    string targetPath;
    EditorProfile[] editors;
    bool uniConfig;
    bool loaded;

    this(string targetPath)
    {
        super("Open With");
        this.targetPath = targetPath;
        EditorProfile[] found;
        bool uc;
        runAsync("detect-editors", () {
            import modules.uniconfig.launch : uniConfigOnPath;

            found = detectInstalledEditors();
            uc = uniConfigOnPath();
        }, (string err) {
            editors = found;
            uniConfig = uc;
            loaded = true;
        });
    }

    private ClickHandler makeEditorRow(EditorProfile e) @trusted
    {
        return () @trusted {
            openPathWithEditor(e, targetPath);
            closeModal(this);
        };
    }

    override Widget build() @trusted
    {
        Widget[] k = [Muted(targetPath)];
        if (!loaded)
            k ~= Muted("Detecting editors on PATH…");
        else if (!editors.length && !uniConfig)
            k ~= Alert("No editors found", "No known editors detected on PATH.", AlertVariant.warning);
        foreach (ed; editors)
            k ~= TextRow(ed.name, false, makeEditorRow(ed));
        if (uniConfig)
            k ~= TextRow("UniConfig Config Panel", false, () @trusted {
                import modules.uniconfig.launch : openWithUniConfig;

                openWithUniConfig(targetPath);
                closeModal(this);
            });
        k ~= TextRow("System default application", false, () @trusted {
            openPath(targetPath);
            closeModal(this);
        }, LabelStyle.secondary);
        return LongCol(k, 4);
    }
}

void showEditorSelectorDialog(string targetPath)
{
    pushModal(new EditorSelectorModal(targetPath));
}

private string firstExisting(string[] paths...)
{
    foreach (p; paths)
        if (exists(p))
            return p;
    return null;
}

private ClickHandler makeWorkspaceRowClick(string w) @trusted
{
    return () @trusted { closeModal(); showEditorSelectorDialog(w); };
}

/// Builds the hallmark strip for a repository: README / .gitignore / CHANGELOG
/// compound buttons plus the workspace & editor-integration block.
Widget createRepoToolbar(string repoPath, TemplateInstaller installer, RepoToolsRegistry repoTools) @trusted
{
    Widget[] hallmarks;
    auto readmes = discoverReadmes(repoPath);
    if (!readmes.empty)
    {
        const resolvedIdx = resolveReadmeIndex(readmes, [detectSystemLocale()]);
        const readmePath = readmes.variants[resolvedIdx].fullPath;
        const readmeLabel = readmes.variants.length > 1
            ? format("Readme (%s)", readmes.variants.length)
            : "Readme";
        hallmarks ~= CompoundButton(readmeLabel, () @trusted { showReadmeViewer(repoPath); }, null,
            () @trusted { showEditorSelectorDialog(readmePath); });
    }
    const gitignore = buildPath(repoPath, ".gitignore");
    if (exists(gitignore))
        hallmarks ~= CompoundButton("Gitignore", () @trusted { showGitignoreViewer(repoPath, installer); },
            () @trusted { showGitignoreViewer(repoPath, installer); }, () @trusted { showEditorSelectorDialog(gitignore); });
    if (auto changelog = firstExisting(buildPath(repoPath, "CHANGELOG.adoc"), buildPath(repoPath, "changelog.adoc"),
            buildPath(repoPath, "docs", "modules", "ROOT", "pages", "changelog.adoc"), buildPath(repoPath, "CHANGELOG.md")))
        hallmarks ~= CompoundButton("Changelog", () @trusted { openPath(changelog); }, null,
            () @trusted { showEditorSelectorDialog(changelog); });

    auto workspaces = findWorkspaceFiles(repoPath);
    Act[] acts;
    if (workspaces.length == 1)
        acts ~= Act("Launch Workspace", () @trusted { showEditorSelectorDialog(workspaces[0]); }, ButtonVariant.accent);
    else if (workspaces.length > 1)
        acts ~= Act("Launch Workspace…", () @trusted {
            pushModal(new FnModal("Choose a workspace", () @trusted {
                Widget[] rows;
                foreach (ws; workspaces)
                    rows ~= TextRow(baseName(ws), false, makeWorkspaceRowClick(ws));
                return LongCol(rows, 4);
            }));
        }, ButtonVariant.accent);
    else
        acts ~= Act("No Workspace", null, ButtonVariant.secondary, true);
    acts ~= Act("Init/Import", () @trusted { showRepoInitDialog(repoPath, installer); });
    acts ~= Act("Sync Profile", () @trusted {
        uiMessage("Sync Provider", "Overwrite repo workspace logic by checking remote templates repo or PR changes back if you have write access up-stream.");
    });
    acts ~= Act("Install in-place PATH", () @trusted {
        import modules.content_create.installer_create : runInPlacePath;

        runInPlacePath(repoPath);
    });
    acts ~= Act("New Installer", () @trusted {
        import modules.content_create.installer_create : showNewInstallerDialog;

        showNewInstallerDialog(repoPath);
    });
    acts ~= Act("Open Full Repo", () @trusted { showEditorSelectorDialog(repoPath); });

    Widget[] k;
    if (hallmarks.length)
    {
        const(char)[][] labels;
        foreach (h; hallmarks)
            labels ~= "Gitignore  View  Edit  Open With";
        k ~= ButtonWrap(hallmarks, labels);
    }
    k ~= Muted(workspaces.length
        ? "Workspaces detected. A workspace organizes IDE-specific settings isolated from global config."
        : "No workspace detected. IDE configs and root-scoping will default to .vscode/ layout or standard git root.");
    k ~= Actions(acts);
    return Card(Col(k).spacing(8));
}
