module modules.helpers.monitor;

import modules.helpers.model;
import modules.helpers.probes : currentOsBuildSignature;
import modules.helpers.registry;
import std.algorithm : canFind;
import std.datetime.systime : Clock;
import std.file : exists, mkdirRecurse, readText, rename, write;
import std.format : format;
import std.json : JSONType, JSONValue, parseJSON;
import std.path : buildPath, dirName;
import std.process : Config, environment, execute;
import std.string : replace, strip;

version (Windows)
{
    import core.sys.windows.windows : HRESULT, SUCCEEDED;
    pragma(lib, "shell32");
    pragma(lib, "advapi32");
    private extern (Windows) HRESULT SHQueryUserNotificationState(int* pquns);
}

/// A single transition-based notification ready to deliver (or deferred while fullscreen).
struct HelperNotification
{
    string helperId;
    string title;
    string message;
    string severity;         /// "damaged" | "alert" | "removed"
    string signature;        /// Deduplication fingerprint so unchanged defects never re-spam
    string deepLinkCommand;  /// e.g. `DevCentr.exe --mode=helpers --helper=explorer-path-fix`
}

/// Persisted state per helper for one-time transition deduplication.
struct PersistedHelperMemory
{
    string helperId;
    int lastHealth = cast(int) HelperHealth.available;
    bool wasInstalled = false;
    string notifiedSignature; /// Non-empty if current defect signature was already notified
}

/// Persisted monitor state file (`monitor-state.json`).
struct MonitorMemory
{
    PersistedHelperMemory[string] byId;
    HelperNotification[] pendingFullscreenQueue;
    string lastSweepIso;
}

/// Canonical directory for shared Helper Monitor state (`%LOCALAPPDATA%\DevCentr\helpers`).
string helpersStateDir()
{
    version (Windows)
    {
        string base = environment.get("LOCALAPPDATA", "");
        if (base.length == 0)
            base = environment.get("USERPROFILE", ".");
        return buildPath(base, "DevCentr", "helpers");
    }
    else
    {
        string home = environment.get("HOME", ".");
        return buildPath(home, ".local", "state", "devcentr", "helpers");
    }
}

string liveStatusFilePath() { return buildPath(helpersStateDir(), "live-status.json"); }
string monitorStateFilePath() { return buildPath(helpersStateDir(), "monitor-state.json"); }

/// Pure transition evaluator: detects newly surfaced latent defects or uninstalled/stopped helpers
/// without re-spamming unchanged defects. Clears dedupe once a helper returns to `healthy`.
HelperNotification[] evaluateHelperTransitions(
    ref MonitorMemory mem,
    const(HelperEntry)[] current,
    string devcentrExePath = "DevHome.exe"
) pure @safe
{
    HelperNotification[] newlyTriggered;

    foreach (h; current)
    {
        PersistedHelperMemory prev;
        bool hadPrev = (h.id in mem.byId) !is null;
        if (hadPrev)
            prev = mem.byId[h.id];

        string deepLink = format(`"%s" --mode=helpers --helper=%s`, devcentrExePath, h.id);

        if (h.health == HelperHealth.damaged || h.health == HelperHealth.alert)
        {
            string sig = format("%s:%d:%s", h.id, cast(int) h.health, h.problemSummary);
            if (prev.notifiedSignature != sig)
            {
                newlyTriggered ~= HelperNotification(
                    h.id,
                    h.title ~ (h.health == HelperHealth.damaged ? " needs immediate attention" : " alert"),
                    h.problemSummary.length ? h.problemSummary : ("Status changed to " ~ h.statusBadge),
                    h.health == HelperHealth.damaged ? "damaged" : "alert",
                    sig,
                    deepLink
                );
                prev.notifiedSignature = sig;
            }
        }
        else if (hadPrev && prev.wasInstalled && !h.installed)
        {
            // One-time notification when an installed helper (e.g. Explorer PATH Fix) is uninstalled
            string sig = format("%s:uninstalled", h.id);
            if (prev.notifiedSignature != sig)
            {
                newlyTriggered ~= HelperNotification(
                    h.id,
                    h.title ~ " was uninstalled",
                    "Previously installed helper is no longer detected. Open DevHome Helpers to verify or reinstall via PlayTime.",
                    "removed",
                    sig,
                    deepLink
                );
                prev.notifiedSignature = sig;
            }
        }
        else if (h.health == HelperHealth.healthy)
        {
            // Clear dedupe once healthy so any future regression notifies cleanly once
            prev.notifiedSignature = "";
        }

        prev.helperId = h.id;
        prev.lastHealth = cast(int) h.health;
        prev.wasInstalled = h.installed;
        mem.byId[h.id] = prev;
    }

    return newlyTriggered;
}

