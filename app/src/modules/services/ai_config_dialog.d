module modules.services.ai_config_dialog;

import dui;
import ui.kit;
import ui.context;
import ui.modal;
import modules.infra.logging : logInfo, logWarning;
import modules.infra.ui : openUrlInBrowser;
import modules.services.ai_providers : KNOWN_PROVIDERS, getProviderKey, saveProviderKey;
import modules.services.ai_client_profiles;
import modules.services.ai_arrangement_widget : AIArrangementPanel;
import std.algorithm : min;
import std.conv : to;
import std.file : exists, readText, write, mkdirRecurse;
import std.path : buildPath, dirName;
import std.process : spawnProcess, environment, execute, Config;
import std.string : splitLines, strip;

/// Fetch a URL via the system curl (no console window); "" on failure.
private string fetchTextOrEmpty(string url)
{
    try
    {
        auto r = execute(["curl", "-fsSL", "--max-time", "20", url], null, Config.suppressConsole);
        return r.status == 0 ? r.output : "";
    }
    catch (Exception)
        return "";
}

private bool runCommandInExternalTerminal(string command, string workingDir = "")
{
    version (Windows)
    {
        string wrapped = command;
        if (workingDir.length > 0)
            wrapped = "Set-Location \"" ~ workingDir ~ "\"; " ~ command;
        spawnProcess(["cmd", "/c", "start", "\"\"", "powershell", "-NoExit", "-Command", wrapped], null, Config.suppressConsole);
        return true;
    }
    else version (Posix)
    {
        string wrapped = command;
        if (workingDir.length > 0)
            wrapped = "cd \"" ~ workingDir ~ "\" && " ~ command;
        spawnProcess(["sh", "-lc", wrapped], null, Config.suppressConsole);
        return true;
    }
    else
    {
        return false;
    }
}

private string providerConfigRoot()
{
    version (Windows)
    {
        auto drive = environment.get("HOMEDRIVE");
        auto path = environment.get("HOMEPATH");
        if (drive && path)
            return buildPath(drive, path, ".dev-center");
        return buildPath(environment.get("USERPROFILE"), ".dev-center");
    }
    else
    {
        return buildPath(environment.get("HOME"), ".dev-center");
    }
}

private string buildIssuePreview(string sourceText, int startLine, int endLine)
{
    if (sourceText.length == 0)
        return "Could not load source preview.";
    auto lines = sourceText.splitLines();
    if (lines.length == 0)
        return "Source is empty.";
    startLine = startLine < 1 ? 1 : startLine;
    endLine = endLine < startLine ? startLine : endLine;
    endLine = min(endLine, cast(int)lines.length);
    string result;
    foreach (i; startLine - 1 .. endLine)
        result ~= to!string(i + 1) ~ ": " ~ to!string(lines[i]) ~ "\n";
    return result;
}

private final class IssueReportModal : Modal
{
    const(AIClientProfile) client;
    State!string startLine;
    State!string endLine;
    string sourceText;
    bool loaded;
    string preview = "Loading source…";

    this(const AIClientProfile client)
    {
        super("Context7 Reporting Helper");
        this.client = client;
        startLine = "10";
        endLine = "20";
        string text;
        const url = client.sourceRawUrl.length > 0 ? client.sourceRawUrl : context7AllClientsSourceRawUrl;
        runAsync("context7-source", () { text = fetchTextOrEmpty(url); }, (string err) {
            sourceText = text;
            loaded = true;
            update();
        });
    }

    private int[2] range()
    {
        int s = 10, e = 20;
        try
            s = to!int(startLine.value.strip());
        catch (Exception)
        {
        }
        try
            e = to!int(endLine.value.strip());
        catch (Exception)
        {
        }
        return [s, e];
    }

    private void update()
    {
        auto r = range();
        preview = buildIssuePreview(sourceText, r[0], r[1]);
    }

