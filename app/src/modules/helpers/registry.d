module modules.helpers.registry;

import modules.helpers.model;
import modules.helpers.probes : applyPersistedVerification, currentOsBuildSignature, loadAttestations;
import modules.helpers.scm_adapter : WatchedServiceSpec, probeWindowsService;
import modules.storage.volume : formatBytes, loadCachedStorageSummary, loadStorageThresholds,
    probeVolumeUsage, StorageSeverity;
import modules.system_overview.windows_path_setup : probeWindowsPathSetup, WindowsPathSetupStatus;
import std.algorithm : canFind;
import std.array : join;
import std.datetime.systime : Clock, SysTime;
import std.file : exists, readText, thisExePath;
import std.format : format;
import std.json : JSONType, parseJSON;
import std.path : buildPath, dirName;
import std.process : Config, environment, execute;
import std.string : strip, toLower;

/// Collect live operational status for all known system Helpers (separate from OS System Conditions).
HelperEntry[] collectAllHelpers()
{
    auto attestations = loadAttestations();
    string osBuild = currentOsBuildSignature();

    HelperEntry[] items;
    items ~= probeExplorerPathFixHelper();
    items ~= probeEnvReloadHelper();
    items ~= probeEncodingGuardHelper();
    items ~= probeHiveWatchHelper();
    items ~= probeRulesDaemonHelper();
    items ~= probeInstallCoordinatorHelper();
    items ~= probePerfalyzerHelper();

    foreach (ref item; items)
        applyPersistedVerification(item, attestations, osBuild);

    sortHelpersByUrgency(items);
    return items;
}

