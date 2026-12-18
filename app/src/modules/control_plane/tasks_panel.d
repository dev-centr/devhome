module modules.control_plane.tasks_panel;

import dui;
import ui.kit;
import ui.context;
import modules.infra.kdl_util;
import std.conv : to;
import std.datetime.systime : SysTime;
import std.file : exists, readText, timeLastModified;
import std.path : buildPath, stripExtension;
import std.process : environment;

/++
Live task list for the `devcentr` dropin session.

Agents write `tasks.kdl` (falling back to legacy `tasks.sdl`). This panel reloads
when the file's modification time changes (polled from the host tick while the
page is visible). The path matches `dropin.session.tasksPath("devcentr")`.
+/
class TasksPanel
{
    string path;
    SysTime seen;
    bool loaded;
    TaskRow[] rows;
    string message;
    string error;
    size_t selected = size_t.max;

    this()
    {
        path = devcentrTasksPath();
    }

    void start()
    {
        reload();
    }

    /// Host tick: reload when the file changed.
    void tick()
    {
        if (reload())
            uiRebuild();
    }

    /// Returns true when the visible state changed.
    bool reload()
    {
        string activePath = resolveReadableTasksPath(path);
        if (!exists(activePath))
        {
            if (loaded && rows.length == 0 && seen == SysTime.init)
                return false;
            rows = [];
            seen = SysTime.init;
            loaded = true;
            error = null;
            message = "Write a tasks { } KDL document to " ~ path ~ ". dropin tasks write sends it.";
            return true;
        }

        SysTime stamp;
        try
            stamp = timeLastModified(activePath);
        catch (Exception)
            return false;
        if (loaded && stamp == seen)
            return false;
        seen = stamp;
        loaded = true;

        TaskRow[] parsed;
        error = null;
        try
            parsed = readTaskFile(activePath);
        catch (Exception e)
            error = e.msg;
        rows = error.length ? null : parsed;
        message = rows.length ? null : (error.length ? null : "The file is empty.");
        if (selected != size_t.max && selected >= rows.length)
            selected = size_t.max;
        return true;
    }

    Widget build() @trusted
    {
        Widget[] kids = [Label(path, LabelStyle.tertiary), Muted("Agents write this file. The list reloads when the file changes.")];
        if (error.length)
            kids ~= Alert("Could not read the task list", error, AlertVariant.warning);
        if (!rows.length)
            kids ~= Label("No tasks yet", LabelStyle.secondary);
        Widget[] list;
        foreach (i, row; rows)
        {
            const idx = i;
            auto title = row.title.length ? row.title : row.id;
            auto status = row.status.length ? row.status : "open";
            BadgeVariant v = status == "done" || status == "completed" ? BadgeVariant.accent
                : status == "blocked" ? BadgeVariant.destructive : BadgeVariant.secondary;
            list ~= ClickRow(HStack(Badge(status, v), Label(title)).spacing(8).alignItems(AlignItems.Center),
                selected == i, () @trusted { selected = idx; uiRebuild(); });
        }
        if (list.length)
            kids ~= LongCol(list, 2);
        if (selected < rows.length)
        {
            auto row = rows[selected];
            Widget[] d = [Label(row.title.length ? row.title : row.id, LabelStyle.title3)];
            if (row.id.length)
                d ~= Label(row.id, LabelStyle.tertiary);
            if (row.owner.length)
                d ~= Label("Owner: " ~ row.owner, LabelStyle.secondary);
            if (row.detail.length)
                d ~= Para(row.detail);
            kids ~= Card(d);
        }
        else if (message.length)
            kids ~= Muted(message);
        return Col(kids).spacing(8);
    }
}

private struct TaskRow
{
    string id;
    string title;
    string status;
    string owner;
    string detail;
}

string devcentrTasksPath()
{
    auto home = environment.get("DROPIN_HOME");
    if (home.length == 0)
    {
        home = environment.get("USERPROFILE");
        if (home.length == 0)
            home = environment.get("HOME");
        if (home.length == 0)
            home = ".";
        home = buildPath(home, ".dropin");
    }
    return buildPath(home, "sessions", "devcentr", "tasks.kdl");
}

string resolveReadableTasksPath(string kdlPath)
{
    if (exists(kdlPath))
        return kdlPath;
    auto legacySdl = stripExtension(kdlPath) ~ ".sdl";
    if (exists(legacySdl))
        return legacySdl;
    return kdlPath;
}

private TaskRow[] readTaskFile(string path)
{
    auto text = readText(path);
    auto doc = parseKdlText(text);
    auto bucket = doc.node("tasks");
    TaskRow[] rows;
    if (bucket is null)
        return rows;
    foreach (ref child; bucket.children)
    {
        if (child.name != "task")
            continue;
        TaskRow row;
        if (child.arguments.length)
            row.id = kdlValueStr(child.arguments[0]);
        row.title = kdlStr(&child, "title");
        row.status = kdlStr(&child, "status");
        row.owner = kdlStr(&child, "owner");
        row.detail = kdlStr(&child, "detail");
        rows ~= row;
    }
    return rows;
}
