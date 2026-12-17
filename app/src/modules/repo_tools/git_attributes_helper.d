module modules.repo_tools.git_attributes_helper;

import dui;
import ui.kit;
import ui.context;
import ui.modal;
import std.file;
import std.path;
import std.process : environment;
import modules.infra.os_open : openPath;

/// Potential .gitattributes locations in Git precedence order (highest first).
string[] gitAttributesLocations(string repoRoot)
{
    string[] locations;
    locations ~= buildPath(repoRoot, ".gitattributes");
    auto parentRepo = dirName(repoRoot);
    if (exists(buildPath(parentRepo, ".gitattributes")))
        locations ~= buildPath(parentRepo, ".gitattributes");
    locations ~= buildPath(repoRoot, ".git", "info", "attributes");
    string userConfig;
    version (Windows)
    {
        userConfig = buildPath(environment.get("USERPROFILE"), ".config", "git", "attributes");
        if (!exists(userConfig))
            userConfig = buildPath(environment.get("USERPROFILE"), ".gitattributes"); // legacy/alternative
    }
    else
        userConfig = buildPath(environment.get("HOME"), ".config", "git", "attributes");
    locations ~= userConfig;
    version (Windows)
        locations ~= "C:\\Program Files\\Git\\etc\\gitattributes";
    else
        locations ~= "/etc/gitattributes";
    return locations;
}

private ClickHandler makeAttrEditClick(string p) @trusted
{
    return () @trusted { openPath(p); };
}

private ClickHandler makeAttrCreateClick(string p) @trusted
{
    return () @trusted {
        try
        {
            auto dir = dirName(p);
            if (!exists(dir))
                mkdirRecurse(dir);
            std.file.write(p, "# .gitattributes\n");
        }
        catch (Exception e)
            uiMessage("Create failed", e.msg);
        uiRebuild();
    };
}

/// Show a page listing all potential .gitattributes locations according to Git precedence.
void showGitAttributesLocationsDialog(string repoRoot)
{
    pushModal(new FnModal(".gitattributes Locations", () @trusted {
        Widget[] k = [Label("Attribute file precedence (highest to lowest)", LabelStyle.headline)];
        foreach (path; gitAttributesLocations(repoRoot))
        {
            const p = path;
            const there = exists(p);
            Widget action = there
                ? Btn("Edit", makeAttrEditClick(p))
                : Btn("Create", makeAttrCreateClick(p));
            k ~= Card(HStack(Label(p, there ? LabelStyle.body : LabelStyle.secondary).flexGrow(1),
                there ? Badge("exists", BadgeVariant.secondary) : Badge("missing", BadgeVariant.outline), action)
                .spacing(8).alignItems(AlignItems.Center).width(Length.percent(100)));
        }
        k ~= Muted("Attributes in the same directory as the file have the highest priority.");
        return LongCol(k, 8);
    }));
}
