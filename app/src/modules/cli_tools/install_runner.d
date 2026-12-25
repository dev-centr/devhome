module modules.cli_tools.install_runner;

import modules.cli_tools.catalog : detectGitProvider, extractFirstHttpUrl, extractGitHubRepoSlug,
    isToolInstalled, resolveProjectPageUrl;
import modules.cli_tools.model;
import std.algorithm : canFind;
import std.array : join, replace;
import std.datetime : Clock;
import std.file : append, exists, mkdirRecurse;
import std.format : format;
import std.json : JSONType, JSONValue, parseJSON;
import std.path : buildPath;
import std.process : Config, execute, pipeProcess, Redirect, wait;
import std.string : startsWith, strip, toLower;

struct InstallAuditResult
{
    bool success;
    string auditLogPath;
    string output;
}

struct InstallAvailabilityProbeResult
{
    bool available;
    string reason;
    string resolvedCommand;
    string resolvedRuntime;
    string resolvedUrl;
}

struct InstallStepResult
{
    bool success;
    int exitCode;
    string output;
}

struct FallbackInstallResult
{
    bool success;
    int succeededTier = -1;
    string auditLogPath;
    string explanation;
    InstallChannelPlan[3] channels;
}

alias ChannelProbeFn = InstallAvailabilityProbeResult delegate(
    const ref InstallChannelPlan ch, const ref CliToolEntry tool);
alias ChannelExecFn = InstallStepResult delegate(
    const ref InstallChannelPlan ch, const ref CliToolEntry tool, void delegate(string line) onLine);

private bool looksLikePowerShell(const ref CliToolInstallMethod m) @safe pure
{
    if (m.runtime.toLower == "pwsh" || m.runtime.toLower == "powershell")
        return true;
    const cmd = m.command.strip;
    return cmd.startsWith("$") || cmd.canFind("Invoke-WebRequest") || cmd.canFind("Start-Process")
        || cmd.canFind("Expand-Archive") || cmd.canFind("New-Item");
}

private string[] buildCommandArgv(const ref CliToolInstallMethod method, string codeRoot = "") @trusted
{
    string expand(string s)
    {
        if (codeRoot.length)
            return s.replace("{code_root}", codeRoot);
        return s;
    }

    version (Windows)
    {
        if (looksLikePowerShell(method))
        {
            const psExe = isToolInstalled("pwsh") ? "pwsh" : "powershell";
            return [psExe, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command",
                expand(method.command)];
        }
        if (method.commandArgs.length > 0)
        {
            string[] argv;
            argv.reserve(method.commandArgs.length);
            foreach (a; method.commandArgs)
                argv ~= expand(a);
            return argv;
        }
        return ["cmd", "/c", expand(method.command)];
    }
    else
    {
        if (method.commandArgs.length > 0)
        {
            string[] argv;
            argv.reserve(method.commandArgs.length);
            foreach (a; method.commandArgs)
                argv ~= expand(a);
            return argv;
        }
        return ["sh", "-c", expand(method.command)];
    }
}

private string makeAuditLogPath(string dataRoot, string toolId) @trusted
{
    auto auditDir = buildPath(dataRoot, "install-audit");
    if (!exists(auditDir))
        mkdirRecurse(auditDir);
    auto stamp = Clock.currTime().toISOExtString().replace(":", "-").replace(".", "-");
    return buildPath(auditDir, format("%s_%s.log", toolId, stamp));
}

