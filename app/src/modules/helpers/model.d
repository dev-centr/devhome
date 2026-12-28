module modules.helpers.model;

import std.algorithm : canFind, sort, startsWith;
import std.array : split;
import std.string : strip, toLower;

/// Live operational health of a Helper itself (separate from underlying OS/system conditions).
enum HelperHealth : int
{
    damaged = 0,    /// Helper itself is broken, crashing, or failed behavioral verification
    alert = 1,      /// Helper is incompatible, stale, or needs re-verification after an OS update
    inactive = 2,   /// Installed but currently stopped or disabled
    healthy = 3,    /// Running / active and passing checks
    available = 4,  /// Not installed yet (installable via PlayTime / WinGet)
}

/// Severity of an underlying System Condition / OS Flaw (decoupled from whether any fix Helper is installed).
enum ConditionSeverity : int
{
    critical = 0,   /// Active breakage right now (e.g. User PATH being silently dropped > 4,094 chars)
    warning = 1,    /// Approaching a known breaking threshold (e.g. PATH at 3,500–4,094 chars)
    advisory = 2,   /// Latent OS flaw present; proactive protection optional
    mitigated = 3,  /// Threshold exceeded, actively mitigated by a verified Helper
    ok = 4,         /// Healthy / well below thresholds
}

/// How a Helper's real-world behavior is verified (Evidence Tiers 2–4).
enum VerificationKind : string
{
    automatedBehavioral = "automated_behavioral", /// Tier 3: isolated self-test or live effect verification
    automatedStructural = "automated_structural", /// Tier 2: binary/API/symbol/contract inspection
    humanVisual = "human_visual",                 /// Tier 4: human visual confirmation bound to OS build
}

/// Current verification confidence for a Helper on this exact OS build.
enum VerificationState : string
{
    verified = "verified",               /// Behavioral self-test or human attestation passed on current OS build
    structuralOnly = "structural_only",  /// Structural compat check passed; behavioral proof not yet run
    needsRecheck = "needs_recheck",      /// Previously verified, but OS build/UBR changed since then
    failed = "failed",                   /// Behavioral self-test, compat check, or human attestation failed
    unverified = "unverified",           /// No verification recorded yet
}

/// An observed System Condition / Flaw (separate from Helper operational status).
/// Even if a fix Helper is incompatible on a future OS, the condition still reports cleanly with fallback guidance.
struct SystemCondition
{
    string id;                      /// e.g. "windows-path-cliff"
    string title;                   /// e.g. "Windows Explorer 4,094-Char PATH Cliff"
    ConditionSeverity severity = ConditionSeverity.ok;
    string badge;                   /// e.g. "CRITICAL", "WARNING", "MITIGATED", "ADVISORY", "OK"
    string summary;                 /// 1-line live finding
    string detail;                  /// Technical explanation
    string[] remediationHelperIds;  /// Helper IDs that can mitigate this condition (e.g. ["explorer-path-fix"])
    string fallbackAction;          /// Non-hook fallback (e.g. FreeCLI CLI Shims / prune PATH)
    string docsUrl;
}

/// Composable Axis 2: Execution model / lifecycle (*how* a Helper runs).
enum HelperRuntime : string
{
    daemon = "daemon",      /// Long-running background process
    hook = "hook",          /// In-process or event-driven intercept (Explorer IAT, git hook)
    watcher = "watcher",    /// Periodic or live telemetry monitor
    static_ = "static",     /// Zero-runtime declarative shim / config artifact
}

/// Composable Axis 3: Purpose / job (*what* a Helper does for the user).
enum HelperRole : string
{
    fix = "fix",                 /// Mitigates an OS or platform defect
    guard = "guard",             /// Prevents bad state or regressions
    sync = "sync",               /// Keeps rules, repos, or state aligned
    coordinator = "coordinator", /// Serializes or orchestrates multi-step work
    diagnostics = "diagnostics", /// Observes, measures, and explains health/performance
}

