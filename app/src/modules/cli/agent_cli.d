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

import sdlang;

import modules.control_plane.tasks_panel : devcentrTasksPath;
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

private string cliSdlQuote(string s) @safe pure
{
    auto ap = appender!string();
    ap.put('"');
    foreach (c; s)
    {
        if (c == '\\' || c == '"')
            ap.put('\\');
        else if (c == '\n')
        {
            ap.put("\\n");
            continue;
        }
        else if (c == '\r')
            continue;
        ap.put(c);
    }
    ap.put('"');
    return ap.data;
}

private CliTask[] loadTasksSdl(string path) @trusted
{
    CliTask[] rows;
    if (!exists(path))
        return rows;
    auto text = readText(path);
    if (text.length && text[0] == '\uFEFF')
        text = text[1 .. $];
    if (!text.strip.length)
        return rows;
    auto root = parseSource(text, path);
    auto bucket = root.getTag("tasks");
    if (bucket is null)
        return rows;
    foreach (child; bucket.tags)
    {
        if (child.name != "task")
            continue;
        CliTask t;
        if (child.values.length)
            t.id = child.values[0].get!string;
        auto getS = (string k) {
            auto tag = child.getTag(k);
            return (tag !is null && tag.values.length) ? tag.values[0].get!string : "";
        };
        t.title = getS("title");
        t.status = getS("status");
        t.owner = getS("owner");
        t.detail = getS("detail");
        rows ~= t;
    }
    return rows;
}

private void saveTasksSdl(string path, const(CliTask)[] rows) @trusted
{
    auto parent = dirName(path);
    if (!exists(parent))
        mkdirRecurse(parent);
    auto ap = appender!string();
    ap.put("tasks {\n");
    foreach (ref r; rows)
    {
        ap.put("    task ");
        ap.put(cliSdlQuote(r.id));
        ap.put(" {\n");
        if (r.title.length)
            ap.put("        title " ~ cliSdlQuote(r.title) ~ "\n");
        ap.put("        status " ~ cliSdlQuote(r.status.length ? r.status : "open") ~ "\n");
        if (r.owner.length)
            ap.put("        owner " ~ cliSdlQuote(r.owner) ~ "\n");
        if (r.detail.length)
            ap.put("        detail " ~ cliSdlQuote(r.detail) ~ "\n");
        ap.put("    }\n");
    }
    ap.put("}\n");
    write(path, ap.data);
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
        auto tasks = loadTasksSdl(tasksPath);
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
            auto rows = loadTasksSdl(tasksPath);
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
            auto rows = loadTasksSdl(tasksPath);
            CliTask t;
            t.id = id.length ? id : ("task-" ~ randomUUID().toString[0 .. 8]);
            t.title = title.length ? title : (pos.length > 1 ? pos[1] : t.id);
            t.status = statusStr.length ? statusStr : "open";
            t.owner = owner;
            t.detail = detail;
            rows ~= t;
            saveTasksSdl(tasksPath, rows);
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
            auto rows = loadTasksSdl(tasksPath);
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
            saveTasksSdl(tasksPath, rows);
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
            saveTasksSdl(tasksPath, empty);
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

    auto tf = buildPath(dir, "tasks.sdl");
    saveTasksSdl(tf, [CliTask("t1", "Ship Vibrato CLI", "open", "agent", "Add --json verbs")]);
    auto loaded = loadTasksSdl(tf);
    assert(loaded.length == 1);
    assert(loaded[0].id == "t1");
    assert(loaded[0].title == "Ship Vibrato CLI");
    assert(loaded[0].status == "open");
}