private string pickPreferredReleaseAssetUrl(string releaseJson) @trusted
{
    try
    {
        auto root = parseJSON(releaseJson);
        if ("assets" !in root || root["assets"].type != JSONType.array)
            return "";
        string[] urls;
        foreach (asset; root["assets"].array)
        {
            if ("browser_download_url" in asset && asset["browser_download_url"].type == JSONType.string)
                urls ~= asset["browser_download_url"].str;
        }
        if (!urls.length)
            return "";

        version (Windows)
        {
            foreach (u; urls)
            {
                const lo = u.toLower;
                if (lo.canFind("setup.exe") && (lo.canFind("x64") || lo.canFind("amd64") || !lo.canFind("arm")))
                    return u;
            }
            foreach (u; urls)
            {
                const lo = u.toLower;
                if (lo.length > 4 && lo[$ - 4 .. $] == ".msi" && (lo.canFind("x64") || !lo.canFind("arm")))
                    return u;
            }
            foreach (u; urls)
            {
                const lo = u.toLower;
                if ((lo.canFind("windows") || lo.canFind("win64") || lo.canFind("win-x64"))
                    && (lo.length > 4 && lo[$ - 4 .. $] == ".zip"))
                    return u;
            }
            foreach (u; urls)
            {
                const lo = u.toLower;
                if (lo.length > 4 && lo[$ - 4 .. $] == ".exe")
                    return u;
            }
        }
        else version (OSX)
        {
            foreach (u; urls)
            {
                const lo = u.toLower;
                if (lo.canFind("macos") || lo.canFind("darwin") || (lo.length > 4 && lo[$ - 4 .. $] == ".dmg"))
                    return u;
            }
        }
        else
        {
            foreach (u; urls)
            {
                const lo = u.toLower;
                if (lo.canFind("linux") || (lo.length > 9 && lo[$ - 9 .. $] == ".appimage")
                    || (lo.length > 4 && lo[$ - 4 .. $] == ".deb"))
                    return u;
            }
        }
    }
    catch (Exception)
    {
    }
    return "";
}

private string buildDirectDownloadCommand(string toolId, string assetUrl) @safe pure
{
    const lo = assetUrl.toLower;
    version (Windows)
    {
        if (lo.length > 4 && lo[$ - 4 .. $] == ".msi")
        {
            return "$f=Join-Path $env:TEMP '" ~ toolId ~ "-setup.msi'; "
                ~ "Invoke-WebRequest -Uri '" ~ assetUrl ~ "' -OutFile $f -UseBasicParsing; "
                ~ "$p=Start-Process -Wait -PassThru -FilePath 'msiexec.exe' -ArgumentList @('/i', $f, '/qn'); "
                ~ "exit $p.ExitCode";
        }
        if (lo.length > 4 && lo[$ - 4 .. $] == ".zip")
        {
            return "$z=Join-Path $env:TEMP '" ~ toolId ~ "-win.zip'; "
                ~ "$d=Join-Path $env:LOCALAPPDATA 'Programs\\" ~ toolId ~ "'; "
                ~ "Invoke-WebRequest -Uri '" ~ assetUrl ~ "' -OutFile $z -UseBasicParsing; "
                ~ "New-Item -ItemType Directory -Force -Path $d | Out-Null; "
                ~ "Expand-Archive -Path $z -DestinationPath $d -Force";
        }
        return "$f=Join-Path $env:TEMP '" ~ toolId ~ "-setup.exe'; "
            ~ "Invoke-WebRequest -Uri '" ~ assetUrl ~ "' -OutFile $f -UseBasicParsing; "
            ~ "$p=Start-Process -Wait -PassThru -FilePath $f -ArgumentList '/S'; "
            ~ "exit $p.ExitCode";
    }
    else
    {
        return "curl -fsSL -o /tmp/" ~ toolId ~ "-release '" ~ assetUrl ~ "'";
    }
}

private bool httpHeadOk(string url) @trusted
{
    if (!url.startsWith("http://") && !url.startsWith("https://"))
        return false;
    try
    {
        version (Windows)
            auto r = execute(["curl.exe", "-fsSIL", "--max-time", "8", url], null, Config.suppressConsole);
        else
            auto r = execute(["curl", "-fsSIL", "--max-time", "8", url], null, Config.suppressConsole);
        return r.status == 0;
    }
    catch (Exception)
    {
        return false;
    }
}

