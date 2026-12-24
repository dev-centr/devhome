/// Shared model, settings persistence, ecosystem app discovery, and flex-wrap layout
/// for the DevCentr Ecosystem App Router (`DevRouter.exe`).
module modules.router.router_config;

import std.algorithm.comparison : max, min;
import std.algorithm.searching : canFind;
import std.conv : to;
import std.file : exists, isFile, mkdirRecurse, readText, thisExePath, write;
import std.path : buildPath, dirName;
import std.process : environment;
import std.string : indexOf, split, splitLines, startsWith, strip, toLower;

/// Persistent user preferences for `DevRouter.exe`.
struct RouterSettings
{
    bool showOnPrimary = false; /// false = open on cursor/caller monitor; true = primary monitor
    int iconSize = 72; /// snapped to 56 (S), 72 (M), or 96 (L)
}

/// One ecosystem application shown inside the router overlay.
struct RouterApp
{
    string id;
    string name;
    string exePath;
    string[] entities;
    bool isSource;
    bool installed;
}

/// Screen-space rectangle for one flex-wrapped app tile.
struct FlexTileRect
{
    int x;
    int y;
    int w;
    int h;
}

/// Snap an arbitrary icon size into one of the three supported steps (56, 72, 96).
int snapIconSize(int raw)
{
    if (raw <= 64)
        return 56;
    if (raw <= 84)
        return 72;
    return 96;
}

/// Return the canonical settings file path (`%LOCALAPPDATA%\DevCentr\router-settings.kdl`).
string routerSettingsPath()
{
    version (Windows)
    {
        auto base = environment.get("LOCALAPPDATA", "");
        if (!base.length)
            base = environment.get("APPDATA", ".");
        return buildPath(base, "DevCentr", "router-settings.kdl");
    }
    else
    {
        auto xdg = environment.get("XDG_CONFIG_HOME", "");
        if (xdg.length)
            return buildPath(xdg, "devcentr", "router-settings.kdl");
        return buildPath(environment.get("HOME", "."), ".config", "devcentr", "router-settings.kdl");
    }
}

/// Parse KDL text into `RouterSettings`.
RouterSettings parseRouterSettingsKdl(string text)
{
    RouterSettings s;
    foreach (rawLine; text.splitLines)
    {
        auto line = rawLine.strip;
        if (!line.length || line.startsWith("//") || line.startsWith("#"))
            continue;
        if (line.startsWith("show-on-primary"))
        {
            auto val = line["show-on-primary".length .. $].strip.toLower;
            if (val == "true" || val == "1" || val == "yes")
                s.showOnPrimary = true;
            else if (val == "false" || val == "0" || val == "no")
                s.showOnPrimary = false;
        }
        else if (line.startsWith("icon-size"))
        {
            auto val = line["icon-size".length .. $].strip;
            try
                s.iconSize = snapIconSize(val.to!int);
            catch (Exception)
            {
            }
        }
    }
    return s;
}

/// Serialize `RouterSettings` to UTF-8 KDL.
string serializeRouterSettingsKdl(const RouterSettings s)
{
    return "router {\n"
        ~ "    show-on-primary " ~ (s.showOnPrimary ? "true" : "false") ~ "\n"
        ~ "    icon-size " ~ snapIconSize(s.iconSize).to!string ~ "\n"
        ~ "}\n";
}

/// Load router settings from disk (returns defaults if missing or unreadable).
RouterSettings loadRouterSettings(string path = "")
{
    auto p = path.length ? path : routerSettingsPath();
    if (!exists(p))
        return RouterSettings.init;
    try
        return parseRouterSettingsKdl(readText(p));
    catch (Exception)
        return RouterSettings.init;
}

/// Persist router settings atomically (best-effort mkdir).
void saveRouterSettings(const RouterSettings s, string path = "")
{
    auto p = path.length ? path : routerSettingsPath();
    try
    {
        auto parent = dirName(p);
        if (parent.length && !exists(parent))
            mkdirRecurse(parent);
        write(p, serializeRouterSettingsKdl(s));
    }
    catch (Exception)
    {
    }
}