/// Evaluate transitions on independent System Conditions (e.g. PATH cliff crossing into warning/critical).
HelperNotification[] evaluateConditionTransitions(
    ref MonitorMemory mem,
    const(SystemCondition)[] conditions,
    string devcentrExePath = "DevHome.exe"
) pure @safe
{
    HelperNotification[] newlyTriggered;
    foreach (c; conditions)
    {
        string key = "condition:" ~ c.id;
        PersistedHelperMemory prev;
        if (key in mem.byId)
            prev = mem.byId[key];

        string targetHelper = c.remediationHelperIds.length ? c.remediationHelperIds[0] : "";
        string deepLink = targetHelper.length
            ? format(`"%s" --mode=helpers --helper=%s`, devcentrExePath, targetHelper)
            : format(`"%s" --mode=helpers`, devcentrExePath);

        if (c.severity == ConditionSeverity.critical || c.severity == ConditionSeverity.warning)
        {
            string sig = format("%s:%d:%s", key, cast(int) c.severity, c.badge);
            if (prev.notifiedSignature != sig)
            {
                newlyTriggered ~= HelperNotification(
                    targetHelper.length ? targetHelper : c.id,
                    c.title ~ " (" ~ c.badge ~ ")",
                    c.summary,
                    c.severity == ConditionSeverity.critical ? "damaged" : "alert",
                    sig,
                    deepLink
                );
                prev.notifiedSignature = sig;
            }
        }
        else if (c.severity == ConditionSeverity.ok || c.severity == ConditionSeverity.mitigated)
        {
            prev.notifiedSignature = "";
        }

        prev.helperId = key;
        prev.lastHealth = cast(int) c.severity;
        mem.byId[key] = prev;
    }
    return newlyTriggered;
}

/// Serialize full live System Conditions + Helper snapshot to JSONValue (consumed by DevCentr UI & standalone CLIs).
JSONValue helpersSnapshotToJson(
    const(HelperEntry)[] entries,
    string collectedAtIso,
    bool monitorRunning = true,
    const(SystemCondition)[] conditions = null,
    string osBuildSignature = ""
)
{
    JSONValue root = JSONValue.emptyObject;
    root["schemaVersion"] = "2.0.0";
    root["collectedAtIso"] = collectedAtIso;
    root["osBuildSignature"] = osBuildSignature.length ? osBuildSignature : currentOsBuildSignature();
    root["monitorRunning"] = monitorRunning;
    root["attentionCount"] = cast(long) (countAttentionHelpers(entries) + countAttentionConditions(conditions));
    root["helperAttentionCount"] = cast(long) countAttentionHelpers(entries);
    root["conditionAttentionCount"] = cast(long) countAttentionConditions(conditions);

    JSONValue[] condArr;
    foreach (c; conditions)
    {
        JSONValue co = JSONValue.emptyObject;
        co["id"] = c.id;
        co["title"] = c.title;
        co["severity"] = cast(int) c.severity;
        co["badge"] = c.badge;
        co["summary"] = c.summary;
        co["detail"] = c.detail;
        co["fallbackAction"] = c.fallbackAction;
        co["docsUrl"] = c.docsUrl;
        JSONValue[] rems;
        foreach (r; c.remediationHelperIds) rems ~= JSONValue(r);
        co["remediationHelperIds"] = JSONValue(rems);
        condArr ~= co;
    }
    root["conditions"] = JSONValue(condArr);

    JSONValue[] arr;
    foreach (e; entries)
    {
        JSONValue o = JSONValue.emptyObject;
        o["id"] = e.id;
        o["title"] = e.title;
        o["shortDescription"] = e.shortDescription;
        o["health"] = cast(int) e.health;
        o["statusBadge"] = e.statusBadge;
        o["problemSummary"] = e.problemSummary;
        o["installed"] = e.installed;
        o["enabled"] = e.enabled;
        o["supportsToggle"] = e.supportsToggle;
        o["playtimePlaybook"] = e.playtimePlaybook;
        o["docsUrl"] = e.docsUrl;
        o["issueRepoUrl"] = e.issueRepoUrl;
        o["verificationKind"] = cast(string) e.verificationKind;
        o["verificationState"] = cast(string) e.verificationState;
        o["verificationSummary"] = e.verificationSummary;
        o["attestedOsBuild"] = e.attestedOsBuild;

        JSONValue[] surfaces;
        if (e.surfaces.length > 0)
            foreach (sf; e.surfaces) surfaces ~= JSONValue(sf);
        else
            surfaces ~= JSONValue("devcentr");
        o["surfaces"] = JSONValue(surfaces);

        JSONValue[] layers;
        foreach (l; e.taxonomy.layers) layers ~= JSONValue(l);
        o["layers"] = JSONValue(layers);

        JSONValue[] runtimes;
        foreach (r; e.taxonomy.runtimes) runtimes ~= JSONValue(cast(string) r);
        o["runtimes"] = JSONValue(runtimes);

        JSONValue[] roles;
        foreach (rl; e.taxonomy.roles) roles ~= JSONValue(cast(string) rl);
        o["roles"] = JSONValue(roles);

        JSONValue[] audit;
        foreach (a; e.auditDetails) audit ~= JSONValue(a);
        o["auditDetails"] = JSONValue(audit);
        arr ~= o;
    }
    root["helpers"] = JSONValue(arr);
    return root;
}