private string fetchGitHubLatestReleaseJson(string slug) @trusted
{
    const apiUrl = "https://api.github.com/repos/" ~ slug ~ "/releases/latest";
    try
    {
        version (Windows)
            auto r = execute(["curl.exe", "-fsSL", "--max-time", "8", "-H", "User-Agent: DevCentr", apiUrl],
                null, Config.suppressConsole);
        else
            auto r = execute(["curl", "-fsSL", "--max-time", "8", "-H", "User-Agent: DevCentr", apiUrl],
                null, Config.suppressConsole);
        if (r.status == 0 && r.output.strip.length)
            return r.output;
    }
    catch (Exception)
    {
    }
    return "";
}

/// Default live availability probe for a single install channel. Always runs with `Config.suppressConsole`.
InstallAvailabilityProbeResult defaultProbeChannel(
    const ref InstallChannelPlan ch, const ref CliToolEntry tool) @trusted
{
    InstallAvailabilityProbeResult res;

    final switch (ch.tier)
    {
    case InstallTier.packageManager:
        if (!ch.method.command.length)
        {
            res.reason = "not configured for " ~ ch.label;
            return res;
        }
        if (ch.label == "winget")
        {
            if (!isToolInstalled("winget"))
            {
                res.reason = "winget is not installed on this machine";
                return res;
            }
            if (ch.packageId.length > 0)
            {
                try
                {
                    auto r = execute(["winget", "show", "--id", ch.packageId, "-e", "--accept-source-agreements"],
                        null, Config.suppressConsole);
                    if (r.status == 0)
                    {
                        res.available = true;
                        res.reason = ch.packageId ~ " is available on winget";
                        res.resolvedCommand = ch.method.command;
                        return res;
                    }
                    res.reason = ch.packageId ~ " is not available on winget";
                    return res;
                }
                catch (Exception e)
                {
                    res.reason = "winget check failed: " ~ e.msg;
                    return res;
                }
            }
            res.available = true;
            res.resolvedCommand = ch.method.command;
            return res;
        }
        if (isToolInstalled(ch.label))
        {
            res.available = true;
            res.resolvedCommand = ch.method.command;
            res.reason = ch.label ~ " package configured";
            return res;
        }
        res.reason = ch.label ~ " is not installed on this machine";
        return res;

    case InstallTier.distributed:
        if (!ch.method.command.length && !ch.probeUrl.length)
        {
            res.reason = "no torrent source published";
            return res;
        }
        const hasClient = isToolInstalled("aria2c") || isToolInstalled("transmission-cli");
        if (!hasClient)
        {
            res.reason = "no torrent client (aria2c/transmission-cli) found on PATH";
            return res;
        }
        if (ch.probeUrl.startsWith("http") && !httpHeadOk(ch.probeUrl))
        {
            res.reason = "torrent metadata URL is unreachable";
            return res;
        }
        res.available = true;
        res.resolvedCommand = ch.method.command;
        res.resolvedUrl = ch.probeUrl;
        res.reason = "torrent source available";
        return res;

    case InstallTier.provider:
        // Direct HTTP release asset probe first (when probeUrl is not just a bare repo homepage).
        const bareRepo = ch.probeUrl.length && extractGitHubRepoSlug(ch.probeUrl).length
            && !ch.probeUrl.canFind("/releases/") && !ch.probeUrl.canFind("/download/");
        if (ch.probeUrl.startsWith("http") && !bareRepo && ch.method.context != "default/git-clone")
        {
            if (httpHeadOk(ch.probeUrl))
            {
                res.available = true;
                res.resolvedCommand = ch.method.command;
                res.resolvedRuntime = ch.method.runtime;
                res.resolvedUrl = ch.probeUrl;
                res.reason = ch.label ~ " asset is reachable";
                return res;
            }
        }

        // GitHub Releases latest API fallback (handles stale versioned filenames or bare repo homepages).
        const ghSlug = extractGitHubRepoSlug(ch.probeUrl.length ? ch.probeUrl : resolveProjectPageUrl(tool));
        if (ghSlug.length && ch.method.context != "default/git-clone")
        {
            const json = fetchGitHubLatestReleaseJson(ghSlug);
            if (json.length)
            {
                const assetUrl = pickPreferredReleaseAssetUrl(json);
                if (assetUrl.length)
                {
                    res.available = true;
                    res.resolvedUrl = assetUrl;
                    res.resolvedRuntime = isWindows() ? "pwsh" : "bash";
                    res.resolvedCommand = buildDirectDownloadCommand(tool.id, assetUrl);
                    res.reason = "latest GitHub release asset found";
                    return res;
                }
            }
            res.reason = "no downloadable release asset found on GitHub";
            return res;
        }

        // Git clone fallback.
        if (ch.method.context == "default/git-clone" && ch.method.command.length)
        {
            if (!isToolInstalled("git"))
            {
                res.reason = "git is not installed on this machine";
                return res;
            }
            const repoUrl = extractFirstHttpUrl(ch.method.command);
            if (repoUrl.length)
            {
                try
                {
                    auto r = execute(["git", "ls-remote", "--exit-code", repoUrl, "HEAD"],
                        null, Config.suppressConsole);
                    if (r.status == 0)
                    {
                        res.available = true;
                        res.resolvedCommand = ch.method.command;
                        res.resolvedUrl = repoUrl;
                        res.reason = "repository is reachable for git clone";
                        return res;
                    }
                    res.reason = "repository is unreachable";
                    return res;
                }
                catch (Exception e)
                {
                    res.reason = "git check failed: " ~ e.msg;
                    return res;
                }
            }
            res.available = true;
            res.resolvedCommand = ch.method.command;
            return res;
        }

        if (ch.method.command.length)
        {
            res.available = true;
            res.resolvedCommand = ch.method.command;
            res.resolvedRuntime = ch.method.runtime;
            res.reason = ch.label ~ " script configured";
            return res;
        }
        res.reason = "no direct download configured";
        return res;
    }
}