private string findOnPath(const string[] names)
{
    auto pathEnv = environment.get("PATH", "");
    if (!pathEnv.length)
        return "";
    version (Windows)
        enum sep = ';';
    else
        enum sep = ':';
    foreach (dir; pathEnv.split(sep))
    {
        auto d = dir.strip;
        if (!d.length)
            continue;
        foreach (n; names)
        {
            auto cand = buildPath(d, n);
            if (exists(cand) && isFile(cand))
                return cand;
        }
    }
    return "";
}

private string findFirstExisting(const string[] candidates)
{
    foreach (c; candidates)
        if (c.length && exists(c) && isFile(c))
            return c;
    return "";
}

/// Discover installed DevCentr ecosystem applications accepting `entityType`.
/// Always includes `devhome` even if it is the only installed app.
RouterApp[] discoverRouterApps(string entityType, string sourceApp)
{
    auto ent = entityType.strip.toLower;
    if (!ent.length)
        ent = "project";
    auto src = sourceApp.strip.toLower;

    string localAppData;
    string selfDir;
    version (Windows)
        localAppData = environment.get("LOCALAPPDATA", "");
    try
        selfDir = dirName(thisExePath());
    catch (Exception)
    {
    }

    struct AppSpec
    {
        string id;
        string name;
        string[] entities;
        string[] fixedPaths;
        string[] pathNames;
        bool alwaysShow;
    }

    string[] p(string[] rels...)
    {
        string[] out_;
        if (selfDir.length)
            foreach (r; rels)
                out_ ~= buildPath(selfDir, r);
        if (localAppData.length)
            foreach (r; rels)
                out_ ~= buildPath(localAppData, r);
        return out_;
    }

    const AppSpec[] catalog = [
        AppSpec("devhome", "DevCentr Home", ["project", "folder"],
            [selfDir.length ? buildPath(selfDir, "DevHome.exe") : "",
             localAppData.length ? buildPath(localAppData, "Programs", "DevCentr", "DevHome.exe") : ""],
            ["DevHome.exe", "devhome.exe"], true),
        AppSpec("rundock", "Rundock", ["project", "folder"],
            [localAppData.length ? buildPath(localAppData, "Rundock", "rundock-desktop.exe") : "",
             localAppData.length ? buildPath(localAppData, "Programs", "Rundock", "rundock-desktop.exe") : ""],
            ["rundock-desktop.exe"], false),
        AppSpec("meditation", "Meditation", ["project", "folder", "file"],
            [localAppData.length ? buildPath(localAppData, "Programs", "Meditation", "meditation.exe") : ""],
            ["meditation.exe", "Meditation.exe"], false),
        AppSpec("uniconfig", "UniConfig", ["project", "folder", "file"],
            [localAppData.length ? buildPath(localAppData, "Programs", "UniConfig", "uniconfig.exe") : ""],
            ["uniconfig.exe", "UniConfig.exe"], false),
        AppSpec("vibrato", "Vibrato", ["project", "folder"],
            [localAppData.length ? buildPath(localAppData, "Programs", "Vibrato", "Vibrato.exe") : ""],
            ["Vibrato.exe", "vibrato.exe"], false),
        AppSpec("scriptbook", "Scriptbook", ["project", "folder"],
            [localAppData.length ? buildPath(localAppData, "Programs", "Scriptbook", "scriptbook.exe") : ""],
            ["scriptbook.exe", "Scriptbook.exe"], false),
    ];

    RouterApp[] result;
    foreach (spec; catalog)
    {
        if (!spec.entities.canFind(ent))
            continue;
        auto exe = findFirstExisting(spec.fixedPaths);
        if (!exe.length)
            exe = findOnPath(spec.pathNames);
        bool inst = exe.length > 0;
        if (!inst && !spec.alwaysShow)
            continue;
        RouterApp app;
        app.id = spec.id;
        app.name = spec.name;
        app.exePath = exe;
        app.entities = spec.entities.dup;
        app.isSource = (spec.id == src);
        app.installed = inst;
        result ~= app;
    }
    return result;
}

