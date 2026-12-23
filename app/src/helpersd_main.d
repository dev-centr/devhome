/// DevCentr Shared Helper Monitor Daemon & Unified Probe Delegate (`helpersd`).
///
/// One lightweight user-session background daemon & CLI delegate that:
///   - Watches HKCU\Environment (PATH cliff) AND HKLM\...\CurrentVersion (Windows Updates) via RegNotifyChangeKeyValue
///   - Evaluates System Conditions (flaws/thresholds) separately from Helper operational health
///   - Delegates `check-compat`, `verify` (behavioral self-test), `attest` (human visual confirmation), and `report-url`
///   - Logs diagnostic results locally (`compat-log.jsonl`) for DevCentr's Case Reviewer & pre-filled GitHub reports
///   - Emits deduplicated, fullscreen-safe Windows Toast notifications that deep-link into `DevCentr --mode=helpers --helper=<id>`
module helpersd_main;

import modules.helpers.model;
import modules.helpers.monitor;
import modules.helpers.probes;
import modules.helpers.registry;
import modules.infra.console_attach : attachParentConsoleIfAny;
import std.conv : to, ConvException;
import std.file : exists, readText, thisExePath;
import std.path : buildPath, dirName;
import std.stdio : writeln, writefln, stderr;
import std.string : strip, toLower;

int main(string[] args)
{
    attachParentConsoleIfAny();
    if (args.length < 2)
    {
        printUsage();
        return 0;
    }

    string cmd = args[1].strip().toLower();
    string[] rest = args.length > 2 ? args[2 .. $] : [];

    string devcentrExe = resolveDevCentrExe();

    try
    {
        switch (cmd)
        {
        case "check":
            return cmdCheck(rest, devcentrExe);
        case "check-compat":
            return cmdCheckCompat(rest);
        case "verify":
            return cmdVerify(rest);
        case "attest":
            return cmdAttest(rest);
        case "report-url":
            return cmdReportUrl(rest);
        case "status":
            return cmdStatus(rest);
        case "run":
            return cmdRun(rest, devcentrExe);
        case "notify-state":
            return cmdNotifyState(devcentrExe);
        case "help":
        case "?":
        case "-h":
        case "--help":
            printUsage();
            return 0;
        default:
            stderr.writefln("Unknown command '%s'. Run `helpersd ?` for usage.", cmd);
            return 2;
        }
    }
    catch (Exception e)
    {
        stderr.writefln("helpersd error: %s", e.msg);
        return 1;
    }
}

private void printUsage()
{
    writeln("helpersd — DevCentr Home Shared Helper Monitor Daemon & Probe Delegate");
    writeln("Usage:");
    writeln("  helpersd check [--json] [--notify]            Run live sweep (Conditions + Helpers), update live-status.json");
    writeln("  helpersd check-compat <helper-id> [--json]    Run decoupled Tier-2 compatibility probe for a Helper");
    writeln("  helpersd verify <helper-id> [--json]          Run Tier-3 behavioral self-test & persist OS-bound attestation");
    writeln("  helpersd attest <helper-id> <pass|fail> [--note \"...\"]  Record Tier-4 human visual verification for current OS");
    writeln("  helpersd report-url <helper-id>               Generate pre-filled GitHub compatibility issue URL + log path");
    writeln("  helpersd status [--json]                      Read latest live-status.json snapshot");
    writeln("  helpersd run [--interval 30]                  Run event-driven + OS-update-aware monitor daemon");
    writeln("  helpersd notify-state                         Check fullscreen/Focus-Assist state & deep-link target");
}

private string resolveDevCentrExe()
{
    string dir = dirName(thisExePath());
    string devhome = buildPath(dir, "DevHome.exe");
    if (exists(devhome))
        return devhome;
    string vibrato = buildPath(dir, "Vibrato.exe");
    if (exists(vibrato))
        return vibrato;
    string legacy = buildPath(dir, "DevCentr.exe");
    if (exists(legacy))
        return legacy;
    return "DevHome.exe";
}

private bool findHelperById(string helperId, out HelperEntry found)
{
    string target = helperId.strip().toLower();
    foreach (e; collectAllHelpers())
    {
        if (e.id.toLower() == target)
        {
            found = e;
            return true;
        }
    }
    return false;
}