private bool isWindows() @safe @nogc pure nothrow
{
    version (Windows)
        return true;
    else
        return false;
}

/// Default live-streaming executor for a single channel (`Config.suppressConsole`, stdout+stderr merged).
InstallStepResult defaultExecuteChannel(
    const ref InstallChannelPlan ch, const ref CliToolEntry tool, void delegate(string line) onLine) @trusted
{
    InstallStepResult res;
    if (!ch.method.command.length)
    {
        res.exitCode = -1;
        res.output = "No command configured for " ~ ch.label ~ ".";
        if (onLine !is null)
            onLine(res.output);
        return res;
    }

    auto argv = buildCommandArgv(ch.method);
    string[] lines;
    try
    {
        auto pipes = pipeProcess(argv, Redirect.stdout | Redirect.stderrToStdout, null, Config.suppressConsole);
        foreach (rawLine; pipes.stdout.byLineCopy())
        {
            lines ~= rawLine;
            if (onLine !is null)
                onLine(rawLine);
        }
        res.exitCode = wait(pipes.pid);
        res.output = lines.join("\n");
        res.success = res.exitCode == 0;
    }
    catch (Exception e)
    {
        res.exitCode = -1;
        res.output = "Failed to launch installer command: " ~ e.msg;
        if (onLine !is null)
            onLine(res.output);
    }

    // For 0-exit installs, log verifyCommand status without falsely failing GUI installers
    // whose newly installed binaries are not yet on this running process's PATH.
    if (res.success && tool.verifyCommand.length > 0)
    {
        const okVerify = isToolInstalled(tool.verifyCommand);
        const note = okVerify
            ? "[verify] Found on PATH: " ~ tool.verifyCommand
            : "[verify] Installer exited 0 (binary not yet on current process PATH; you may need to restart the app or shell).";
        if (onLine !is null)
            onLine(note);
        res.output ~= (res.output.length ? "\n" : "") ~ note;
    }
    return res;
}

private string formatListNatural(const(string)[] items) @safe pure
{
    if (items.length == 0)
        return "";
    if (items.length == 1)
        return items[0];
    if (items.length == 2)
        return items[0] ~ " and " ~ items[1];
    return items[0 .. $ - 1].join(", ") ~ ", and " ~ items[$ - 1];
}

