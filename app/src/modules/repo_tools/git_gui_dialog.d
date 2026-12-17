module modules.repo_tools.git_gui_dialog;

import dui;
import ui.kit;
import ui.context;
import ui.modal;
import modules.repo_tools.git_viewers;
import modules.repo_tools.registry;
import modules.infra.ui : openUrlInBrowser;
import std.conv : to;
import std.process : spawnProcess, Config;
import std.path : baseName;

private final class GitGuiModal : Modal
{
    string repoRoot;
    RepoToolsRegistry repoTools;
    GitViewer[] viewers;
    bool loaded;

    this(string repoRoot, RepoToolsRegistry repoTools)
    {
        super("Open Git Viewer");
        this.repoRoot = repoRoot;
        this.repoTools = repoTools;
        GitViewer[] found;
        runAsync("git-viewers", () { found = detectInstalledViewers(); }, (string err) {
            viewers = found;
            loaded = true;
        });
    }

    private void open(GitViewer viewer)
    {
        if (viewer.kind == GitViewerType.builtin)
        {
            import modules.repo_tools.git_viewer_widget : showGitViewer;

            closeModal(this);
            showGitViewer(repoRoot);
            return;
        }
        try
        {
            auto pid = spawnProcess([viewer.executable, repoRoot], null, Config.suppressConsole | Config.detached);
            import std.datetime : Clock;

            ToolInstance inst;
            inst.id = viewer.id ~ "-" ~ to!string(pid.processID);
            inst.repoRoot = repoRoot;
            inst.kind = ToolKind.externalApp;
            inst.label = viewer.label;
            inst.icon = viewer.id;
            inst.pid = pid.processID;
            inst.executable = viewer.executable;
            inst.startedAt = Clock.currTime;
            inst.lastSeenAliveAt = Clock.currTime;
            repoTools.registerOrUpdateInstance(inst);
            closeModal(this);
        }
        catch (Exception e)
            uiMessage("Error", "Failed to launch " ~ viewer.label ~ ": " ~ e.msg);
    }

    private ClickHandler makeOpenViewer(GitViewer v) @trusted
    {
        return () @trusted { open(v); };
    }

    override Widget build() @trusted
    {
        Widget[] k = [Label("Choose a Git Viewer", LabelStyle.title3), Muted("Repo: " ~ baseName(repoRoot))];
        if (!loaded)
            k ~= Muted("Detecting installed Git GUIs…");
        foreach (viewer; viewers)
        {
            auto v = viewer;
            k ~= Card(HStack(Label("⚙", LabelStyle.title3).width(32), Label(v.label).flexGrow(1),
                v.kind == GitViewerType.builtin ? Badge("built-in", BadgeVariant.accent) : Badge("external", BadgeVariant.secondary),
                PrimaryBtn("Open", makeOpenViewer(v)))
                .spacing(8).alignItems(AlignItems.Center).width(Length.percent(100)));
        }
        k ~= Row(LinkBtn("Browse more Git GUIs →", () @trusted {
            openUrlInBrowser("https://docs.devcentr.org/general-knowledge/latest/reference/git-guis.html");
        }));
        return LongCol(k, 8);
    }
}

/// Let the user pick from installed Git GUIs. The chosen external viewer is launched
/// and registered with the RepoToolsRegistry for the given repo.
void showGitGuiSelectorDialog(string repoRoot, RepoToolsRegistry repoTools)
{
    pushModal(new GitGuiModal(repoRoot, repoTools));
}