private int cmdCheck(string[] args, string devcentrExe)
{
    bool asJson = false;
    bool notify = false;
    foreach (a; args)
    {
        if (a == "--json" || a == "-json") asJson = true;
        else if (a == "--notify") notify = true;
    }

    auto conditions = collectSystemConditions();
    auto entries = collectAllHelpers();
    auto triggered = runMonitorSweep(notify, devcentrExe);

    if (asJson)
    {
        import std.datetime.systime : Clock;
        writeln(helpersSnapshotToJson(entries, Clock.currTime().toISOExtString(), true, conditions, currentOsBuildSignature()).toPrettyString());
        return 0;
    }

    writefln("DevCentr Home Monitor Sweep (OS %s | %d condition alert(s), %d helper alert(s))",
        currentOsBuildSignature(), countAttentionConditions(conditions), countAttentionHelpers(entries));

    if (conditions.length > 0)
    {
        writeln("\nSystem Conditions (Flaws & Thresholds):");
        foreach (c; conditions)
        {
            writefln("  [%-9s] %s", c.badge, c.title);
            writefln("              %s", c.summary);
            if (c.remediationHelperIds.length > 0)
                writefln("              Remediations: %s | Fallback: %s", c.remediationHelperIds.joinComma(), c.fallbackAction);
        }
    }

    writeln("\nHelpers (Operational & Verification Status):");
    foreach (e; entries)
    {
        writefln("  [%-12s] %-26s  (%s)", e.statusBadge, e.title, e.taxonomy.allTagTokens().joinComma());
        if (e.verificationSummary.length > 0)
            writefln("                 Verify: %s", e.verificationSummary);
        if (e.problemSummary.length > 0)
            writefln("                 ! %s", e.problemSummary);
    }

    if (triggered.length > 0)
    {
        writefln("\nNew transition alert(s): %d (deep-link: %s)", triggered.length, triggered[0].deepLinkCommand);
    }
    writefln("\nSnapshot written: %s", liveStatusFilePath());
    return 0;
}

private int cmdCheckCompat(string[] args)
{
    if (args.length < 1)
    {
        stderr.writeln("Usage: helpersd check-compat <helper-id> [--json]");
        return 2;
    }
    string helperId = args[0];
    bool asJson = false;
    foreach (a; args[1 .. $])
        if (a == "--json" || a == "-json") asJson = true;

    HelperEntry entry;
    if (!findHelperById(helperId, entry))
    {
        stderr.writefln("Unknown helper '%s'.", helperId);
        return 2;
    }

    auto res = runCompatDelegate(entry);
    if (asJson)
    {
        writeln(res.rawJson.length ? res.rawJson : delegateResultToJson(res).toPrettyString());
        return res.exitCode;
    }

    writefln("Compat Delegate [%s]: %s (tier=%s, os=%s)", res.helperId, res.verdict, res.evidenceTier, res.osBuildSignature);
    writefln("  Summary : %s", res.summary);
    writefln("  Case Log: %s", compatLogFilePath());
    return res.exitCode;
}

private int cmdVerify(string[] args)
{
    if (args.length < 1)
    {
        stderr.writeln("Usage: helpersd verify <helper-id> [--json]");
        return 2;
    }
    string helperId = args[0];
    bool asJson = false;
    foreach (a; args[1 .. $])
        if (a == "--json" || a == "-json") asJson = true;

    HelperEntry entry;
    if (!findHelperById(helperId, entry))
    {
        stderr.writefln("Unknown helper '%s'.", helperId);
        return 2;
    }

    auto res = runVerifyDelegate(entry);
    if (asJson)
    {
        writeln(res.rawJson.length ? res.rawJson : delegateResultToJson(res).toPrettyString());
        return res.exitCode;
    }

    writefln("Verify Delegate [%s]: %s (tier=%s, os=%s)", res.helperId, res.verdict, res.evidenceTier, res.osBuildSignature);
    writefln("  Summary     : %s", res.summary);
    writefln("  Attestations: %s", attestationsFilePath());
    writefln("  Case Log    : %s", compatLogFilePath());
    return res.exitCode;
}

private int cmdAttest(string[] args)
{
    if (args.length < 2)
    {
        stderr.writeln("Usage: helpersd attest <helper-id> <pass|fail> [--note \"...\"]");
        return 2;
    }
    string helperId = args[0];
    string outcome = args[1].strip().toLower();
    if (outcome != "pass" && outcome != "fail")
    {
        stderr.writeln("Outcome must be 'pass' or 'fail'.");
        return 2;
    }

    string note;
    for (size_t i = 2; i < args.length; i++)
    {
        if (args[i] == "--note" && i + 1 < args.length)
            note = args[++i];
    }

    HelperEntry entry;
    if (!findHelperById(helperId, entry))
    {
        stderr.writefln("Unknown helper '%s'.", helperId);
        return 2;
    }

    auto att = recordHumanAttestation(entry.id, outcome == "pass", note);
    writefln("Recorded human visual attestation for '%s': %s on OS %s",
        att.helperId, att.passed ? "PASS" : "FAIL", att.osBuildSignature);
    if (att.note.length > 0)
        writefln("  Note        : %s", att.note);
    writefln("  Attestations: %s", attestationsFilePath());
    writefln("  Note: This attestation will automatically flip to `needs_recheck` if OS build %s changes.", att.osBuildSignature);
    return 0;
}