    override Widget build() @trusted
    {
        auto r = range();
        string sourceUrl = (client.sourcePlainUrl.length > 0 ? client.sourcePlainUrl : context7AllClientsSourcePlainUrl)
            ~ "#L" ~ to!string(r[0]) ~ "-L" ~ to!string(r[1]);
        return LongCol([
            Label("Context7 Reporting Helper — " ~ client.displayName, LabelStyle.title3),
            Row(Btn("Search Existing Issues", () @trusted { openUrlInBrowser(context7IssueSearchUrl); })),
            Muted("If you have a bug or an idea, read the contributing guidelines before opening an issue."),
            Actions(Act("Open Contributing Guidelines", () @trusted { openUrlInBrowser(context7ContributingGuidelinesUrl); }),
                Act("Open Issue Type Chooser", () @trusted { openUrlInBrowser(context7IssueChooserUrl); }),
                Act("Open Source In Browser", () @trusted { openUrlInBrowser(sourceUrl); })),
            Row(Label("Start line"), Field(&startLine, "10", () @trusted { update(); }).width(80),
                Label("End line"), Field(&endLine, "20", () @trusted { update(); }).width(80),
                Btn("Load Range", () @trusted { update(); uiRebuild(); }, ButtonVariant.secondary, !loaded)),
            CodeBlock(loaded ? preview : "Loading source…"),
        ], 8);
    }
}

void showContext7IssueReportDialog(const AIClientProfile client)
{
    logInfo("Opening Context7 reporting helper for " ~ client.displayName);
    pushModal(new IssueReportModal(client));
}

/// MCP setup tab: client list, summary, config editor, CLI helpers.
private final class MCPSetupPanel
{
    string repoRoot;
    const(AIClientProfile)[] clients;
    size_t selected;
    State!string apiKey;
    State!string configText;
    string targetPath;
    string cliText;
    string status;
    bool showSource;

    this(string repoRoot)
    {
        this.repoRoot = repoRoot;
        clients = getKnownAIClients();
        if (clients.length)
            select(0);
    }

    void select(size_t index)
    {
        if (index >= clients.length)
            return;
        selected = index;
        auto client = clients[index];
        cliText = client.easySetupSupported && client.easySetupCommand.length > 0
            ? client.easySetupCommand ~ "\n\n" ~ defaultManualCommand(client, "")
            : defaultManualCommand(client, "");
        status = null;
        loadConfigBuffer();
    }

    private void loadConfigBuffer()
    {
        auto client = clients[selected];
        targetPath = resolvePreferredConfigPath(client, repoRoot);
        try
            configText = targetPath.length > 0 && exists(targetPath) ? readText(targetPath) : makeContext7Snippet(client, "", true);
        catch (Exception e)
        {
            configText = makeContext7Snippet(client, "", true);
            status = "Could not read " ~ targetPath ~ ": " ~ e.msg;
        }
    }

    private void insertSnippet(bool remote)
    {
        auto client = clients[selected];
        string key = apiKey.value.strip();
        if (client.apiKeyRequired && key.length == 0 && !client.easySetupSupported)
        {
            status = "Enter an API key before inserting a manual snippet.";
            return;
        }
        configText = makeContext7Snippet(client, key, remote);
        cliText = defaultManualCommand(client, key);
        status = remote ? "Inserted remote snippet into editor." : "Inserted local snippet into editor.";
    }

    private void saveConfigBuffer()
    {
        if (targetPath.length == 0)
        {
            status = "No concrete config path is known for this client. Use the docs link.";
            return;
        }
        try
        {
            auto dir = dirName(targetPath);
            if (dir.length > 0 && !exists(dir))
                mkdirRecurse(dir);
            write(targetPath, configText.value);
            status = "Saved editor contents to " ~ targetPath;
        }
        catch (Exception e)
            status = "Save failed: " ~ e.msg;
    }

    private void launchClient()
    {
        auto client = clients[selected];
        if (client.launchCommand.length == 0)
        {
            status = "This client has no launch command profile.";
            return;
        }
        import modules.infra.os_open : launchDetached;

        status = launchDetached([client.launchCommand])
            ? "Tried to launch " ~ client.displayName ~ "."
            : "Launch failed: could not start " ~ client.launchCommand;
    }

    private ClickHandler makeClientSelect(size_t idx) @trusted
    {
        return () @trusted { select(idx); uiRebuild(); };
    }

