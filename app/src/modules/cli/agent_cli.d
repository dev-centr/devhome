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

import app_essentials : AppEssentials, UpdatesDiagnosticsSnapshot;
private string devcentrTasksPath()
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

private string resolveReadableTasksPath(string kdlPath)
{
    import std.path : stripExtension;
    if (exists(kdlPath))
        return kdlPath;
    auto legacySdl = stripExtension(kdlPath) ~ ".sdl";
    if (exists(legacySdl))
        return legacySdl;
    return kdlPath;
}
import modules.infra.self_update : buildVibratoBuildInfo, vibratoVersion;
import modules.repo_tools.repo_browser : RepoNode, scanCodeRoot;
import modules.system_overview.tool_manager : ToolManager;
import modules.appearance.settings : loadAppearanceSettings;
import modules.storage.model;
import modules.storage.profiles : loadStorageProfiles;
import modules.storage.scanner : BatchCleanupOptions, CleanupPlanItem, executeFindingCleanup,
    planBatchCleanup, scanWorkspaceStorage;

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
    case "storage":
    case "update":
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
        writeln("DevCentr Home ", vibratoVersion);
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
    string feedUrl = "";
    bool installedOnly = false;
    bool assumeYes = false;
    bool dryRun = false;
    bool allTargets = false;
    bool allStale = false;
    bool includeRecycleBin = false;
    bool includeLegacyStores = false;
    bool pruneStores = false;
    ulong minSizeMb = 100;
    string[] pos;

    for (size_t i = 0; i < rest.length; i++)
    {
        auto a = rest[i];
        if (a == "--json")
            asJson = true;
        else if (a == "--installed")
            installedOnly = true;
        else if (a == "--yes" || a == "-y")
            assumeYes = true;
        else if (a == "--dry-run")
            dryRun = true;
        else if (a == "--all-targets")
            allTargets = true;
        else if (a == "--all-stale")
            allStale = true;
        else if (a == "--include-recycle-bin")
            includeRecycleBin = true;
        else if (a == "--include-legacy-stores")
            includeLegacyStores = true;
        else if (a == "--prune-stores")
            pruneStores = true;
        else if (a.startsWith("--min-size-mb="))
        {
            try
                minSizeMb = to!ulong(a["--min-size-mb=".length .. $]);
            catch (Exception)
            {
            }
        }
        else if (a == "--min-size-mb" && i + 1 < rest.length)
        {
            try
                minSizeMb = to!ulong(rest[++i]);
            catch (Exception)
            {
            }
        }
        else if (a.startsWith("--feed="))
            feedUrl = a["--feed=".length .. $];
        else if (a == "--feed" && i + 1 < rest.length)
            feedUrl = rest[++i];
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
        auto dataRoot = buildPath(dirName(tasksPath));
        auto binfo = buildVibratoBuildInfo(dataRoot);
        if (asJson)
        {
            JSONValue o = JSONValue.emptyObject;
            o["app"] = JSONValue("DevCentr Home");
            o["version"] = JSONValue(vibratoVersion);
            o["codeRoot"] = JSONValue(codeRoot);
            o["tasksPath"] = JSONValue(tasksPath);
            o["taskCount"] = JSONValue(tasks.length);
            o["helpersdPath"] = JSONValue(helpersd);
            o["updateConfigSource"] = JSONValue(binfo.updateConfigSource);
            JSONValue feeds = JSONValue.emptyArray;
            foreach (f; binfo.feedUrls)
                feeds.array ~= JSONValue(f);
            foreach (m; binfo.mirrorUrls)
                feeds.array ~= JSONValue(m);
            o["configuredFeeds"] = feeds;
            writeln(o.toPrettyString());
        }
        else
        {
            writefln("DevCentr Home %s", vibratoVersion);
            writefln("codeRoot:     %s", codeRoot);
            writefln("tasksPath:    %s (%d task(s))", tasksPath, tasks.length);
            writefln("helpersd:     %s", helpersd);
            writefln("updateConfig: %s", binfo.updateConfigSource.length ? binfo.updateConfigSource : "(none)");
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
                stderr.writeln("Usage: devhome tasks set --id=<id> [--status=...] [--title=...] [--detail=...] [--json]");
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
            stderr.writeln("Usage: devhome helpers status|check [--json]");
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
    case "update":
    {
        auto sub = pos.length ? pos[0] : "check";
        if (sub != "check" && sub != "apply")
        {
            stderr.writeln("Usage: devhome update check|apply [--feed=<url>] [--yes] [--json]");
            return 2;
        }
        auto dataRoot = dirName(devcentrTasksPath());
        auto binfo = buildVibratoBuildInfo(dataRoot);
        auto mgr = new AppEssentials(binfo, false);
        if (feedUrl.length)
            mgr.setFeedOverrideUrl(feedUrl);
        UpdatesDiagnosticsSnapshot snap = mgr.checkForUpdates();

        bool applied = false;
        if (sub == "apply")
        {
            if (!snap.canApply)
            {
                if (asJson)
                {
                    writeln(updateSnapshotJson(snap, false).toPrettyString());
                }
                else
                {
                    writeln(snap.statusMessage);
                }
                return snap.updateStatus == "up_to_date" ? 0 : 1;
            }
            if (!assumeYes)
            {
                stderr.writeln("Update v", snap.latestVersion, " is ready to apply. Re-run with --yes to download, verify, and install.");
                return 2;
            }
            // NSIS/Inno installers stop any sibling helpersd.exe under $INSTDIR cleanly;
            // avoid blocking on redirected pipe handles from `taskkill` inside CLI `--json` runs.
            snap = mgr.installUpdate();
            applied = snap.updateStatus == "ready_to_apply";
        }

        if (asJson)
        {
            writeln(updateSnapshotJson(snap, applied).toPrettyString());
        }
        else
        {
            writefln("Current:  v%s", snap.currentVersion);
            writefln("Latest:   %s", snap.latestVersion.length ? ("v" ~ snap.latestVersion) : "(unknown)");
            writefln("Status:   %s — %s", snap.updateStatus, snap.statusMessage);
            writefln("Channel:  %s  (policy=%s, canApply=%s)", snap.installChannel, snap.updatePolicy, snap.canApply ? "true" : "false");
            writefln("Config:   %s", snap.updateConfigSource.length ? snap.updateConfigSource : "(none)");
            if (snap.feedOverrideUrl.length)
                writefln("Override: %s", snap.feedOverrideUrl);
            foreach (line; snap.probeLogSummary)
                writefln("Probe:    %s", line);
            writefln("Log:      %s", snap.logFilePath);
            if (sub == "apply")
                writefln("Applied:  %s", applied ? "launched quit-first installer" : "no");
        }
        if (snap.updateStatus == "error")
            return 1;
        return (sub == "apply" && !applied) ? 1 : 0;
    }
    case "storage":
    {
        auto codeRoot = resolveCodeRootForCli();
        auto dataRoot = dirName(devcentrTasksPath());
        auto t = loadStorageThresholds(dataRoot);
        auto profs = loadStorageProfiles();
        auto sub = pos.length ? pos[0] : "status";

        if (sub == "profiles")
        {
            if (asJson)
            {
                JSONValue arr = JSONValue.emptyArray;
                foreach (ref p; profs)
                {
                    JSONValue jp = JSONValue.emptyObject;
                    jp["id"] = p.id;
                    jp["name"] = p.name;
                    jp["stackRef"] = p.stackRef;
                    jp["dedupModel"] = cast(string) p.dedupModel;
                    jp["dedupNotes"] = p.dedupNotes;
                    jp["artifactRuleCount"] = cast(long) p.artifacts.length;
                    jp["storeRuleCount"] = cast(long) p.stores.length;
                    arr.array ~= jp;
                }
                JSONValue o = JSONValue.emptyObject;
                o["count"] = cast(long) profs.length;
                o["profiles"] = arr;
                writeln(o.toPrettyString());
            }
            else
            {
                writefln("Loaded %d ecosystem storage profile(s):", profs.length);
                foreach (ref p; profs)
                    writefln("  %-14s [%-14s]  %d artifact(s), %d store(s)",
                        p.id, dedupModelBadge(p.dedupModel), p.artifacts.length, p.stores.length);
            }
            return 0;
        }

        if (sub == "scan")
        {
            auto snap = scanWorkspaceStorage(codeRoot, dataRoot, t, profs, true, true, true);
            if (asJson)
            {
                writeln(snapshotToJson(snap).toPrettyString());
            }
            else
            {
                writefln("Scanned %s on %s (%.1f%% full, %s free)",
                    codeRoot, snap.volume.volumeRoot, snap.volume.usedPercent, formatBytes(snap.volume.freeBytes));
                writefln("  Findings: %d  |  Reclaimable: %s  |  Deduped: %s  |  Warnings: %d  |  Critical: %d",
                    snap.findings.length, formatBytes(snap.totalReclaimableBytes), formatBytes(snap.totalDedupedBytes),
                    snap.warningCount, snap.criticalCount);
                foreach (i, ref f; snap.findings)
                {
                    if (i >= 15) break;
                    writefln("  [%-8s] %10s  %3ud  %s", storageSeverityBadge(f.severity),
                        formatBytes(f.logicalBytes), f.ageDays, f.path);
                }
            }
            return 0;
        }

        if (sub == "clean")
        {
            // Safe default: mock-run unless --yes is passed, and --dry-run always wins.
            const bool isDryRun = dryRun || !assumeYes;
            StorageSnapshot snap;
            if (!loadStorageSnapshot(dataRoot, snap, profs))
                snap = scanWorkspaceStorage(codeRoot, dataRoot, t, profs, true, true, true);
            else
                reevaluateSnapshot(snap, probeVolumeUsage(codeRoot, t), t, profs);

            BatchCleanupOptions opts;
            opts.allTargets = allTargets;
            opts.includeRecycleBin = includeRecycleBin;
            opts.includeLegacyStores = includeLegacyStores;
            opts.pruneStores = pruneStores;
            opts.minSizeMb = minSizeMb;
            opts.filterText = filter;
            opts.findingId = id;

            // If no explicit selector flags were given, default to stale alerting targets.
            if (!allTargets && !allStale && !includeRecycleBin && !includeLegacyStores
                && !pruneStores && !filter.length && !id.length)
            {
                opts.allTargets = false;
            }

            auto plan = planBatchCleanup(snap, codeRoot, opts);
            ulong estBytes = 0;
            size_t allowedCount = 0;
            foreach (ref item; plan)
            {
                if (item.allowed)
                {
                    allowedCount++;
                    estBytes += item.estimatedBytes;
                }
            }

            if (isDryRun)
            {
                if (asJson)
                {
                    JSONValue items = JSONValue.emptyArray;
                    foreach (ref item; plan)
                    {
                        JSONValue ji = JSONValue.emptyObject;
                        ji["findingId"] = item.findingId;
                        ji["profileId"] = item.profileId;
                        ji["label"] = item.label;
                        ji["path"] = item.path;
                        ji["action"] = item.action;
                        ji["command"] = item.command;
                        ji["workingDir"] = item.workingDir;
                        ji["estimatedBytes"] = cast(long) item.estimatedBytes;
                        ji["allowed"] = item.allowed;
                        ji["reason"] = item.reason;
                        items.array ~= ji;
                    }
                    JSONValue o = JSONValue.emptyObject;
                    o["dryRun"] = true;
                    o["codeRoot"] = codeRoot;
                    o["plannedCount"] = cast(long) plan.length;
                    o["allowedCount"] = cast(long) allowedCount;
                    o["estimatedReclaimBytes"] = cast(long) estBytes;
                    o["items"] = items;
                    writeln(o.toPrettyString());
                }
                else
                {
                    writefln("DRY RUN (no files deleted) — %d planned item(s), %d eligible, ~%s logical",
                        plan.length, allowedCount, formatBytes(estBytes));
                    foreach (ref item; plan)
                    {
                        writefln("  [%-17s] %10s  %s  (%s)",
                            item.allowed ? item.action : ("blocked:" ~ item.action),
                            formatBytes(item.estimatedBytes), item.path,
                            item.command.length ? item.command : item.reason);
                    }
                    if (!assumeYes)
                        writeln("\nPass --yes (without --dry-run) to execute eligible actions.");
                }
                return 0;
            }

            // Real execution mode (--yes without --dry-run)
            auto beforeVol = probeVolumeUsage(codeRoot, t);
            StorageFinding[string] byId;
            foreach (ref f; snap.findings)
                byId[f.id] = f;

            size_t okCount = 0;
            size_t failCount = 0;
            size_t skipCount = 0;
            JSONValue results = JSONValue.emptyArray;
            foreach (ref item; plan)
            {
                if (!item.allowed)
                {
                    skipCount++;
                    continue;
                }
                auto fp = item.findingId in byId;
                if (fp is null)
                {
                    skipCount++;
                    continue;
                }
                string msg;
                bool ok = executeFindingCleanup(*fp, codeRoot, msg);
                if (ok) okCount++; else failCount++;
                if (asJson)
                {
                    JSONValue jr = JSONValue.emptyObject;
                    jr["path"] = item.path;
                    jr["action"] = item.action;
                    jr["ok"] = ok;
                    jr["message"] = msg;
                    results.array ~= jr;
                }
                else
                {
                    writefln("  [%s] %s — %s", ok ? "OK" : "FAIL", item.path, msg);
                }
            }
            auto afterVol = probeVolumeUsage(codeRoot, t);
            long reclaimed = cast(long) afterVol.freeBytes - cast(long) beforeVol.freeBytes;

            if (asJson)
            {
                JSONValue o = JSONValue.emptyObject;
                o["dryRun"] = false;
                o["succeeded"] = cast(long) okCount;
                o["failed"] = cast(long) failCount;
                o["skipped"] = cast(long) skipCount;
                o["beforeFreeBytes"] = cast(long) beforeVol.freeBytes;
                o["afterFreeBytes"] = cast(long) afterVol.freeBytes;
                o["reclaimedBytes"] = reclaimed;
                o["results"] = results;
                writeln(o.toPrettyString());
            }
            else
            {
                writefln("\nCleanup done: %d succeeded, %d failed, %d skipped.", okCount, failCount, skipCount);
                writefln("Drive %s free: %s -> %s (delta %s%s)",
                    afterVol.volumeRoot, formatBytes(beforeVol.freeBytes), formatBytes(afterVol.freeBytes),
                    reclaimed >= 0 ? "+" : "-", formatBytes(reclaimed >= 0 ? cast(ulong) reclaimed : cast(ulong) -reclaimed));
            }
            return failCount > 0 ? 1 : 0;
        }

        // Default: `storage status`
        auto vol = probeVolumeUsage(codeRoot, t);
        auto cached = loadCachedStorageSummary(dataRoot);
        if (asJson)
        {
            JSONValue o = JSONValue.emptyObject;
            o["codeRoot"] = codeRoot;
            o["volumeRoot"] = vol.volumeRoot;
            o["label"] = vol.label;
            o["fileSystem"] = vol.fileSystem;
            o["totalBytes"] = cast(long) vol.totalBytes;
            o["usedBytes"] = cast(long) vol.usedBytes;
            o["freeBytes"] = cast(long) vol.freeBytes;
            o["usedPercent"] = vol.usedPercent;
            o["severity"] = storageSeverityBadge(vol.severity);
            o["profileCount"] = cast(long) profs.length;
            JSONValue tj = JSONValue.emptyObject;
            tj["warningsEnabled"] = t.warningsEnabled;
            tj["driveWarnPercent"] = cast(long) t.driveWarnPercent;
            tj["driveCriticalPercent"] = cast(long) t.driveCriticalPercent;
            tj["artifactWarnSizeMb"] = cast(long) t.artifactWarnSizeMb;
            tj["staleWarnDays"] = cast(long) t.staleWarnDays;
            o["thresholds"] = tj;
            JSONValue cj = JSONValue.emptyObject;
            cj["available"] = cached.available;
            cj["scannedAtIso"] = cached.scannedAtIso;
            cj["totalReclaimableBytes"] = cast(long) cached.totalReclaimableBytes;
            cj["warningCount"] = cast(long) cached.warningCount;
            cj["criticalCount"] = cast(long) cached.criticalCount;
            cj["findingCount"] = cast(long) cached.findingCount;
            o["cachedScan"] = cj;
            writeln(o.toPrettyString());
        }
        else
        {
            writefln("Volume: %s (%s, %s) — %.1f%% full [%s]",
                vol.volumeRoot, vol.label, vol.fileSystem, vol.usedPercent, storageSeverityBadge(vol.severity));
            writefln("  Used: %s / %s  |  Free: %s  |  Profiles: %d",
                formatBytes(vol.usedBytes), formatBytes(vol.totalBytes), formatBytes(vol.freeBytes), profs.length);
            if (cached.available)
                writefln("  Last scan: %s (%d findings, %s reclaimable, %d warn, %d crit)",
                    cached.scannedAtIso, cached.findingCount, formatBytes(cached.totalReclaimableBytes),
                    cached.warningCount, cached.criticalCount);
            else
                writeln("  Last scan: none yet (run `devhome storage scan`)");
        }
        return 0;
    }
    default:
        printCliHelp();
        return 2;
    }
}

