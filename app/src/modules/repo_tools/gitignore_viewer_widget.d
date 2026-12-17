/// Gitignore viewer: editor, technology list, and template comparison.
module modules.repo_tools.gitignore_viewer_widget;

import dui;
import ui.kit;
import ui.context;
import ui.modal;
import std.algorithm : canFind, map;
import std.array : array;
import std.conv : to;
import std.file : exists, readText, write;
import std.path : buildPath;
import std.string : splitLines, strip, toLower;

import modules.repo_tools.gitignore_model;
import modules.repo_tools.devcentr_sdl;
import modules.repo_tools.gitignore_template_sources;
import modules.template_installer.installer;

private immutable string[] sourceLabels = ["DevCentr", "GitHub", "Local"];

/// Editor page for a repository's .gitignore with tech detection and template diffing.
final class GitignoreViewerModal : Modal
{
    string repoRoot;
    string gitignorePath;
    TemplateInstaller installer;
    State!string content;
    string savedContent;
    int selectedTech = -1;
    size_t source;
    string templateText; /// cached template for selected tech + source
    string templateKey;
    bool templateLoading;

    this(string repoRoot, TemplateInstaller installer)
    {
        super("Gitignore — " ~ repoRoot);
        this.repoRoot = repoRoot;
        this.installer = installer;
        gitignorePath = buildPath(repoRoot, ".gitignore");
        string text = "# .gitignore\n";
        try
            if (exists(gitignorePath))
                text = readText(gitignorePath);
        catch (Exception)
        {
        }
        content = text;
        savedContent = text;
    }

    override Widget[] actions() @trusted
    {
        return [PrimaryBtn("Save", () @trusted { save(); }, content.value == savedContent)];
    }

    void save()
    {
        try
        {
            write(gitignorePath, content.value);
            savedContent = content.value;
        }
        catch (Exception e)
            uiMessage("Save failed", e.msg);
        uiRebuild();
    }

    private void loadTemplate(string techName)
    {
        const key = techName ~ "|" ~ to!string(source);
        if (key == templateKey)
            return;
        templateKey = key;
        templateText = "";
        templateLoading = true;
        const src = source;
        string result;
        auto inst = installer;
        runAsync("gitignore-template", () {
            if (src == 0)
            {
                auto ecoPath = buildPath(inst.cachePath, "repo", "workspaces", toLower(techName), ".gitignore");
                if (exists(ecoPath))
                    result = readText(ecoPath);
            }
            else if (src == 1)
            {
                if (!inst.ensureGitHubGitIgnoreCache())
                    return;
                foreach (t; listFromGitHub(inst.githubGitIgnorePath))
                    if (toLower(t.name) == toLower(techName))
                    {
                        result = readTemplateContent(t.path);
                        break;
                    }
            }
        }, (string err) {
            if (templateKey == key)
            {
                templateText = result;
                templateLoading = false;
            }
        });
    }

    private ClickHandler makeTechClick(int ii) @trusted
    {
        return () @trusted { selectedTech = ii; uiRebuild(); };
    }

    override Widget build() @trusted
    {
        auto techs = parseTechnologies(content.value);
        if (selectedTech >= cast(int) techs.length)
            selectedTech = -1;

        Widget[] right = [Label("Technologies", LabelStyle.headline)];
        if (!techs.length)
            right ~= Muted("No technologies recognized yet.");
        foreach (i, t; techs)
        {
            const ii = cast(int) i;
            right ~= TextRow(t.name ~ " (" ~ to!string(t.lineIndices.length) ~ ")", ii == selectedTech,
                makeTechClick(ii));
        }
        right ~= Label("Template comparison", LabelStyle.headline);
        right ~= Chips(cast(const(char)[][]) sourceLabels, source, (size_t i) @trusted {
            source = i;
            uiRebuild();
        });
        if (selectedTech < 0)
            right ~= Muted("Select a technology above or choose a template source.");
        else if (source == 2)
            right ~= Muted("Local templates: pick a folder of .gitignore files (not configured).");
        else
        {
            const techName = techs[selectedTech].name;
            loadTemplate(techName);
            if (templateLoading)
                right ~= Muted(source == 1 ? "Fetching github/gitignore…" : "Loading template…");
            else if (!templateText.length)
                right ~= Muted("No " ~ sourceLabels[source] ~ " template for " ~ techName ~ ".");
            else
                right ~= comparison();
            Widget[] lines;
            auto all = content.value.splitLines();
            foreach (li; techs[selectedTech].lineIndices)
                if (li < all.length)
                    lines ~= Label(to!string(li + 1) ~ ": " ~ all[li], LabelStyle.caption);
            right ~= Label("Lines for " ~ techName, LabelStyle.headline);
            right ~= LongCol(lines, 2);
        }

        auto editor = VStack(MultiField(&content, 460)).flexGrow(1).alignItems(AlignItems.Stretch);
        auto side = VStack(right).spacing(6).width(300).alignItems(AlignItems.Stretch);
        if (contentWidth() >= 820)
            return HStack(editor, side).spacing(16).alignItems(AlignItems.Start).width(Length.percent(100));
        return Col(MultiField(&content, 360), Col(right));
    }

    private Widget comparison()
    {
        auto projectLines = content.value.splitLines().map!(l => l.strip()).array;
        auto suppressions = loadGitignoreSuppressions(repoRoot);
        Widget[] rows;
        foreach (line; templateText.splitLines())
        {
            auto stripped = line.strip();
            if (!stripped.length)
                continue;
            const inProject = projectLines.canFind(stripped);
            const suppressed = suppressions.canFind(stripped);
            const lineCopy = stripped.idup;
            if (!inProject && !suppressed)
                rows ~= HStack(Label(stripped).flexGrow(1), Badge("missing", BadgeVariant.destructive),
                    Btn("Suppress", () @trusted {
                        addGitignoreSuppression(repoRoot, lineCopy);
                        uiRebuild();
                    }, ButtonVariant.plain)).spacing(6).alignItems(AlignItems.Center).width(Length.percent(100));
            else
                rows ~= Label(stripped, suppressed && !inProject ? LabelStyle.tertiary : LabelStyle.body);
        }
        return ScrollBox("gitignore-tmpl", 220, LongCol(rows, 2));
    }
}

/// Open the gitignore viewer page for `repoRoot`.
void showGitignoreViewer(string repoRoot, TemplateInstaller installer)
{
    pushModal(new GitignoreViewerModal(repoRoot, installer));
}