    Widget build() @trusted
    {
        if (!clients.length)
            return Muted("No AI client profiles are defined.");
        Widget[] list;
        foreach (i, c; clients)
        {
            list ~= ClickRow(Col(Label(c.displayName, LabelStyle.headline),
                Label(c.easySetupSupported ? "Easy setup available" : "Manual MCP setup", LabelStyle.caption)).spacing(2),
                i == selected, makeClientSelect(i));
        }
        auto client = clients[selected];
        string summary = "Client: " ~ client.displayName ~ "\nCategory: " ~ client.category
            ~ "\nPreferred docs page:\n" ~ client.context7ConfigUrl ~ "\n\n";
        if (client.easySetupSupported)
            summary ~= "Easy setup:\n" ~ client.easySetupCommand ~ "\n\n";
        summary ~= "Manual strategy: " ~ client.manualConfigStrategy ~ "\n";
        if (client.userConfigFiles.length > 0)
            summary ~= "User config: " ~ client.userConfigFiles[0] ~ "\n";
        if (client.projectConfigFiles.length > 0)
            summary ~= "Project config: " ~ client.projectConfigFiles[0] ~ "\n";
        string docsText = "Context7 docs URL:\n" ~ client.context7DocsUrl ~ "\n\nConfig section URL:\n" ~ client.context7ConfigUrl
            ~ "\n\nConfig docs:\n" ~ client.manualConfigDocsUrl ~ "\n\nContext7 skills browser:\n" ~ context7SkillsBrowserUrl
            ~ "\n\nSource reference:\n" ~ client.sourcePlainUrl ~ "\n";
        foreach (note; client.skillNotes)
            docsText ~= "\n- " ~ note;

        auto r = this;
        Widget[] detail = [
            Label(client.displayName ~ " MCP setup", LabelStyle.title3),
            Label("Snippet / setup summary", LabelStyle.headline),
            CodeBlock(summary ~ "\nSuggested remote snippet:\n" ~ makeContext7Snippet(client, "", true)),
            Label("Config file editor", LabelStyle.headline),
            Muted(targetPath.length ? "Target file: " ~ targetPath : "Target file: determine manually from client docs"),
            MultiField(&configText, 220),
            formRow("Context7 API key", Field(&apiKey, "ctx7sk-…")),
            Actions(Act("Insert Remote Snippet", () @trusted { r.insertSnippet(true); uiRebuild(); }),
                Act("Insert Local Snippet", () @trusted { r.insertSnippet(false); uiRebuild(); }),
                Act("Load Config File", () @trusted { r.loadConfigBuffer(); uiRebuild(); }),
                Act("Save Editor To File", () @trusted { r.saveConfigBuffer(); uiRebuild(); }, ButtonVariant.accent),
                Act("Launch App", () @trusted { r.launchClient(); uiRebuild(); }),
                Act("Open Docs", () @trusted {
                    openUrlInBrowser(client.context7ConfigUrl.length > 0 ? client.context7ConfigUrl : client.context7DocsUrl);
                }),
                Act("View Source", () @trusted {
                    openUrlInBrowser(client.sourcePlainUrl.length > 0 ? client.sourcePlainUrl : context7AllClientsSourcePlainUrl);
                }),
                Act("Report Issue", () @trusted { showContext7IssueReportDialog(client); })),
            Label("Context7 docs / source helper", LabelStyle.headline),
            CodeBlock(docsText),
            Label("Manual CLI", LabelStyle.headline),
            CodeBlock(cliText),
            Actions(Act("Copy CLI", () @trusted { uiSetClipboard(cliText); status = "Copied CLI to clipboard."; uiRebuild(); }),
                Act("Run Easy Setup", () @trusted {
                    if (client.easySetupSupported && client.easySetupCommand.length > 0)
                    {
                        runCommandInExternalTerminal(client.easySetupCommand, repoRoot);
                        status = "Opened easy setup command in external terminal.";
                    }
                    else
                        status = "No easy setup command for this client.";
                    uiRebuild();
                }),
                Act("Run Manual CLI", () @trusted {
                    runCommandInExternalTerminal(cliText, repoRoot);
                    status = "Opened manual CLI in external terminal.";
                    uiRebuild();
                })),
        ];
        if (status.length)
            detail ~= Alert("Status", status, AlertVariant.info);
        if (contentWidth() >= 900)
            return HStack(VStack(LongCol(list, 4)).width(230).alignItems(AlignItems.Stretch),
                VStack(detail).spacing(8).flexGrow(1).alignItems(AlignItems.Stretch))
                .spacing(16).alignItems(AlignItems.Start).width(Length.percent(100));
        return Col(Card(LongCol(list, 4)), Col(detail).spacing(8));
    }
}

