module modules.cli_tools.model;

enum InstallTier : ubyte
{
    packageManager = 0,
    distributed = 1,
    provider = 2,
}

enum GitProviderKind : ubyte
{
    github,
    gitlab,
    codeberg,
    bitbucket,
    gitea,
    generic,
}

enum InstallChannelStatus : ubyte
{
    pending,
    checking,
    available,
    active,
    succeeded,
    unavailable,
    failed,
}

struct CliToolInstallMethod
{
    string context;
    string command;
    string[] commandArgs;
    string runtime;
    string url;
    bool interactive = true;
    bool mutableInstall = true;
    bool fallback;
    string auditNote;
}

struct InstallChannelPlan
{
    InstallTier tier;
    string label;
    GitProviderKind provider = GitProviderKind.generic;
    CliToolInstallMethod method;
    string probeUrl;
    string packageId;
    InstallChannelStatus status = InstallChannelStatus.pending;
    string tooltip;
    string reason;
}

struct CliToolContext
{
    string id;
    string label;
    string family;
    string packageManager;
    bool mutableInstall = true;
    string detect;
    string inherits;
}

struct CliToolEntry
{
    string id;
    string name;
    string description;
    string[] categories;
    string homepage;
    string docs;
    string verifyCommand;
    string launchCommand;
    CliToolInstallMethod[] install;
}

struct CliToolsCatalog
{
    int version_;
    CliToolContext[] contexts;
    CliToolEntry[] tools;
}