/// 3-axis Helper typology combining:
///   1. Hierarchical `layers` (where it operates: e.g. `system/os`, `system/desktop`, `system/shell`,
///      `workspace/git`, `workspace/rules`, `workspace/install`, `network/local-http`, `network/web`, `app/ide`)
///   2. Composable `runtimes` (`daemon`, `hook`, `watcher`, `static`)
///   3. Composable `roles` (`fix`, `guard`, `sync`, `coordinator`, `diagnostics`)
struct HelperTaxonomy
{
    string[] layers;          /// Hierarchical slash-separated paths (e.g. "system/os", "network/local-http")
    HelperRuntime[] runtimes; /// Composable execution models
    HelperRole[] roles;       /// Composable user-facing roles

    string[] allTagTokens() const pure @safe
    {
        string[] tags;
        foreach (l; layers) tags ~= l;
        foreach (r; runtimes) tags ~= cast(string) r;
        foreach (rl; roles) tags ~= cast(string) rl;
        return tags;
    }

    bool matchesToken(string rawToken) const pure @safe
    {
        string t = rawToken.strip().toLower();
        if (t.length == 0) return true;
        foreach (l; layers)
        {
            string ll = l.toLower();
            if (ll == t || ll.startsWith(t ~ "/"))
                return true;
        }
        foreach (r; runtimes)
        {
            if ((cast(string) r).toLower() == t)
                return true;
        }
        foreach (rl; roles)
        {
            if ((cast(string) rl).toLower() == t)
                return true;
        }
        return false;
    }
}

/// One card on DevCentr's full-page Helpers status & audit board.
struct HelperEntry
{
    string id;
    string title;
    string[] surfaces;          /// Manager surfaces that expose this helper (e.g. ["devcentr"], ["devcentr", "freecli"]).
    HelperTaxonomy taxonomy;
    string shortDescription;    /// 1-2 sentence human summary
    HelperHealth health = HelperHealth.available;
    string statusBadge;         /// Helper's own state: "RUNNING", "STOPPED", "AVAILABLE", "INCOMPATIBLE", "DAMAGED"
    string problemSummary;      /// Non-empty when the Helper itself is broken, stale, or incompatible
    string[] auditDetails;      /// Structured diagnostic lines for the Details audit view
    bool installed = false;
    bool enabled = false;
    bool supportsToggle = false;
    string playtimePlaybook;    /// PlayTime (.cmk) playbook for install/resume/retry
    string docsUrl;
    string issueRepoUrl;        /// GitHub repo URL for pre-filled compatibility issue reports (e.g. https://github.com/dev-centr/pathman)

    // Decoupled Probe & Verification metadata (Helper Probe Contract)
    VerificationKind verificationKind = VerificationKind.automatedStructural;
    VerificationState verificationState = VerificationState.unverified;
    string verificationSummary; /// e.g. "Verified behavior on 26300.10075" or "Needs visual recheck"
    string attestedOsBuild;     /// OS build signature at last behavioral/visual verification
    string[] compatCommand;     /// Delegate command for Tier-2 compat check (built-in CLI or script/PlayTime)
    string[] verifyCommand;     /// Delegate command for Tier-3 behavioral self-test
    string visualCheckPrompt;   /// Guided human verification prompt for `human_visual` helpers
}

/// Space-separated AND search across title, description, problem summary, AND hierarchical/composable tags.
bool matchesHelperQuery(const ref HelperEntry entry, string rawQuery) pure @safe
{
    string q = rawQuery.strip().toLower();
    if (q.length == 0) return true;

    foreach (tok; q.split(" "))
    {
        string t = tok.strip();
        if (t.length == 0) continue;
        bool hit = entry.taxonomy.matchesToken(t)
            || entry.title.toLower().canFind(t)
            || entry.shortDescription.toLower().canFind(t)
            || entry.problemSummary.toLower().canFind(t)
            || entry.statusBadge.toLower().canFind(t)
            || entry.verificationSummary.toLower().canFind(t);
        if (!hit) return false;
    }
    return true;
}