private Widget skillsTab() @trusted
{
    Widget[] k = [
        Label("Skills and rules", LabelStyle.title3),
        Para("Skills, rules, and MCP are all ways to expand what an AI client can do. Use the skills browser and the client notes below to decide where to wire Context7 into each tool.", LabelStyle.secondary),
        Row(Btn("Open Context7 Skills Browser", () @trusted { openUrlInBrowser(context7SkillsBrowserUrl); }),
            Btn("Open All Clients Docs", () @trusted { openUrlInBrowser(context7AllClientsDocsUrl); })),
    ];
    foreach (client; getKnownAIClients())
    {
        Widget[] box = [Label(client.displayName, LabelStyle.headline)];
        foreach (note; client.skillNotes)
            box ~= Para("- " ~ note, LabelStyle.secondary);
        const url = client.context7DocsUrl;
        box ~= Row(Btn("Open Client Context7 Docs", () @trusted { openUrlInBrowser(url); }, ButtonVariant.plain));
        k ~= Card(Col(box).spacing(4));
    }
    return LongCol(k, 8);
}

private immutable string[] aiTabs = ["Arrangement", "Providers", "MCP Setup", "Skills"];

private final class AIConfigModal : Modal
{
    string repoRoot;
    size_t tab;
    AIArrangementPanel arrangement;
    MCPSetupPanel mcp;
    string cfgRoot;
    State!string[] keys;
    bool[] saved;

    this(string repoRoot, size_t tab)
    {
        super("AI Config");
        this.repoRoot = repoRoot;
        this.tab = tab < aiTabs.length ? tab : 0;
        cfgRoot = providerConfigRoot();
        keys.length = KNOWN_PROVIDERS.length;
        saved.length = KNOWN_PROVIDERS.length;
        foreach (i, p; KNOWN_PROVIDERS)
        {
            string k;
            try
                k = getProviderKey(cfgRoot, p.id).strip();
            catch (Exception)
            {
            }
            keys[i] = k;
            saved[i] = k.length > 0;
        }
    }

    override Widget build() @trusted
    {
        Widget[] k = [
            Muted("Arrangement maps the layered AI stack. Providers, MCP Setup, and Skills are orthogonal follow-ons."),
            Chips(cast(const(char)[][]) aiTabs, tab, (size_t i) @trusted { tab = i; uiRebuild(); }),
        ];
        final switch (tab)
        {
        case 0:
            if (arrangement is null)
            {
                try
                    arrangement = new AIArrangementPanel();
                catch (Exception e)
                {
                    logWarning("AI arrangement failed to load: " ~ e.msg);
                    k ~= Alert("Could not load the AI stack pack", e.msg, AlertVariant.destructive);
                    break;
                }
            }
            k ~= arrangement.build();
            break;
        case 1:
            foreach (i, provider; KNOWN_PROVIDERS)
            {
                const ii = i;
                const name = provider.name;
                const pid = provider.id;
                const site = provider.websiteUrl;
                k ~= Card(Col(
                    Row(Label(provider.name, LabelStyle.headline),
                        saved[i] ? Badge("Saved key detected", BadgeVariant.secondary) : Badge("No saved key", BadgeVariant.outline)),
                    Field(&keys[i], "API key").width(360),
                    Row(PrimaryBtn("Save Key", () @trusted {
                        try
                        {
                            saveProviderKey(cfgRoot, pid, keys[ii].value.strip());
                            saved[ii] = keys[ii].value.strip().length > 0;
                            uiMessage("AI Provider", "Saved key for " ~ name);
                        }
                        catch (Exception e)
                            uiMessage("AI Provider", "Save failed: " ~ e.msg);
                    }), Btn("Open Provider Site", () @trusted { openUrlInBrowser(site); }, ButtonVariant.plain)),
                ).spacing(6));
            }
            break;
        case 2:
            if (mcp is null)
                mcp = new MCPSetupPanel(repoRoot);
            k ~= mcp.build();
            break;
        case 3:
            k ~= skillsTab();
            break;
        }
        return Col(k).spacing(10);
    }
}

void showAIConfigDialog(string repoRoot = "", size_t tab = 0)
{
    logInfo("Opening AI Config dialog.");
    pushModal(new AIConfigModal(repoRoot, tab));
}
