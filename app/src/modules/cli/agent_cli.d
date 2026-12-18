/// Headless agent-drivable FreeCLI commands for DevCentr Vibrato (`help`, `status`, `repos`, `tasks`, `tools`, `helpers`, `open`).
module modules.cli.agent_cli;

import std.algorithm : canFind, startsWith;
import std.array : appender;
import std.conv : to;
import std.file : exists, mkdirRecurse, readText, thisExePath, write;
import std.json;
import std.path : buildPath, dirName;
import std.process : Config, environment, execute;
import std.stdio : stderr, stdout, writefln, writeln;
import std.string : strip, toLower;
import std.uuid : randomUUID;

import modules.infra.kdl_util;

import modules.control_plane.tasks_panel : devcentrTasksPath, resolveReadableTasksPath;
import modules.infra.self_update : vibratoVersion;
import modules.repo_tools.repo_browser : RepoNode, scanCodeRoot;
import modules.system_overview.tool_manager : ToolManager;
import modules.appearance.settings : loadAppearanceSettings;

private struct CliTask
{
    string id;
    string title;
    string status;
    string owner;
    string detail;
}

bool isVibratoCliCommand(string arg) @safe pure nothrow
{
    switch (arg)
    {
    case "--version":
    case "-V":
    case "--help":
    case "-h":
    case "help":
    case "status":
    case "repos":
    case "tasks":
    case "tools":
    case "helpers":
        return true;
    default:
        return false;
    }
}

string resolveCodeRootForCli() @trusted
{
    version (Windows)
    {
        auto home = environment.get("USERPROFILE", ".");
        auto defaultRoot = "Z:\\code";
    }
    else
    {
        auto home = environment.get("HOME", ".");
        auto defaultRoot = buildPath(home, "code");
    }
    auto dataRoot = buildPath(home, ".dev-center");
    try
    {
        auto ui = loadAppearanceSettings(dataRoot);
        if (ui.codeRoot.length)
            return ui.codeRoot;
    }
    catch (Exception)
    {
    }
    auto envRoot = environment.get("CODE_ROOT", "");
    return envRoot.length ? envRoot : defaultRoot;
}

private string findSiblingHelpersd() @trusted
{
    version (Windows)
        enum binName = "helpersd.exe";
    else
        enum binName = "helpersd";
    try
    {
        auto p = buildPath(dirName(thisExePath()), binName);
        if (exists(p))
            return p;
    }
    catch (Exception)
    {
    }
    return binName;
}

private CliTask[] loadTasksKdl(string path) @trusted
{
    CliTask[] rows;
    auto readable = resolveReadableTasksPath(path);
    if (!exists(readable))
        return rows;
    auto text = readText(readable);
    if (text.length >= 1 && text[0] == '\uFEFF')
        text = text[1 .. $];
    if (!text.strip.length)
        return rows;
    auto doc = parseKdlText(text);
    auto bucket = doc.node("tasks");
    if (bucket is null)
        return rows;
    foreach (ref child; bucket.children)
    {
        if (child.name != "task")
            continue;
        CliTask t;
        if (child.arguments.length)
            t.id = kdlValueStr(child.arguments[0]);
        t.title = kdlStr(&child, "title");
        t.status = kdlStr(&child, "status");
        t.owner = kdlStr(&child, "owner");
        t.detail = kdlStr(&child, "detail");
        rows ~= t;
    }
    return rows;
}

private void saveTasksKdl(string path, const(CliTask)[] rows) @trusted
{
    auto parent = dirName(path);
    if (!exists(parent))
        mkdirRecurse(parent);
    KdlNode bucket;
    bucket.name = "tasks";
    foreach (ref r; rows)
    {
        KdlNode task;
        task.name = "task";
        task.arguments = [KdlValue.fromString(r.id)];
        if (r.title.length)
            task.children ~= KdlNode("title", false, null, [KdlValue.fromString(r.title)]);
        task.children ~= KdlNode("status", false, null, [KdlValue.fromString(r.status.length ? r.status : "open")]);
        if (r.owner.length)
            task.children ~= KdlNode("owner", false, null, [KdlValue.fromString(r.owner)]);
        if (r.detail.length)
            task.children ~= KdlNode("detail", false, null, [KdlValue.fromString(r.detail)]);
        bucket.children ~= task;
    }
    KdlDocument doc;
    doc.nodes = [bucket];
    write(path, writeKdl(doc, KdlVersion.v2));
}