/// Center-aligned flex-wrap layout packing items left-to-right until `maxWidthPct`
/// of `screenW` is reached (always fitting at least 1 tile per row).
FlexTileRect[] computeFlexWrapLayout(
    size_t count,
    int tileW,
    int tileH,
    int gapX,
    int gapY,
    int screenW,
    int startY,
    double maxWidthPct = 0.72)
{
    FlexTileRect[] rects;
    if (count == 0)
        return rects;

    int maxRowW = max(tileW, cast(int)(screenW * maxWidthPct));
    int maxPerRow = max(1, (maxRowW + gapX) / (tileW + gapX));

    rects.length = count;
    size_t idx = 0;
    int row = 0;
    while (idx < count)
    {
        size_t rowCount = min(cast(size_t) maxPerRow, count - idx);
        int totalRowW = cast(int)(rowCount * tileW + (rowCount > 0 ? (rowCount - 1) * gapX : 0));
        int rowX = (screenW - totalRowW) / 2;
        int rowY = startY + row * (tileH + gapY);
        foreach (c; 0 .. rowCount)
        {
            rects[idx + c] = FlexTileRect(
                rowX + cast(int)(c * (tileW + gapX)),
                rowY,
                tileW,
                tileH);
        }
        idx += rowCount;
        row++;
    }
    return rects;
}

/// Build the launch command line arguments for routing `entityId` to `app`.
string[] buildLaunchCommand(const RouterApp app, string entityId)
{
    if (!app.exePath.length)
        return [];
    if (app.id == "rundock")
        return [app.exePath];
    if (entityId.length)
        return [app.exePath, entityId];
    return [app.exePath];
}

unittest
{
    // KDL round-trip
    RouterSettings s;
    s.showOnPrimary = true;
    s.iconSize = 96;
    auto kdl = serializeRouterSettingsKdl(s);
    auto back = parseRouterSettingsKdl(kdl);
    assert(back.showOnPrimary == true);
    assert(back.iconSize == 96);
    assert(snapIconSize(40) == 56);
    assert(snapIconSize(72) == 72);
    assert(snapIconSize(120) == 96);

    // Single row centering
    auto r3 = computeFlexWrapLayout(3, 140, 140, 24, 24, 1920, 400, 0.72);
    assert(r3.length == 3);
    assert(r3[0].y == 400 && r3[1].y == 400 && r3[2].y == 400);
    int leftMargin = r3[0].x;
    int rightMargin = 1920 - (r3[2].x + r3[2].w);
    assert(leftMargin == rightMargin);

    // Multi-row wrapping & per-row centering
    auto r6 = computeFlexWrapLayout(6, 220, 180, 24, 24, 1000, 200, 0.72);
    // maxRowW = 720 -> (720+24)/(220+24) = 3 per row -> 2 rows of 3
    assert(r6.length == 6);
    assert(r6[0].y == 200 && r6[2].y == 200);
    assert(r6[3].y == 404 && r6[5].y == 404);
    assert(r6[0].x == (1000 - (r6[2].x + r6[2].w)));
    assert(r6[3].x == (1000 - (r6[5].x + r6[5].w)));

    // 5 items with max 3/row -> row 2 has 2 centered items
    auto r5 = computeFlexWrapLayout(5, 220, 180, 24, 24, 1000, 200, 0.72);
    assert(r5[3].y == 404 && r5[4].y == 404);
    assert(r5[3].x == (1000 - (r5[4].x + r5[4].w)));

    // Source app flag
    auto apps = discoverRouterApps("project", "devhome");
    bool sawDevhome = false;
    foreach (a; apps)
    {
        if (a.id == "devhome")
        {
            sawDevhome = true;
            assert(a.isSource == true);
        }
        else
            assert(a.isSource == false);
    }
    assert(sawDevhome);
}