/// Collect independent System Conditions / Flaws (decoupled from whether a fix Helper is installed or compatible).
SystemCondition[] collectSystemConditions()
{
    SystemCondition[] conds;
    version (Windows)
    {
        auto st = probeWindowsPathSetup();
        SystemCondition c;
        c.id = "windows-path-cliff";
        c.title = "Windows Explorer 4,094-Char PATH Cliff";
        c.remediationHelperIds = ["explorer-path-fix", "env-reload"];
        c.fallbackAction = "Migrate CLI tools to FreeCLI CLI Shims (~/.local/bin) via `ibex shim` or prune stale PATH entries.";
        c.docsUrl = "https://docs.devcentr.org/general-knowledge/reference/windows-path-truncation/";

        if ((st.combinedLength > 4094 || st.droppedUserEntries > 0) && !st.hookActive)
        {
            c.severity = ConditionSeverity.critical;
            c.badge = "CRITICAL";
            c.summary = format("Windows Explorer is dropping User PATH (%d / 4,094 chars; %d User entries lost).",
                st.combinedLength, st.droppedUserEntries);
            c.detail = "Windows shell32!BuildEnvironmentPath silently skips User PATH once Machine + User PATH hits 4,095 characters. Install Explorer PATH Fix (if compatible) or reclaim headroom with CLI Shims.";
        }
        else if (st.combinedLength > 4094 && st.hookActive)
        {
            c.severity = ConditionSeverity.mitigated;
            c.badge = "MITIGATED";
            c.summary = format("Combined Registry PATH (%d chars) exceeds 4,094 — actively mitigated by Explorer PATH Fix.",
                st.combinedLength);
            c.detail = "Explorer's process PATH is protected up to 32,767 characters. Legacy tools (setx, sysdm.cpl) still truncate lower; keep adopting CLI Shims long-term.";
        }
        else if (st.combinedLength >= 3500 && !st.hookActive)
        {
            c.severity = ConditionSeverity.warning;
            c.badge = "WARNING";
            c.summary = format("Combined Registry PATH (%d / 4,094 chars) has only %d chars left before silent User PATH drop.",
                st.combinedLength, 4094 - st.combinedLength);
            c.detail = "This is a Windows OS defect independent of Helper health. Enable Explorer PATH Fix proactively or migrate long WinGet/tool folders to CLI Shims.";
        }
        else
        {
            c.severity = ConditionSeverity.advisory;
            c.badge = "ADVISORY";
            c.summary = format("Combined Registry PATH is healthy (%d / 4,094 chars); Windows still carries the latent 4,094-char cliff.",
                st.combinedLength);
            c.detail = "No immediate action required. Explorer PATH Fix is available proactively if your PATH grows near 3,500+ chars.";
        }
        conds ~= c;
    }

    // Independent condition: workspace drive capacity & stale build-cache pressure.
    {
        string userHome = environment.get("USERPROFILE", "");
        if (!userHome.length)
            userHome = environment.get("HOME", ".");
        string dataRoot = buildPath(userHome, ".dev-center");
        string codeRoot = environment.get("CODE_ROOT", "");
        if (!codeRoot.length)
        {
            version (Windows)
                codeRoot = `Z:\code`;
            else
                codeRoot = buildPath(userHome, "code");
        }
        auto storageThresholds = loadStorageThresholds(dataRoot);
        auto vol = probeVolumeUsage(codeRoot, storageThresholds);
        if (vol.valid)
        {
            auto cached = loadCachedStorageSummary(dataRoot);
            SystemCondition sc;
            sc.id = "workspace-disk-space";
            sc.title = "Workspace Drive & Build Cache Pressure";
            sc.fallbackAction = "Open DevHome Storage to inspect ecosystem build caches, stale worktrees, legacy package stores, and Recycle Bin.";
            sc.docsUrl = "https://docs.devcentr.org/";

            if (vol.severity == StorageSeverity.critical || (storageThresholds.warningsEnabled && cached.criticalCount > 0))
            {
                sc.severity = ConditionSeverity.critical;
                sc.badge = "CRITICAL";
            }
            else if (vol.severity == StorageSeverity.warning || (storageThresholds.warningsEnabled && cached.warningCount > 0))
            {
                sc.severity = ConditionSeverity.warning;
                sc.badge = "WARNING";
            }
            else
            {
                sc.severity = ConditionSeverity.ok;
                sc.badge = "OK";
            }

            if (cached.available)
            {
                sc.summary = format("Drive %s is %.1f%% full (%s free) — %d alert(s), %s reclaimable.",
                    vol.volumeRoot, vol.usedPercent, formatBytes(vol.freeBytes),
                    cached.warningCount + cached.criticalCount, formatBytes(cached.totalReclaimableBytes));
            }
            else
            {
                sc.summary = format("Drive %s is %.1f%% full (%s free of %s). Run a DevHome Storage scan for ecosystem breakdown.",
                    vol.volumeRoot, vol.usedPercent, formatBytes(vol.freeBytes), formatBytes(vol.totalBytes));
            }
            sc.detail = format("Thresholds: drive warn >= %u%% / crit >= %u%%, stale artifacts >= %s & idle >= %ud.",
                storageThresholds.driveWarnPercent, storageThresholds.driveCriticalPercent,
                formatBytes(storageThresholds.artifactWarnSizeMb * 1024UL * 1024UL), storageThresholds.staleWarnDays);
            conds ~= sc;
        }
    }

    sortConditionsBySeverity(conds);
    return conds;
}

/// Resolve the `explorer-path-fix` binary (PATH or local dev-centr/pathman clone).
string resolveExplorerPathFixExe()
{
    if (isCliAvailable("explorer-path-fix"))
        return "explorer-path-fix";
    string codeRoot = environment.get("CODE_ROOT", `Z:\code`);
    string localBin = buildPath(codeRoot, "github.com", "dev-centr", "pathman", "explorer-fix", "bin", "explorer-path-fix.exe");
    if (exists(localBin))
        return localBin;
    return "";
}