/// Atomically write live-status.json so UIs never read partial JSON.
void writeLiveStatusSnapshot(
    const(HelperEntry)[] entries,
    bool monitorRunning = true,
    string pathOverride = "",
    const(SystemCondition)[] conditions = null
)
{
    string path = pathOverride.length ? pathOverride : liveStatusFilePath();
    mkdirRecurse(dirName(path));
    string tmp = path ~ ".tmp";
    auto j = helpersSnapshotToJson(entries, Clock.currTime().toISOExtString(), monitorRunning, conditions, currentOsBuildSignature());
    write(tmp, j.toPrettyString());
    rename(tmp, path);
}

/// Load persisted MonitorMemory from disk.
MonitorMemory loadMonitorMemory(string pathOverride = "")
{
    MonitorMemory mem;
    string path = pathOverride.length ? pathOverride : monitorStateFilePath();
    if (!exists(path))
        return mem;
    try
    {
        auto root = parseJSON(readText(path));
        if ("lastSweepIso" in root && root["lastSweepIso"].type == JSONType.string)
            mem.lastSweepIso = root["lastSweepIso"].str;
        if ("helpers" in root && root["helpers"].type == JSONType.object)
        {
            foreach (k, v; root["helpers"].object)
            {
                PersistedHelperMemory p;
                p.helperId = k;
                if ("lastHealth" in v && v["lastHealth"].type == JSONType.integer)
                    p.lastHealth = cast(int) v["lastHealth"].integer;
                if ("wasInstalled" in v)
                    p.wasInstalled = (v["wasInstalled"].type == JSONType.true_);
                if ("notifiedSignature" in v && v["notifiedSignature"].type == JSONType.string)
                    p.notifiedSignature = v["notifiedSignature"].str;
                mem.byId[k] = p;
            }
        }
        if ("pendingFullscreenQueue" in root && root["pendingFullscreenQueue"].type == JSONType.array)
        {
            foreach (n; root["pendingFullscreenQueue"].array)
            {
                mem.pendingFullscreenQueue ~= HelperNotification(
                    n["helperId"].str,
                    n["title"].str,
                    n["message"].str,
                    n["severity"].str,
                    n["signature"].str,
                    n["deepLinkCommand"].str
                );
            }
        }
    }
    catch (Exception)
    {
    }
    return mem;
}

/// Save persisted MonitorMemory atomically.
void saveMonitorMemory(const ref MonitorMemory mem, string pathOverride = "")
{
    string path = pathOverride.length ? pathOverride : monitorStateFilePath();
    mkdirRecurse(dirName(path));

    JSONValue root = JSONValue.emptyObject;
    root["lastSweepIso"] = Clock.currTime().toISOExtString();

    JSONValue byIdObj = JSONValue.emptyObject;
    foreach (k, p; mem.byId)
    {
        JSONValue o = JSONValue.emptyObject;
        o["lastHealth"] = p.lastHealth;
        o["wasInstalled"] = p.wasInstalled;
        o["notifiedSignature"] = p.notifiedSignature;
        byIdObj[k] = o;
    }
    root["helpers"] = byIdObj;

    JSONValue[] q;
    foreach (n; mem.pendingFullscreenQueue)
    {
        JSONValue o = JSONValue.emptyObject;
        o["helperId"] = n.helperId;
        o["title"] = n.title;
        o["message"] = n.message;
        o["severity"] = n.severity;
        o["signature"] = n.signature;
        o["deepLinkCommand"] = n.deepLinkCommand;
        q ~= o;
    }
    root["pendingFullscreenQueue"] = JSONValue(q);

    string tmp = path ~ ".tmp";
    write(tmp, root.toPrettyString());
    rename(tmp, path);
}