/// Produce a short, human-readable explanation of which install method was selected or why it fell back.
string buildMethodSummaryExplanation(
    const ref InstallChannelPlan[3] channels,
    bool checking,
    bool running,
    bool finished,
    bool succeeded) @safe pure
{
    if (checking)
    {
        return "Checking availability across "
            ~ formatListNatural([channels[0].label, channels[1].label, channels[2].label]) ~ "\u2026";
    }

    string[] unavail;
    string[] failed;
    int firstAvail = -1;
    int activeIdx = -1;
    int succeededIdx = -1;
    foreach (i, ref ch; channels)
    {
        if (ch.status == InstallChannelStatus.unavailable)
            unavail ~= ch.label;
        else if (ch.status == InstallChannelStatus.failed)
            failed ~= ch.label;
        else if (ch.status == InstallChannelStatus.available && firstAvail < 0)
            firstAvail = cast(int) i;
        else if (ch.status == InstallChannelStatus.active)
            activeIdx = cast(int) i;
        else if (ch.status == InstallChannelStatus.succeeded)
            succeededIdx = cast(int) i;
    }

    if (finished && succeeded && succeededIdx >= 0)
    {
        string[] skipped = unavail ~ failed;
        if (skipped.length > 0)
            return "Installed via " ~ channels[succeededIdx].label ~ " ("
                ~ formatListNatural(skipped) ~ (skipped.length == 1 ? " was" : " were")
                ~ (failed.length && !unavail.length ? " unavailable after failing)." : " unavailable).");
        return "Installed via " ~ channels[succeededIdx].label ~ ".";
    }

    if (running && activeIdx >= 0)
    {
        if (failed.length > 0)
            return formatListNatural(failed) ~ " failed; falling back to " ~ channels[activeIdx].label ~ "\u2026";
        if (unavail.length > 0)
            return formatListNatural(unavail) ~ (unavail.length == 1 ? " is" : " are")
                ~ " unavailable; installing via " ~ channels[activeIdx].label ~ "\u2026";
        return "Installing via " ~ channels[activeIdx].label ~ "\u2026";
    }

    if (finished && !succeeded)
    {
        return "All install methods failed or are unavailable ("
            ~ formatListNatural([channels[0].label, channels[1].label, channels[2].label])
            ~ "). Open the project page to check releases or manual install instructions.";
    }

    if (firstAvail >= 0)
    {
        if (unavail.length > 0)
            return formatListNatural(unavail) ~ (unavail.length == 1 ? " is" : " are")
                ~ " unavailable; using " ~ channels[firstAvail].label ~ ".";
        return "Using " ~ channels[firstAvail].label ~ " (fallbacks ready).";
    }

    return "No automated install methods are available ("
        ~ formatListNatural([channels[0].label, channels[1].label, channels[2].label])
        ~ "). Open the project page to see what's up.";
}