/// Probe 1: Windows Explorer PATH Fix (`system/os` + `system/shell` | `hook`, `watcher` | `fix`).
/// Reports ONLY the Helper's own operational, compatibility, and verification health —
/// the underlying PATH threshold condition is reported separately by `collectSystemConditions()`.
private HelperEntry probeExplorerPathFixHelper()
{
    HelperEntry h;
    h.id = "explorer-path-fix";
    h.title = "Explorer PATH Fix";
    h.surfaces = ["devcentr", "freecli"];
    h.taxonomy = HelperTaxonomy(
        ["system/os", "system/shell"],
        [HelperRuntime.hook, HelperRuntime.watcher],
        [HelperRole.fix, HelperRole.diagnostics]
    );
    h.shortDescription = "Keeps Windows Explorer from silently dropping your User PATH past 4,094 characters by wrapping RegenerateUserEnvironment (separate package from dev-centr/pathman).";
    h.playtimePlaybook = `dev-centr/pathman/playbooks/install-explorer-path-fix.cmk`;
    h.docsUrl = "https://docs.devcentr.org/general-knowledge/reference/windows-path-truncation/";
    h.issueRepoUrl = "https://github.com/dev-centr/pathman";
    h.verificationKind = VerificationKind.automatedBehavioral;

    string exe = resolveExplorerPathFixExe();
    if (exe.length > 0)
    {
        h.compatCommand = [exe, "compat", "--json"];
        h.verifyCommand = [exe, "verify", "--json"];
    }

    version (Windows)
    {
        auto st = probeWindowsPathSetup();
        h.installed = st.cliInstalled || st.logonTaskInstalled;
        h.enabled = st.hookActive;
        bool isIncompatible = (st.compatVerdict == "incompatible");
        bool isUntestedBuild = (st.compatVerdict == "untested_build");
        // Allow trying on `untested_build` (newer Windows versions) so users can test & report via Case Reviewer!
        h.supportsToggle = (st.cliInstalled || exe.length > 0) && !isIncompatible;

        h.auditDetails ~= format("Standalone CLI installed: %s | Logon task: %s | Active Explorer hook: %s",
            (st.cliInstalled || exe.length > 0) ? "yes" : "no",
            st.logonTaskInstalled ? "yes" : "no",
            st.hookActive ? "yes" : "no");
        if (st.compatVerdict != "unknown")
        {
            h.auditDetails ~= format("Structural Compat [%s]: %s", st.compatVerdict, st.compatSummary);
        }
        h.auditDetails ~= format("Live PATH context: Machine %d + User %d = %d chars (dropped=%d)",
            st.machineLength, st.userLength, st.combinedLength, st.droppedUserEntries);

        if (isIncompatible)
        {
            h.health = HelperHealth.alert;
            h.statusBadge = "INCOMPATIBLE";
            h.verificationState = VerificationState.failed;
            h.verificationSummary = st.compatSummary.length ? st.compatSummary : "Structural compatibility check failed on this OS build/arch.";
            h.problemSummary = h.verificationSummary;
        }
        else if (isUntestedBuild)
        {
            h.verificationState = VerificationState.structuralOnly;
            h.verificationSummary = "Untested newer Windows build — structural hooks matched; you can test & report via Case Reviewer.";
            h.health = st.hookActive ? HelperHealth.healthy : (h.installed ? HelperHealth.inactive : HelperHealth.available);
            h.statusBadge = st.hookActive ? "RUNNING (UNTESTED)" : "UNTESTED OS";
        }
        else
        {
            if (st.compatVerdict == "compatible")
            {
                h.verificationState = VerificationState.structuralOnly;
                h.verificationSummary = "Structural compat passed (" ~ currentOsBuildSignature() ~ ") — run Verify for behavioral proof.";
            }

            if (st.hookActive)
            {
                h.health = HelperHealth.healthy;
                h.statusBadge = "RUNNING";
            }
            else if (h.installed)
            {
                h.health = HelperHealth.inactive;
                h.statusBadge = "STOPPED";
                h.problemSummary = "Installed, but hook is not active in the current Explorer session." ~ explorerShellNote(st);
            }
            else
            {
                h.health = HelperHealth.available;
                h.statusBadge = "AVAILABLE";
            }
        }
    }
    else
    {
        h.health = HelperHealth.available;
        h.statusBadge = "WINDOWS ONLY";
        h.auditDetails ~= "Not needed on non-Windows operating systems.";
    }
    return h;
}

/// Resolve the `reload` binary (bundled next to helpersd, on PATH, or local FreeCLI/reload build).
string resolveEnvReloadExe()
{
    try
    {
        string sidecar = buildPath(dirName(thisExePath()), "reload.exe");
        if (exists(sidecar))
            return sidecar;
    }
    catch (Exception)
    {
    }
    if (isCliAvailable("reload"))
        return "reload";
    string codeRoot = environment.get("CODE_ROOT", `Z:\code`);
    version (Windows)
        string localBin = buildPath(codeRoot, "github.com", "freecli", "reload", "bin", "reload.exe");
    else
        string localBin = buildPath(codeRoot, "github.com", "freecli", "reload", "bin", "reload");
    if (exists(localBin))
        return localBin;
    return "";
}