private JSONValue updateSnapshotJson(in UpdatesDiagnosticsSnapshot snap, bool applied) @trusted
{
    JSONValue o = JSONValue.emptyObject;
    o["currentVersion"] = JSONValue(snap.currentVersion);
    o["latestVersion"] = JSONValue(snap.latestVersion);
    o["updateStatus"] = JSONValue(snap.updateStatus);
    o["statusMessage"] = JSONValue(snap.statusMessage);
    o["installChannel"] = JSONValue(snap.installChannel);
    o["updatePolicy"] = JSONValue(snap.updatePolicy);
    o["canApply"] = JSONValue(snap.canApply);
    o["applied"] = JSONValue(applied);
    o["updateConfigSource"] = JSONValue(snap.updateConfigSource);
    o["feedOverrideUrl"] = JSONValue(snap.feedOverrideUrl);
    o["releaseNotesUrl"] = JSONValue(snap.releaseNotesUrl);
    o["managedCommand"] = JSONValue(snap.managedCommand);
    o["logFilePath"] = JSONValue(snap.logFilePath);
    JSONValue feeds = JSONValue.emptyArray;
    foreach (f; snap.configuredFeeds)
        feeds.array ~= JSONValue(f);
    o["configuredFeeds"] = feeds;
    JSONValue probes = JSONValue.emptyArray;
    foreach (p; snap.probeLogSummary)
        probes.array ~= JSONValue(p);
    o["probeLogSummary"] = probes;
    return o;
}

private void printCliHelp() @trusted
{
    writefln("DevCentr Home %s — Agent & CLI interface", vibratoVersion);
    writeln();
    writeln("Usage:");
    writeln("  devhome status [--json]");
    writeln("  devhome repos [--filter=<text>] [--json]");
    writeln("  devhome tasks path|list|add|set|clear [--id=...] [--title=...] [--status=...] [--json]");
    writeln("  devhome tools [--installed] [--json]");
    writeln("  devhome helpers status|check [--json]");
    writeln("  devhome storage status|scan|profiles [--json]");
    writeln("  devhome storage clean [--dry-run] [--all-stale|--all-targets] [--include-recycle-bin]");
    writeln("                        [--include-legacy-stores] [--prune-stores] [--min-size-mb=<N>]");
    writeln("                        [--filter=<text>] [--id=<id>] [--yes] [--json]");
    writeln("  devhome update check|apply [--feed=<url>] [--yes] [--json]");
    writeln("  devhome open <path>");
    writeln("  devhome --version | --help | --self-test");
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
