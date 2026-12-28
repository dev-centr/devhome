/**
 * Read-only live notification reader for DevCentr PkgPublish WinGet PR overflow queue.
 * Reads `%LOCALAPPDATA%\DevCentr\PkgPublish\winget-live-status.json` with zero network
 * or subprocess calls so DevHome's main UI renders instantly.
 */
module modules.infra.pkgpublish_notify;

import std.file : exists, readText;
import std.format : format;
import std.json;
import std.path : buildPath;
import std.process : Config, environment, spawnProcess;

struct PkgPublishLiveNotification
{
    bool valid;
    uint openPrCount;
    uint maxConcurrent = 15;
    uint availableSlots;
    uint queuedCount;
    uint blockedCount;
    uint triggeredCount;
    bool daemonRunning;
    string nextWingetId;
    string nextVersion;
    string nextScheduledFor;
    string lastTriggerWingetId;
    string lastTriggerAt;
    bool lastTriggerOk;
    string calendarPath;
    string updatedAt;
}

string pkgPublishLiveStatusPath() @trusted
{
    version (Windows)
    {
        auto la = environment.get("LOCALAPPDATA", "");
        if (!la.length)
            la = buildPath(environment.get("USERPROFILE", "."), "AppData", "Local");
        return buildPath(la, "DevCentr", "PkgPublish", "winget-live-status.json");
    }
    else
    {
        auto home = environment.get("HOME", ".");
        return buildPath(home, ".local", "state", "devcentr", "pkgpublish", "winget-live-status.json");
    }
}

private string jStr(const ref JSONValue obj, string key, string fallback = "") @trusted
{
    if (obj.type != JSONType.object)
        return fallback;
    if (auto p = key in obj)
        if (p.type == JSONType.string)
            return p.str;
    return fallback;
}

private uint jUint(const ref JSONValue obj, string key, uint fallback = 0) @trusted
{
    if (obj.type != JSONType.object)
        return fallback;
    if (auto p = key in obj)
    {
        if (p.type == JSONType.integer && p.integer >= 0)
            return cast(uint) p.integer;
        if (p.type == JSONType.uinteger)
            return cast(uint) p.uinteger;
    }
    return fallback;
}

private bool jBool(const ref JSONValue obj, string key, bool fallback = false) @trusted
{
    if (obj.type != JSONType.object)
        return fallback;
    if (auto p = key in obj)
    {
        if (p.type == JSONType.true_)
            return true;
        if (p.type == JSONType.false_)
            return false;
    }
    return fallback;
}

PkgPublishLiveNotification parsePkgPublishLiveStatusJson(string jsonText) @trusted
{
    PkgPublishLiveNotification st;
    if (!jsonText.length)
        return st;
    try
    {
        auto root = parseJSON(jsonText);
        if (root.type != JSONType.object)
            return st;
        st.openPrCount = jUint(root, "openPrCount", 0);
        st.maxConcurrent = jUint(root, "maxConcurrent", 15);
        st.availableSlots = jUint(root, "availableSlots", 0);
        st.queuedCount = jUint(root, "queuedCount", 0);
        st.blockedCount = jUint(root, "blockedCount", 0);
        st.triggeredCount = jUint(root, "triggeredCount", 0);
        st.daemonRunning = jBool(root, "daemonRunning", false);
        st.calendarPath = jStr(root, "calendarPath");
        st.updatedAt = jStr(root, "updatedAt");
        if (auto nx = "nextCandidate" in root)
        {
            if (nx.type == JSONType.object)
            {
                st.nextWingetId = jStr(*nx, "wingetId");
                st.nextVersion = jStr(*nx, "version");
                st.nextScheduledFor = jStr(*nx, "scheduledFor");
            }
        }
        if (auto lt = "lastTrigger" in root)
        {
            if (lt.type == JSONType.object)
            {
                st.lastTriggerWingetId = jStr(*lt, "wingetId");
                st.lastTriggerAt = jStr(*lt, "triggeredAt");
                st.lastTriggerOk = jBool(*lt, "ok", false);
            }
        }
        st.valid = true;
    }
    catch (Exception)
    {
    }
    return st;
}