/// Probe: FreeCLI Environment Reload (`system/shell`, `system/os` | `hook`, `static` | `fix`, `sync`).
/// Shared across both `devcentr` and `freecli` helper manager surfaces.
private HelperEntry probeEnvReloadHelper()
{
    HelperEntry h;
    h.id = "env-reload";
    h.title = "Environment Reload (reload)";
    h.surfaces = ["devcentr", "freecli"];
    h.taxonomy = HelperTaxonomy(
        ["system/shell", "system/os"],
        [HelperRuntime.hook, HelperRuntime.static_],
        [HelperRole.fix, HelperRole.sync]
    );
    h.shortDescription = "Cross-shell environment & PATH reloader (`reload` and `env reload`) superseding Chocolatey `refreshenv` across PowerShell, Plush, Nushell, bash/zsh/fish, and cmd.";
    h.docsUrl = "https://github.com/FreeCLI/reload";
    h.issueRepoUrl = "https://github.com/FreeCLI/reload";
    h.verificationKind = VerificationKind.automatedBehavioral;

    string exe = resolveEnvReloadExe();
    if (exe.length == 0)
    {
        h.installed = false;
        h.health = HelperHealth.available;
        h.statusBadge = "AVAILABLE";
        h.auditDetails ~= "reload binary not bundled or found on PATH.";
        return h;
    }

    h.installed = true;
    h.supportsToggle = true;
    h.compatCommand = [exe, "compat", "--json"];
    h.verifyCommand = [exe, "verify", "--json"];

    try
    {
        auto r = execute([exe, "status", "--json"], null, Config.suppressConsole);
        if (r.status == 0 && r.output.strip.length > 0)
        {
            auto j = parseJSON(r.output);
            bool anyWrap = ("anyWrapperInstalled" in j && j["anyWrapperInstalled"].type == JSONType.true_);
            h.enabled = anyWrap;
            string ver = ("version" in j && j["version"].type == JSONType.string) ? j["version"].str : "";
            string binPath = ("binaryPath" in j && j["binaryPath"].type == JSONType.string) ? j["binaryPath"].str : exe;
            string[] shells;
            if ("configuredShells" in j && j["configuredShells"].type == JSONType.array)
                foreach (s; j["configuredShells"].array)
                    if (s.type == JSONType.string)
                        shells ~= s.str;

            h.auditDetails ~= format("Binary: %s (version %s)", binPath, ver.length ? ver : "unknown");
            h.auditDetails ~= format("Configured shell wrappers: %s", shells.length ? shells.join(", ") : "(none)");
            if ("liveDrift" in j && j["liveDrift"].type == JSONType.object)
            {
                auto d = j["liveDrift"];
                if ("summary" in d && d["summary"].type == JSONType.string)
                    h.auditDetails ~= "Live drift: " ~ d["summary"].str;
            }

            if (anyWrap)
            {
                h.health = HelperHealth.healthy;
                h.statusBadge = "ACTIVE";
            }
            else
            {
                h.health = HelperHealth.inactive;
                h.statusBadge = "CLI ONLY";
                h.problemSummary = "CLI installed, but no shell wrapper configured yet. Run `reload wrapper install` (or toggle on) to enable live `reload` and `env reload`.";
            }
            return h;
        }
    }
    catch (Exception e)
    {
        h.auditDetails ~= "status probe error: " ~ e.msg;
    }

    h.health = HelperHealth.inactive;
    h.statusBadge = "CLI ONLY";
    return h;
}