int runVibratoCli(string[] args) @trusted
{
    if (args.length < 2)
        return 2;
    auto cmd = args[1];
    auto rest = args[2 .. $];

    if (cmd == "--version" || cmd == "-V")
    {
        writeln("DevCentr Vibrato ", vibratoVersion);
        return 0;
    }
    if (cmd == "--help" || cmd == "-h" || cmd == "help")
    {
        printCliHelp();
        return 0;
    }

    bool asJson = false;
    string filter = "";
    string id = "";
    string title = "";
    string statusStr = "";
    string owner = "";
    string detail = "";
    bool installedOnly = false;
    string[] pos;

    for (size_t i = 0; i < rest.length; i++)
    {
        auto a = rest[i];
        if (a == "--json")
            asJson = true;
        else if (a == "--installed")
            installedOnly = true;
        else if (a == "--help" || a == "-h")
        {
            printCliHelp();
            return 0;
        }
        else if (a.startsWith("--filter="))
            filter = a["--filter=".length .. $];
        else if (a == "--filter" && i + 1 < rest.length)
            filter = rest[++i];
        else if (a.startsWith("--id="))
            id = a["--id=".length .. $];
        else if (a == "--id" && i + 1 < rest.length)
            id = rest[++i];
        else if (a.startsWith("--title="))
            title = a["--title=".length .. $];
        else if (a == "--title" && i + 1 < rest.length)
            title = rest[++i];
        else if (a.startsWith("--status="))
            statusStr = a["--status=".length .. $];
        else if (a == "--status" && i + 1 < rest.length)
            statusStr = rest[++i];
        else if (a.startsWith("--owner="))
            owner = a["--owner=".length .. $];
        else if (a == "--owner" && i + 1 < rest.length)
            owner = rest[++i];
        else if (a.startsWith("--detail="))
            detail = a["--detail=".length .. $];
        else if (a == "--detail" && i + 1 < rest.length)
            detail = rest[++i];
        else
            pos ~= a;
    }

    switch (cmd)
    {
    case "status":
    {
        auto codeRoot = resolveCodeRootForCli();
        auto tasksPath = devcentrTasksPath();
        auto tasks = loadTasksKdl(tasksPath);
        auto helpersd = findSiblingHelpersd();
        if (asJson)
        {
            JSONValue o = JSONValue.emptyObject;
            o["app"] = JSONValue("DevCentr Vibrato");
            o["version"] = JSONValue(vibratoVersion);
            o["codeRoot"] = JSONValue(codeRoot);
            o["tasksPath"] = JSONValue(tasksPath);
            o["taskCount"] = JSONValue(tasks.length);
            o["helpersdPath"] = JSONValue(helpersd);
            writeln(o.toPrettyString());
        }
        else
        {
            writefln("DevCentr Vibrato %s", vibratoVersion);
            writefln("codeRoot:  %s", codeRoot);
            writefln("tasksPath: %s (%d task(s))", tasksPath, tasks.length);
            writefln("helpersd:  %s", helpersd);
        }
        return 0;
    }
    case "repos":
    {
        auto codeRoot = resolveCodeRootForCli();
        auto repos = scanCodeRoot(codeRoot);
        auto q = filter.strip.toLower;
        if (!q.length && pos.length)
            q = pos[0].strip.toLower;
        RepoNode[] matched;
        foreach (ref r; repos)
        {
            if (q.length)
            {
                auto combo = (r.host ~ "/" ~ r.owner ~ "/" ~ r.name).toLower;
                if (!combo.canFind(q) && !r.fullPath.toLower.canFind(q))
                    continue;
            }
            matched ~= r;
        }
        if (asJson)
        {
            JSONValue arr = JSONValue.emptyArray;
            foreach (ref r; matched)
            {
                JSONValue jr = JSONValue.emptyObject;
                jr["host"] = JSONValue(r.host);
                jr["owner"] = JSONValue(r.owner);
                jr["name"] = JSONValue(r.name);
                jr["path"] = JSONValue(r.fullPath);
                jr["isGitRepo"] = JSONValue(r.isGitRepo);
                jr["isFork"] = JSONValue(r.isFork);
                jr["isClone"] = JSONValue(r.isClone);
                arr.array ~= jr;
            }
            JSONValue o = JSONValue.emptyObject;
            o["codeRoot"] = JSONValue(codeRoot);
            o["count"] = JSONValue(matched.length);
            o["repos"] = arr;
            writeln(o.toPrettyString());
        }
        else
        {
            foreach (ref r; matched)
                writefln("%s/%s/%s  %s", r.host, r.owner, r.name, r.fullPath);
        }
        return 0;
    }
    case "tasks":
    {
        auto tasksPath = devcentrTasksPath();
        auto sub = pos.length ? pos[0] : "list";
        if (sub == "path")
        {
            if (asJson)
            {
                JSONValue o = ["tasksPath": JSONValue(tasksPath)];
                writeln(o.toPrettyString());
            }
            else
                writeln(tasksPath);
            return 0;
        }
        if (sub == "list")
        {
            auto rows = loadTasksKdl(tasksPath);
            if (asJson)
            {
                JSONValue arr = JSONValue.emptyArray;
                foreach (ref r; rows)
                {
                    JSONValue jt = JSONValue.emptyObject;
                    jt["id"] = JSONValue(r.id);
                    jt["title"] = JSONValue(r.title);
                    jt["status"] = JSONValue(r.status);
                    jt["owner"] = JSONValue(r.owner);
                    jt["detail"] = JSONValue(r.detail);
                    arr.array ~= jt;
                }
                JSONValue o = JSONValue.emptyObject;
                o["tasksPath"] = JSONValue(tasksPath);
                o["tasks"] = arr;
                writeln(o.toPrettyString());
            }
            else if (!rows.length)
                writeln("No tasks.");
            else
                foreach (ref r; rows)
                    writefln("%s | %s | %s", r.id, r.status.length ? r.status : "open", r.title.length ? r.title : r.id);
            return 0;
        }
        if (sub == "add")
        {
            auto rows = loadTasksKdl(tasksPath);
            CliTask t;
            t.id = id.length ? id : ("task-" ~ randomUUID().toString[0 .. 8]);
            t.title = title.length ? title : (pos.length > 1 ? pos[1] : t.id);
            t.status = statusStr.length ? statusStr : "open";
            t.owner = owner;
            t.detail = detail;
            rows ~= t;
            saveTasksKdl(tasksPath, rows);
            if (asJson)
            {
                JSONValue o = ["ok": JSONValue(true), "id": JSONValue(t.id), "tasksPath": JSONValue(tasksPath)];
                writeln(o.toPrettyString());
            }
            else
                writefln("Added task %s to %s", t.id, tasksPath);
            return 0;
        }
        if (sub == "set")
        {
            if (!id.length && pos.length > 1)
                id = pos[1];
            if (!id.length)
            {
                stderr.writeln("Usage: vibrato tasks set --id=<id> [--status=...] [--title=...] [--detail=...] [--json]");
                return 2;
            }
            auto rows = loadTasksKdl(tasksPath);
            bool found = false;
            foreach (ref r; rows)
            {
                if (r.id == id)
                {
                    if (statusStr.length) r.status = statusStr;
                    if (title.length) r.title = title;
                    if (owner.length) r.owner = owner;
                    if (detail.length) r.detail = detail;
                    found = true;
                    break;
                }
            }
            if (!found)
            {
                stderr.writeln("Task not found: ", id);
                return 1;
            }
            saveTasksKdl(tasksPath, rows);
            if (asJson)
            {
                JSONValue o = ["ok": JSONValue(true), "id": JSONValue(id)];
                writeln(o.toPrettyString());
            }
            else
                writefln("Updated task %s", id);
            return 0;
        }
        if (sub == "clear")
        {
            CliTask[] empty;
            saveTasksKdl(tasksPath, empty);
            if (asJson)
                writeln(`{"ok":true,"cleared":true}`);
            else
                writeln("Cleared tasks: ", tasksPath);
            return 0;
        }
        stderr.writeln("Unknown tasks subcommand: ", sub);
        return 2;
    }
    case "tools":
    {
        auto tm = new ToolManager();
        JSONValue arr = JSONValue.emptyArray;
        foreach (ref t; tm.allTools)
        {
            if (installedOnly && !t.isInstalled)
                continue;
            JSONValue jt = JSONValue.emptyObject;
            jt["id"] = JSONValue(t.toolId);
            jt["name"] = JSONValue(t.name);
            jt["installed"] = JSONValue(t.isInstalled);
            jt["verifyCommand"] = JSONValue(t.verifyCommand);
            arr.array ~= jt;
        }
        if (asJson)
        {
            JSONValue o = JSONValue.emptyObject;
            o["count"] = JSONValue(arr.array.length);
            o["tools"] = arr;
            writeln(o.toPrettyString());
        }
        else
            foreach (ref t; tm.allTools)
                if (!installedOnly || t.isInstalled)
                    writefln("[%-9s] %-24s %s", t.isInstalled ? "INSTALLED" : "missing", t.toolId, t.name);
        return 0;
    }
    case "helpers":
    {
        auto sub = pos.length ? pos[0] : "status";
        if (sub != "status" && sub != "check")
        {
            stderr.writeln("Usage: vibrato helpers status|check [--json]");
            return 2;
        }
        auto exe = findSiblingHelpersd();
        string[] cmdArgs = [exe, sub];
        if (asJson)
            cmdArgs ~= "--json";
        auto res = execute(cmdArgs, null, Config.suppressConsole);
        if (res.output.length)
            writeln(res.output.strip);
        return res.status;
    }
    default:
        printCliHelp();
        return 2;
    }
}