PkgPublishLiveNotification loadPkgPublishLiveStatus(string path = "") @trusted
{
    if (!path.length)
        path = pkgPublishLiveStatusPath();
    if (!exists(path))
        return PkgPublishLiveNotification.init;
    try
        return parsePkgPublishLiveStatusJson(readText(path));
    catch (Exception)
        return PkgPublishLiveNotification.init;
}

uint totalPendingPkgPublish(const ref PkgPublishLiveNotification st) @safe pure nothrow
{
    return st.queuedCount + st.blockedCount;
}

bool shouldShowPkgPublishBanner(const ref PkgPublishLiveNotification st) @safe pure nothrow
{
    return st.valid && (totalPendingPkgPublish(st) > 0 || (st.availableSlots > 0 && st.triggeredCount > 0));
}

string pkgPublishBannerHeadline(const ref PkgPublishLiveNotification st) @trusted
{
    const pending = totalPendingPkgPublish(st);
    if (st.availableSlots > 0 && pending > 0)
    {
        if (st.nextWingetId.length)
            return format("WinGet slot open (%u/%u PRs) · Ready to submit %s v%s (%u queued)",
                st.openPrCount, st.maxConcurrent, st.nextWingetId, st.nextVersion, pending);
        return format("WinGet slot open (%u/%u PRs) · %u package(s) queued",
            st.openPrCount, st.maxConcurrent, pending);
    }
    if (pending > 0)
    {
        if (st.nextWingetId.length && st.nextScheduledFor.length)
            return format("WinGet Queue: %u pending (%u/%u PRs open) · Next: %s (~%s)",
                pending, st.openPrCount, st.maxConcurrent, st.nextWingetId, st.nextScheduledFor);
        return format("WinGet Queue: %u pending (%u/%u PRs open on microsoft/winget-pkgs)",
            pending, st.openPrCount, st.maxConcurrent);
    }
    return format("WinGet Queue: %u/%u PRs open", st.openPrCount, st.maxConcurrent);
}

string pkgPublishTileBadge(const ref PkgPublishLiveNotification st) @trusted
{
    if (!st.valid)
        return "";
    const pending = totalPendingPkgPublish(st);
    if (st.availableSlots > 0 && pending > 0)
        return "Slot open!";
    if (pending > 0)
        return format("%u queued", pending);
    return "";
}

void triggerPkgPublishNextDetached(string pkgPublishExe) @trusted
{
    if (!pkgPublishExe.length)
        return;
    try
        spawnProcess([pkgPublishExe, "queue", "trigger"], null, Config.suppressConsole | Config.detached);
    catch (Exception)
    {
    }
}

unittest
{
    const openJson = `{
        "openPrCount": 14,
        "maxConcurrent": 15,
        "availableSlots": 1,
        "queuedCount": 5,
        "blockedCount": 0,
        "daemonRunning": true,
        "nextCandidate": {"wingetId": "DevCentr.RepoDrive", "version": "0.3.0", "scheduledFor": "2026-12-28"},
        "lastTrigger": {"wingetId": "", "triggeredAt": "", "ok": false},
        "calendarPath": "C:\\tmp\\winget-schedule.ics"
    }`;
    auto st = parsePkgPublishLiveStatusJson(openJson);
    assert(st.valid);
    assert(shouldShowPkgPublishBanner(st));
    assert(pkgPublishTileBadge(st) == "Slot open!");
    assert(pkgPublishBannerHeadline(st).length > 0);

    const fullJson = `{"openPrCount":16,"maxConcurrent":15,"availableSlots":0,"queuedCount":3,"blockedCount":1}`;
    auto sf = parsePkgPublishLiveStatusJson(fullJson);
    assert(sf.valid);
    assert(pkgPublishTileBadge(sf) == "4 queued");

    const bad = parsePkgPublishLiveStatusJson("{not-json");
    assert(!bad.valid);
    assert(!shouldShowPkgPublishBanner(bad));
    assert(pkgPublishTileBadge(bad) == "");
}