/// Probe 2: UTF-8 Encoding Guard (`workspace/git` | `hook` | `guard`).
private HelperEntry probeEncodingGuardHelper()
{
    HelperEntry h;
    h.id = "encoding-guard";
    h.title = "UTF-8 Encoding Guard";
    h.taxonomy = HelperTaxonomy(
        ["workspace/git"],
        [HelperRuntime.hook],
        [HelperRole.guard]
    );
    h.shortDescription = "Global git pre-commit guard that blocks double-encoded UTF-8 mojibake from Windows PowerShell 5.1 writes.";
    h.docsUrl = "https://docs.devcentr.org/";
    h.issueRepoUrl = "https://github.com/dev-centr/devhome";

    try
    {
        auto r = execute(["git", "config", "--global", "core.hooksPath"], null, Config.suppressConsole);
        string hp = r.output.strip();
        if (r.status == 0 && hp.length > 0 && hp.toLower.canFind("encoding-guard"))
        {
            h.installed = true;
            h.enabled = true;
            if (exists(hp))
            {
                h.health = HelperHealth.healthy;
                h.statusBadge = "ACTIVE";
                h.auditDetails ~= "core.hooksPath = " ~ hp;
            }
            else
            {
                h.health = HelperHealth.damaged;
                h.statusBadge = "DAMAGED";
                h.problemSummary = "Global core.hooksPath points to a missing directory.";
                h.auditDetails ~= "Missing hooks directory: " ~ hp;
            }
        }
        else
        {
            h.health = HelperHealth.available;
            h.statusBadge = "AVAILABLE";
            h.auditDetails ~= "git core.hooksPath is not pointed at encoding-guard.";
        }
    }
    catch (Exception e)
    {
        h.health = HelperHealth.inactive;
        h.statusBadge = "UNKNOWN";
        h.auditDetails ~= "git probe error: " ~ e.msg;
    }
    return h;
}

/// Probe 3: Hive Watch (`workspace/git` | `watcher` | `sync`).
private HelperEntry probeHiveWatchHelper()
{
    HelperEntry h;
    h.id = "hive-watch";
    h.title = "Hive Watch";
    h.taxonomy = HelperTaxonomy(
        ["workspace/git"],
        [HelperRuntime.watcher],
        [HelperRole.sync]
    );
    h.shortDescription = "Monitors local git hive remotes on a daily schedule so repos stay fresh without slow fetch-all loops.";
    h.docsUrl = "https://github.com/dev-centr/hive-watch";
    h.issueRepoUrl = "https://github.com/dev-centr/hive-watch";

    string codeRoot = environment.get("CODE_ROOT", `Z:\code`);
    string statusFile = buildPath(codeRoot, "hive-watch.status.json");
    if (exists(statusFile))
    {
        h.installed = true;
        h.enabled = true;
        try
        {
            auto j = parseJSON(readText(statusFile));
            string checkedAt = ("checkedAt" in j && j["checkedAt"].type == JSONType.string)
                ? j["checkedAt"].str
                : (("lastChecked" in j && j["lastChecked"].type == JSONType.string) ? j["lastChecked"].str : "");
            h.auditDetails ~= "Status file: " ~ statusFile;
            if (checkedAt.length > 0)
            {
                h.auditDetails ~= "Last checked: " ~ checkedAt;
                try
                {
                    auto ts = SysTime.fromISOExtString(checkedAt);
                    auto ageHours = (Clock.currTime() - ts).total!"hours";
                    if (ageHours > 48)
                    {
                        h.health = HelperHealth.alert;
                        h.statusBadge = "STALE";
                        h.problemSummary = format("Hive status is %d hours old — scheduled watch may not be running.", ageHours);
                    }
                    else
                    {
                        h.health = HelperHealth.healthy;
                        h.statusBadge = "HEALTHY";
                    }
                }
                catch (Exception)
                {
                    h.health = HelperHealth.healthy;
                    h.statusBadge = "HEALTHY";
                }
            }
            else
            {
                h.health = HelperHealth.healthy;
                h.statusBadge = "HEALTHY";
            }
        }
        catch (Exception e)
        {
            h.health = HelperHealth.damaged;
            h.statusBadge = "DAMAGED";
            h.problemSummary = "hive-watch.status.json is unreadable or corrupt.";
            h.auditDetails ~= e.msg;
        }
    }
    else
    {
        h.health = HelperHealth.available;
        h.statusBadge = "AVAILABLE";
        h.auditDetails ~= "Expected status file not found: " ~ statusFile;
    }
    return h;
}