private void printCliHelp() @trusted
{
    writefln("DevCentr Vibrato %s — Agent & CLI interface", vibratoVersion);
    writeln();
    writeln("Usage:");
    writeln("  vibrato status [--json]");
    writeln("  vibrato repos [--filter=<text>] [--json]");
    writeln("  vibrato tasks path|list|add|set|clear [--id=...] [--title=...] [--status=...] [--json]");
    writeln("  vibrato tools [--installed] [--json]");
    writeln("  vibrato helpers status|check [--json]");
    writeln("  vibrato open <path>");
    writeln("  vibrato --version | --help | --self-test");
}

unittest
{
    import std.file : mkdirRecurse, rmdirRecurse, tempDir;

    auto dir = buildPath(tempDir, "vibrato-tasks-test-" ~ randomUUID().toString);
    mkdirRecurse(dir);
    scope (exit)
        rmdirRecurse(dir);

    auto tf = buildPath(dir, "tasks.kdl");
    saveTasksKdl(tf, [CliTask("t1", "Ship Vibrato CLI", "open", "agent", "Add --json verbs")]);
    auto loaded = loadTasksKdl(tf);
    assert(loaded.length == 1);
    assert(loaded[0].id == "t1");
    assert(loaded[0].title == "Ship Vibrato CLI");
    assert(loaded[0].status == "open");

    auto legacyDir = buildPath(dir, "legacy");
    mkdirRecurse(legacyDir);
    auto legacySdl = buildPath(legacyDir, "tasks.sdl");
    write(legacySdl, `tasks {
    task "t2" {
        title "Legacy SDL task"
        status "open"
    }
}
`);
    auto fallbackLoaded = loadTasksKdl(buildPath(legacyDir, "tasks.kdl"));
    assert(fallbackLoaded.length == 1);
    assert(fallbackLoaded[0].id == "t2");
}