/// Query Windows user notification state (respects fullscreen games, D3D apps, and presentation mode).
string queryUserNotificationStateName(out bool acceptsNow)
{
    version (Windows)
    {
        int state = 0;
        HRESULT hr = SHQueryUserNotificationState(&state);
        if (!SUCCEEDED(hr))
        {
            acceptsNow = true;
            return "UNKNOWN";
        }
        switch (state)
        {
        case 1:
            acceptsNow = false;
            return "QUNS_NOT_PRESENT";
        case 2:
            acceptsNow = false;
            return "QUNS_BUSY";
        case 3:
            acceptsNow = false;
            return "QUNS_RUNNING_D3D_FULL_SCREEN";
        case 4:
            acceptsNow = false;
            return "QUNS_PRESENTATION_MODE";
        case 5:
            acceptsNow = true;
            return "QUNS_ACCEPTS_NOTIFICATIONS";
        case 6:
            acceptsNow = false;
            return "QUNS_QUIET_TIME";
        case 7:
            acceptsNow = true;
            return "QUNS_APP";
        default:
            acceptsNow = true;
            return format("QUNS_%d", state);
        }
    }
    else
    {
        acceptsNow = true;
        return "NON_WINDOWS_OK";
    }
}

/// Emit a non-disruptive native Windows Toast notification (respects Focus Assist; never steals focus).
bool emitNativeToastNotification(const ref HelperNotification n)
{
    version (Windows)
    {
        string escTitle = n.title.replace("'", "''").replace("&", "&amp;").replace("<", "&lt;");
        string escMsg = n.message.replace("'", "''").replace("&", "&amp;").replace("<", "&lt;");
        string script = format(
            `[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null; ` ~
            `[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null; ` ~
            `$xml = New-Object Windows.Data.Xml.Dom.XmlDocument; ` ~
            `$xml.LoadXml('<toast launch="vibrato-helper:%s"><visual><binding template="ToastGeneric"><text>%s</text><text>%s</text><text placement="attribution">Open DevHome -&gt; Helpers</text></binding></visual></toast>'); ` ~
            `$toast = New-Object Windows.UI.Notifications.ToastNotification $xml; ` ~
            `[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('DevHome').Show($toast)`,
            n.helperId, escTitle, escMsg
        );
        try
        {
            auto r = execute(["powershell", "-NoProfile", "-WindowStyle", "Hidden", "-Command", script], null, Config.suppressConsole);
            return r.status == 0;
        }
        catch (Exception)
        {
            return false;
        }
    }
    else
    {
        return false;
    }
}

/// Run a single monitor sweep: collect live helper states, write `live-status.json`,
/// evaluate transitions, and deliver or fullscreen-defer notifications.
HelperNotification[] runMonitorSweep(bool deliverToasts, string devcentrExePath = "DevHome.exe")
{
    auto conditions = collectSystemConditions();
    auto entries = collectAllHelpers();
    writeLiveStatusSnapshot(entries, true, "", conditions);

    auto mem = loadMonitorMemory();
    auto triggered = evaluateConditionTransitions(mem, conditions, devcentrExePath);
    triggered ~= evaluateHelperTransitions(mem, entries, devcentrExePath);

    // Enqueue newly triggered notifications
    foreach (t; triggered)
        mem.pendingFullscreenQueue ~= t;

    HelperNotification[] delivered;
    if (deliverToasts && mem.pendingFullscreenQueue.length > 0)
    {
        bool okToShow = false;
        queryUserNotificationStateName(okToShow);
        if (okToShow)
        {
            foreach (n; mem.pendingFullscreenQueue)
            {
                emitNativeToastNotification(n);
                delivered ~= n;
            }
            mem.pendingFullscreenQueue = [];
        }
    }
    else if (!deliverToasts)
    {
        // Dry-run check mode: keep queue clear after recording dedupe state
        delivered = triggered;
        mem.pendingFullscreenQueue = [];
    }

    saveMonitorMemory(mem);
    return delivered;
}

unittest
{
    MonitorMemory mem;
    HelperEntry h;
    h.id = "explorer-path-fix";
    h.title = "Explorer PATH Fix";
    h.installed = false;
    h.health = HelperHealth.damaged;
    h.statusBadge = "DAMAGED";
    h.problemSummary = "User PATH dropped at 4095 chars";

    // 1st sweep: latent defect triggers ONE notification
    auto n1 = evaluateHelperTransitions(mem, [h]);
    assert(n1.length == 1);
    assert(n1[0].severity == "damaged");

    // 2nd sweep with unchanged defect: ZERO spam!
    auto n2 = evaluateHelperTransitions(mem, [h]);
    assert(n2.length == 0);

    // 3rd sweep: user installs & activates fix -> healthy clears dedupe
    h.installed = true;
    h.health = HelperHealth.healthy;
    h.statusBadge = "RUNNING";
    h.problemSummary = "";
    auto n3 = evaluateHelperTransitions(mem, [h]);
    assert(n3.length == 0);

    // 4th sweep: user uninstalls fix -> triggers one-time removal notification
    h.installed = false;
    h.health = HelperHealth.available;
    h.statusBadge = "AVAILABLE";
    auto n4 = evaluateHelperTransitions(mem, [h]);
    assert(n4.length == 1);
    assert(n4[0].severity == "removed");
}