/// Run the 3-tier fallback install pipeline (`packageManager` -> `distributed` -> `provider`).
FallbackInstallResult runFallbackInstallPipeline(
    string dataRoot,
    const ref CliToolEntry tool,
    InstallChannelPlan[3] channels,
    ChannelExecFn execFn = null,
    void delegate(const ref InstallChannelPlan[3] snap, string explanation) onProgress = null,
    void delegate(string line) onLine = null) @trusted
{
    if (execFn is null)
        execFn = (const ref InstallChannelPlan ch, const ref CliToolEntry t, void delegate(string line) cb) @trusted =>
            defaultExecuteChannel(ch, t, cb);

    FallbackInstallResult outRes;
    outRes.channels = channels;
    outRes.auditLogPath = makeAuditLogPath(dataRoot, tool.id);

    void logLine(string line)
    {
        try
            append(outRes.auditLogPath, line ~ "\n");
        catch (Exception)
        {
        }
        if (onLine !is null)
            onLine(line);
    }

    logLine(format("tool=%s name=%s started=%s", tool.id, tool.name, Clock.currTime().toISOExtString()));

    foreach (i; 0 .. 3)
    {
        if (outRes.channels[i].status == InstallChannelStatus.unavailable
            || outRes.channels[i].method.command.length == 0)
        {
            outRes.channels[i].status = InstallChannelStatus.unavailable;
            if (!outRes.channels[i].tooltip.length)
                outRes.channels[i].tooltip = "unavailable";
            logLine(format("[skip] %s unavailable%s",
                outRes.channels[i].label,
                outRes.channels[i].reason.length ? " (" ~ outRes.channels[i].reason ~ ")" : ""));
            continue;
        }

        outRes.channels[i].status = InstallChannelStatus.active;
        outRes.channels[i].tooltip = "installing\u2026";
        outRes.explanation = buildMethodSummaryExplanation(outRes.channels, false, true, false, false);
        if (onProgress !is null)
            onProgress(outRes.channels, outRes.explanation);

        logLine(format("[try] %s: %s", outRes.channels[i].label, outRes.channels[i].method.command));
        auto step = execFn(outRes.channels[i], tool, (string line) {
            try
                append(outRes.auditLogPath, line ~ "\n");
            catch (Exception)
            {
            }
            if (onLine !is null)
                onLine(line);
        });

        if (step.success)
        {
            outRes.channels[i].status = InstallChannelStatus.succeeded;
            outRes.channels[i].tooltip = "installed";
            outRes.success = true;
            outRes.succeededTier = cast(int) i;
            outRes.explanation = buildMethodSummaryExplanation(outRes.channels, false, false, true, true);
            logLine(format("[ok] %s succeeded (exit %d)", outRes.channels[i].label, step.exitCode));
            if (onProgress !is null)
                onProgress(outRes.channels, outRes.explanation);
            return outRes;
        }

        outRes.channels[i].status = InstallChannelStatus.failed;
        outRes.channels[i].tooltip = "failed";
        logLine(format("[fail] %s failed (exit %d); falling back to next option\u2026",
            outRes.channels[i].label, step.exitCode));
        outRes.explanation = buildMethodSummaryExplanation(outRes.channels, false, true, false, false);
        if (onProgress !is null)
            onProgress(outRes.channels, outRes.explanation);
    }

    outRes.success = false;
    outRes.explanation = buildMethodSummaryExplanation(outRes.channels, false, false, true, false);
    logLine(format("finished=%s success=no", Clock.currTime().toISOExtString()));
    if (onProgress !is null)
        onProgress(outRes.channels, outRes.explanation);
    return outRes;
}

/// Backward-compatible single-method install runner.
InstallAuditResult runInteractiveInstall(
    string dataRoot,
    string toolId,
    string toolName,
    const ref CliToolInstallMethod method,
    string verifyCommand
) @trusted
{
    InstallAuditResult result;
    result.auditLogPath = makeAuditLogPath(dataRoot, toolId);

    string header = format(
        "tool=%s\nname=%s\ncontext=%s\nmutable=%s\ncommand=%s\nstarted=%s\n---\n",
        toolId, toolName, method.context,
        method.mutableInstall ? "yes" : "no",
        method.command,
        Clock.currTime().toISOExtString()
    );
    if (method.auditNote.length)
        header ~= "note=" ~ method.auditNote ~ "\n";
    append(result.auditLogPath, header);

    auto argv = buildCommandArgv(method);
    try
    {
        auto r = execute(argv, null, Config.suppressConsole);
        result.output = r.output;
        append(result.auditLogPath, result.output ~ "\n");
        result.success = r.status == 0;
    }
    catch (Exception e)
    {
        result.output = e.msg;
        append(result.auditLogPath, result.output ~ "\n");
        result.success = false;
    }

    if (result.success && verifyCommand.length > 0)
    {
        const okVerify = isToolInstalled(verifyCommand);
        append(result.auditLogPath, okVerify
            ? "verify ok: " ~ verifyCommand ~ "\n"
            : "verify pending PATH refresh: " ~ verifyCommand ~ "\n");
    }

    append(result.auditLogPath, format("finished=%s success=%s\n",
        Clock.currTime().toISOExtString(), result.success ? "yes" : "no"));
    return result;
}