/// Probe 4: Agent Rules Manager daemon (`workspace/rules` | `daemon` | `sync`).
private HelperEntry probeRulesDaemonHelper()
{
    HelperEntry h;
    h.id = "agent-rules";
    h.title = "Agent Rules Manager (agent-rules)";
    h.taxonomy = HelperTaxonomy(
        ["workspace/rules"],
        [HelperRuntime.daemon],
        [HelperRole.sync]
    );
    h.shortDescription = "Guards, catalogs, composes, and syncs layered agent rules, skills, and AgentWorkspace across harnesses.";
    h.docsUrl = "https://github.com/dev-centr/agent-rules-manager";
    h.issueRepoUrl = "https://github.com/dev-centr/agent-rules-manager";

    bool modernRunning = isProcessRunning("agent-rules");
    bool legacyRunning = isProcessRunning("rulesd");
    if (modernRunning || legacyRunning)
    {
        h.installed = true;
        h.enabled = true;
        h.health = HelperHealth.healthy;
        h.statusBadge = "RUNNING";
        h.auditDetails ~= modernRunning ? "agent-rules engine process detected." : "Legacy rulesd process detected (upgrade to agent-rules).";
    }
    else
    {
        bool installed = isCliAvailable("agent-rules") || isCliAvailable("rulesd");
        h.installed = installed;
        h.health = installed ? HelperHealth.inactive : HelperHealth.available;
        h.statusBadge = installed ? "STOPPED" : "AVAILABLE";
        h.auditDetails ~= installed ? "agent-rules binary found on PATH, but engine is not currently running." : "agent-rules not installed on PATH.";
    }
    return h;
}

/// Probe 5: Install Coordinator (`workspace/install`, `network/local-http` | `daemon` | `coordinator`).
/// Checks both user-session daemon process AND Windows SCM/NSSM service (`DevCentrInstallCoordinator`).
private HelperEntry probeInstallCoordinatorHelper()
{
    auto scmSpec = WatchedServiceSpec(
        "install-coordinator",
        "DevCentrInstallCoordinator",
        "Install Coordinator",
        "Serializes Windows MSI installations in a background queue (with local UI on 127.0.0.1:17420) so parallel installs never collide on error 1618.",
        ["workspace/install", "network/local-http"],
        [HelperRole.coordinator],
        "https://github.com/dev-centr/install-coordinator"
    );
    auto h = probeWindowsService(scmSpec);
    if (h.installed)
        return h;

    // Fall back to user-session process detection if not registered as an SCM/NSSM service
    bool running = isProcessRunning("install-coordinator");
    if (running)
    {
        h.installed = true;
        h.enabled = true;
        h.health = HelperHealth.healthy;
        h.statusBadge = "RUNNING";
        h.auditDetails ~= "install-coordinator user-session daemon active (UI: http://127.0.0.1:17420/ui).";
    }
    else
    {
        bool installed = isCliAvailable("install-coordinator");
        h.installed = installed;
        h.health = installed ? HelperHealth.inactive : HelperHealth.available;
        h.statusBadge = installed ? "STOPPED" : "AVAILABLE";
        h.auditDetails ~= installed ? "install-coordinator binary present, daemon currently idle/stopped." : "Not installed on PATH or SCM.";
    }
    return h;
}

/// Probe 6: Perfalyzer (`system/desktop` | `watcher` | `diagnostics`).
private HelperEntry probePerfalyzerHelper()
{
    HelperEntry h;
    h.id = "perfalyzer";
    h.title = "Perfalyzer Frame Watch";
    h.taxonomy = HelperTaxonomy(
        ["system/desktop"],
        [HelperRuntime.watcher],
        [HelperRole.diagnostics]
    );
    h.shortDescription = "Analyzes screen recordings and Vanguard-safe Windows display telemetry to diagnose frame-time stutters and capture hook conflicts.";
    h.docsUrl = "https://github.com/Desktop-Tooling/perfalyzer";
    h.issueRepoUrl = "https://github.com/Desktop-Tooling/perfalyzer";
    h.verificationKind = VerificationKind.humanVisual;
    h.visualCheckPrompt = "Capture a short test clip or live run and confirm frame-hitch flags align with visible stutters.";

    bool installed = isCliAvailable("perfalyzer") || exists(`Z:\code\github.com\Desktop-Tooling\perfalyzer\bin\perfalyzer.exe`);
    h.installed = installed;
    h.health = installed ? HelperHealth.inactive : HelperHealth.available;
    h.statusBadge = installed ? "READY" : "AVAILABLE";
    h.auditDetails ~= installed
        ? "Perfalyzer CLI ready (Phase 2 live ETW watcher plugs directly into this Helper card)."
        : "Install Desktop-Tooling/perfalyzer to enable recording and live frame-timing diagnostics.";
    return h;
}