/// Sort helpers so damaged and alerted items always pin to the top, followed by installed then available.
void sortHelpersByUrgency(HelperEntry[] entries) pure @safe
{
    entries.sort!((a, b) {
        if (a.health != b.health)
            return cast(int) a.health < cast(int) b.health;
        return a.title < b.title;
    });
}

/// Sort system conditions by severity (critical -> warning -> advisory -> mitigated -> ok).
void sortConditionsBySeverity(SystemCondition[] conditions) pure @safe
{
    conditions.sort!((a, b) {
        if (a.severity != b.severity)
            return cast(int) a.severity < cast(int) b.severity;
        return a.title < b.title;
    });
}

/// Count helpers that are currently damaged or alerted.
size_t countAttentionHelpers(const(HelperEntry)[] entries) pure nothrow @safe
{
    size_t n = 0;
    foreach (e; entries)
    {
        if (e.health == HelperHealth.damaged || e.health == HelperHealth.alert)
            n++;
    }
    return n;
}

/// Count system conditions that are currently critical or warning.
size_t countAttentionConditions(const(SystemCondition)[] conditions) pure nothrow @safe
{
    size_t n = 0;
    foreach (c; conditions)
    {
        if (c.severity == ConditionSeverity.critical || c.severity == ConditionSeverity.warning)
            n++;
    }
    return n;
}

/// Returns true if a Helper belongs on the given manager surface (empty `surfaces` defaults to `["devcentr"]`).
bool matchesSurface(const ref HelperEntry entry, string surface) pure @safe
{
    string target = surface.strip().toLower();
    if (target.length == 0)
        return true;
    if (entry.surfaces.length == 0)
        return target == "devcentr";
    foreach (s; entry.surfaces)
        if (s.strip().toLower() == target)
            return true;
    return false;
}

unittest
{
    HelperEntry sysFix;
    sysFix.id = "explorer-path-fix";
    sysFix.title = "Explorer PATH Fix";
    sysFix.surfaces = ["devcentr", "freecli"];
    sysFix.taxonomy = HelperTaxonomy(["system/os"], [HelperRuntime.hook, HelperRuntime.watcher], [HelperRole.fix]);
    sysFix.health = HelperHealth.available;
    sysFix.verificationKind = VerificationKind.automatedBehavioral;
    sysFix.verificationState = VerificationState.structuralOnly;

    HelperEntry webDaemon;
    webDaemon.id = "web-svc";
    webDaemon.title = "Local API Service";
    webDaemon.taxonomy = HelperTaxonomy(["network/local-http"], [HelperRuntime.daemon], [HelperRole.coordinator]);
    webDaemon.health = HelperHealth.healthy;

    assert(matchesSurface(sysFix, "devcentr"));
    assert(matchesSurface(sysFix, "freecli"));
    assert(matchesSurface(webDaemon, "devcentr"));
    assert(!matchesSurface(webDaemon, "freecli"));

    assert(matchesHelperQuery(sysFix, "system"));
    assert(matchesHelperQuery(sysFix, "system/os"));
    assert(matchesHelperQuery(sysFix, "system hook"));
    assert(!matchesHelperQuery(sysFix, "system daemon"));
    assert(matchesHelperQuery(webDaemon, "network daemon"));
    assert(!matchesHelperQuery(webDaemon, "system daemon"));

    SystemCondition c1 = SystemCondition("windows-path-cliff", "PATH Cliff", ConditionSeverity.warning, "WARNING");
    SystemCondition c2 = SystemCondition("ok-cond", "Clean", ConditionSeverity.ok, "OK");
    auto conds = [c2, c1];
    sortConditionsBySeverity(conds);
    assert(conds[0].id == "windows-path-cliff");
    assert(countAttentionConditions(conds) == 1);
}