private int cmdReportUrl(string[] args)
{
    if (args.length < 1)
    {
        stderr.writeln("Usage: helpersd report-url <helper-id>");
        return 2;
    }
    HelperEntry entry;
    if (!findHelperById(args[0], entry))
    {
        stderr.writefln("Unknown helper '%s'.", args[0]);
        return 2;
    }
    string osBuild = currentOsBuildSignature();
    auto logs = readProbeLogLinesForHelper(entry.id, 10);
    string url = buildGitHubCompatIssueUrl(entry, osBuild, logs);
    writeln("Pre-filled GitHub Compatibility Report URL:");
    writeln(url);
    writefln("\nLocal Case Log: %s (%d recent entries included)", compatLogFilePath(), logs.length);
    return 0;
}

private int cmdStatus(string[] args)
{
    bool asJson = false;
    foreach (a; args)
        if (a == "--json" || a == "-json") asJson = true;

    string path = liveStatusFilePath();
    if (!exists(path))
    {
        writeln("No live-status.json snapshot yet. Run `helpersd check` or `helpersd run`.");
        return 1;
    }
    string text = readText(path);
    if (asJson)
    {
        writeln(text);
        return 0;
    }
    writeln("Live snapshot: ", path);
    writeln(text);
    return 0;
}

private int cmdNotifyState(string devcentrExe)
{
    bool ok = false;
    string state = queryUserNotificationStateName(ok);
    writefln("OS Build Signature      : %s", currentOsBuildSignature());
    writefln("User Notification State : %s (safe to notify now: %s)", state, ok ? "YES" : "DEFER — fullscreen/busy");
    writefln("DevCentr Home Deep-Link : \"%s\" --mode=helpers", devcentrExe);
    writefln("Live Snapshot Path      : %s", liveStatusFilePath());
    writefln("Case Reviewer Log       : %s", compatLogFilePath());
    return 0;
}

private int cmdRun(string[] args, string devcentrExe)
{
    uint intervalSec = 30;
    for (size_t i = 0; i < args.length; i++)
    {
        if (args[i] == "--interval" && i + 1 < args.length)
        {
            try intervalSec = to!uint(args[++i]);
            catch (ConvException) {}
        }
    }
    if (intervalSec < 5) intervalSec = 5;

    writefln("helpersd monitoring started (os=%s, interval=%us, snapshot=%s)",
        currentOsBuildSignature(), intervalSec, liveStatusFilePath());

    version (Windows)
    {
        import core.sys.windows.windows;
        import std.utf : toUTF16z;

        HKEY hEnvKey = null;
        HKEY hOsVerKey = null;
        RegOpenKeyExW(HKEY_CURRENT_USER, toUTF16z("Environment"), 0, KEY_NOTIFY, &hEnvKey);
        RegOpenKeyExW(HKEY_LOCAL_MACHINE, toUTF16z(`SOFTWARE\Microsoft\Windows NT\CurrentVersion`), 0, KEY_NOTIFY, &hOsVerKey);

        HANDLE hEnvEvent = CreateEventW(null, TRUE, FALSE, null);
        HANDLE hOsEvent = CreateEventW(null, TRUE, FALSE, null);
        scope (exit)
        {
            if (hEnvEvent !is null) CloseHandle(hEnvEvent);
            if (hOsEvent !is null) CloseHandle(hOsEvent);
            if (hEnvKey !is null) RegCloseKey(hEnvKey);
            if (hOsVerKey !is null) RegCloseKey(hOsVerKey);
        }

        while (true)
        {
            runMonitorSweep(true, devcentrExe);

            HANDLE[2] waitHandles;
            DWORD handleCount = 0;
            if (hEnvKey !is null && hEnvEvent !is null)
            {
                ResetEvent(hEnvEvent);
                RegNotifyChangeKeyValue(hEnvKey, FALSE, REG_NOTIFY_CHANGE_LAST_SET, hEnvEvent, TRUE);
                waitHandles[handleCount++] = hEnvEvent;
            }
            if (hOsVerKey !is null && hOsEvent !is null)
            {
                ResetEvent(hOsEvent);
                RegNotifyChangeKeyValue(hOsVerKey, FALSE, REG_NOTIFY_CHANGE_LAST_SET, hOsEvent, TRUE);
                waitHandles[handleCount++] = hOsEvent;
            }

            if (handleCount > 0)
            {
                // Sleeps at 0% CPU until PATH changes, Windows Update bumps CurrentVersion/UBR, or interval expires!
                WaitForMultipleObjects(handleCount, waitHandles.ptr, FALSE, intervalSec * 1000);
            }
            else
            {
                Sleep(intervalSec * 1000);
            }
        }
    }
    else
    {
        import core.thread : Thread;
        import core.time : seconds;

        while (true)
        {
            runMonitorSweep(true, devcentrExe);
            Thread.sleep(intervalSec.seconds);
        }
    }
}

private string joinComma(string[] arr) pure @safe
{
    import std.array : join;
    return arr.join(", ");
}