/// Toggle a helper that supports live enable/disable (e.g. `explorer-path-fix`).
string toggleHelperEnabled(const ref HelperEntry entry, bool enable)
{
    if (entry.id == "env-reload")
    {
        try
        {
            string exe = resolveEnvReloadExe();
            if (exe.length == 0) exe = "reload";
            auto cmd = [exe, "wrapper", enable ? "install" : "uninstall"];
            auto r = execute(cmd, null, Config.suppressConsole);
            return r.output.strip.length ? r.output.strip : (r.status == 0 ? "Updated." : "Command failed.");
        }
        catch (Exception e)
        {
            return "Toggle failed: " ~ e.msg;
        }
    }
    if (entry.id == "explorer-path-fix")
    {
        try
        {
            string exe = resolveExplorerPathFixExe();
            if (exe.length == 0) exe = "explorer-path-fix";
            auto cmd = enable ? [exe, "apply"] : [exe, "remove-hook"];
            auto r = execute(cmd, null, Config.suppressConsole);
            return r.output.strip.length ? r.output.strip : (r.status == 0 ? "Updated." : "Command failed.");
        }
        catch (Exception e)
        {
            return "Toggle failed: " ~ e.msg;
        }
    }
    return "Live toggle is not yet wired for " ~ entry.title ~ ". Use PlayTime or the helper CLI.";
}

private bool isCliAvailable(string name)
{
    try
    {
        version (Windows)
            auto r = execute(["where", name], null, Config.suppressConsole);
        else
            auto r = execute(["which", name], null, Config.suppressConsole);
        return r.status == 0 && r.output.strip.length > 0;
    }
    catch (Exception)
    {
        return false;
    }
}

private bool isProcessRunning(string exeBase)
{
    version (Windows)
    {
        try
        {
            auto r = execute(["tasklist", "/FI", "IMAGENAME eq " ~ exeBase ~ ".exe", "/NH"], null, Config.suppressConsole);
            return r.status == 0 && r.output.toLower.canFind(exeBase.toLower ~ ".exe");
        }
        catch (Exception)
        {
            return false;
        }
    }
    else
    {
        try
        {
            auto r = execute(["pgrep", "-x", exeBase], null, Config.suppressConsole);
            return r.status == 0;
        }
        catch (Exception)
        {
            return false;
        }
    }
}

/// Explains "hook not active" using the shell fields from explorer-path-fix
/// (pathman agent/shell-path-fix, 4f4dce2): which process owns the first taskbar window,
/// and whether the PATH fix is loaded in running rustyfiles / Arke processes.
private string explorerShellNote(const ref WindowsPathSetupStatus st)
{
    import std.conv : to;

    version (Windows)
    {
        string note;
        if (st.alternativeShellTray && st.firstTrayProcess.length)
            note ~= " The first taskbar window belongs to " ~ st.firstTrayProcess
                ~ ", not explorer.exe; Explorer's own taskbar window (PID " ~ st.explorerPid.to!string
                ~ ") was checked, and the hook is not loaded there.";
        string[] unloaded;
        foreach (sh; st.shells)
            if (!sh.hookLoaded)
            {
                string n = sh.target;
                if (!unloaded.canFind(n))
                    unloaded ~= n;
            }
        if (unloaded.length)
            note ~= " The PATH fix is also not loaded in the running " ~ unloaded.join(" and ")
                ~ (unloaded.length == 1 ? " process." : " processes.");
        if (note.length)
            return note;
        try
        {
            if (isProcessRunning("rustyfiles"))
                return " rustyfiles is running as the desktop shell; the hook targets explorer.exe.";
            if (isProcessRunning("arke"))
                return " Arke is running; the hook targets explorer.exe.";
        }
        catch (Exception)
        {
        }
    }
    return "";
}