unittest
{
    import std.file : rmdirRecurse, tempDir;
    import std.path : buildPath;

    const tmpRoot = buildPath(tempDir(), "devhome-install-runner-test");
    scope (exit)
        if (exists(tmpRoot))
            rmdirRecurse(tmpRoot);

    CliToolEntry tool;
    tool.id = "demo";
    tool.name = "Demo";
    tool.homepage = "https://github.com/dev-centr/demo";

    InstallChannelPlan[3] makePlan()
    {
        InstallChannelPlan[3] p;
        p[0].tier = InstallTier.packageManager;
        p[0].label = "winget";
        p[0].method.command = "winget install DevCentr.Demo";
        p[0].status = InstallChannelStatus.available;
        p[1].tier = InstallTier.distributed;
        p[1].label = "torrent";
        p[1].method.command = "aria2c demo.torrent";
        p[1].status = InstallChannelStatus.available;
        p[2].tier = InstallTier.provider;
        p[2].label = "GitHub download";
        p[2].provider = GitProviderKind.github;
        p[2].method.command = "pwsh download.ps1";
        p[2].status = InstallChannelStatus.available;
        return p;
    }

    // 1. winget + torrent unavailable -> GitHub succeeds
    {
        auto p = makePlan();
        p[0].status = InstallChannelStatus.unavailable;
        p[1].status = InstallChannelStatus.unavailable;
        string[] ran;
        auto res = runFallbackInstallPipeline(tmpRoot, tool, p,
            (const ref InstallChannelPlan ch, const ref CliToolEntry t, void delegate(string) onLine) {
                ran ~= ch.label;
                return InstallStepResult(true, 0, "ok");
            });
        assert(res.success);
        assert(res.succeededTier == 2);
        assert(ran == ["GitHub download"]);
        assert(res.channels[0].status == InstallChannelStatus.unavailable);
        assert(res.channels[1].status == InstallChannelStatus.unavailable);
        assert(res.channels[2].status == InstallChannelStatus.succeeded);
        assert(res.explanation.canFind("GitHub download"));
        assert(res.explanation.canFind("winget and torrent"));
    }

    // 2. winget fails -> torrent unavailable -> falls back to GitHub
    {
        auto p = makePlan();
        p[1].status = InstallChannelStatus.unavailable;
        string[] ran;
        auto res = runFallbackInstallPipeline(tmpRoot, tool, p,
            (const ref InstallChannelPlan ch, const ref CliToolEntry t, void delegate(string) onLine) {
                ran ~= ch.label;
                return ch.tier == InstallTier.provider
                    ? InstallStepResult(true, 0, "ok")
                    : InstallStepResult(false, 1, "not found");
            });
        assert(res.success);
        assert(res.succeededTier == 2);
        assert(ran == ["winget", "GitHub download"]);
        assert(res.channels[0].status == InstallChannelStatus.failed);
        assert(res.channels[2].status == InstallChannelStatus.succeeded);
    }

    // 3. winget fails -> torrent succeeds (stops before GitHub)
    {
        auto p = makePlan();
        string[] ran;
        auto res = runFallbackInstallPipeline(tmpRoot, tool, p,
            (const ref InstallChannelPlan ch, const ref CliToolEntry t, void delegate(string) onLine) {
                ran ~= ch.label;
                return ch.tier == InstallTier.distributed
                    ? InstallStepResult(true, 0, "ok")
                    : InstallStepResult(false, 1, "fail");
            });
        assert(res.success);
        assert(res.succeededTier == 1);
        assert(ran == ["winget", "torrent"]);
        assert(res.channels[2].status == InstallChannelStatus.available);
    }

    // 4. All 3 fail -> success == false with project-page explanation
    {
        auto p = makePlan();
        auto res = runFallbackInstallPipeline(tmpRoot, tool, p,
            (const ref InstallChannelPlan ch, const ref CliToolEntry t, void delegate(string) onLine) {
                return InstallStepResult(false, 2, "boom");
            });
        assert(!res.success);
        assert(res.succeededTier == -1);
        assert(res.channels[0].status == InstallChannelStatus.failed);
        assert(res.channels[1].status == InstallChannelStatus.failed);
        assert(res.channels[2].status == InstallChannelStatus.failed);
        assert(res.explanation.canFind("project page"));
    }
}
