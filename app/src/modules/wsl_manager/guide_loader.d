module modules.wsl_manager.guide_loader;

import modules.infra.kdl_util;
import modules.wsl_manager.model;
import std.file : exists, thisExePath, getcwd;
import std.path : buildPath, dirName;

DistroGuide loadDistroGuideFromKdl(string path)
{
    DistroGuide g;
    KdlDocument doc;
    if (!tryParseKdlFile(path, doc))
        return builtinGuide();
    auto guideNode = doc.node("guide");
    if (guideNode is null)
        return builtinGuide();

    g.docsComparisonUrl = kdlStr(guideNode, "docsComparisonUrl");
    g.docsSetupUrl = kdlStr(guideNode, "docsSetupUrl");
    g.wslSettingsDocsUrl = kdlStr(guideNode, "wslSettingsDocsUrl");
    g.microsoftWslDocsUrl = kdlStr(guideNode, "microsoftWslDocsUrl");
    g.intro = kdlStr(guideNode, "intro");

    foreach (ref dnode; guideNode.children)
    {
        if (dnode.name != "distro")
            continue;
        DistroGuideEntry e;
        e.id = kdlStr(&dnode, "id");
        e.title = kdlStr(&dnode, "title");
        e.role = kdlStr(&dnode, "role");
        e.summary = kdlStr(&dnode, "summary");
        e.preferWhen = kdlStr(&dnode, "preferWhen");
        e.avoidWhen = kdlStr(&dnode, "avoidWhen");
        e.matchTokens = kdlStrList(&dnode, "match");
        g.distros ~= e;
    }
    if (g.distros.length == 0)
        return builtinGuide();
    return g;
}

alias loadDistroGuideFromSdl = loadDistroGuideFromKdl;

string bundledGuideKdlPath()
{
    string p = buildPath(getcwd(), "src", "modules", "wsl_manager", "distro-guide.kdl");
    if (exists(p))
        return p;
    return buildPath(dirName(thisExePath()), "distro-guide.kdl");
}

alias bundledGuideSdlPath = bundledGuideKdlPath;

/// Fallback if KDL missing (keeps UI usable).
DistroGuide builtinGuide()
{
    DistroGuide g;
    g.docsComparisonUrl = "https://docs.devcentr.org/general-knowledge/latest/explanation/infrastructure/wsl-distro-comparison.html";
    g.docsSetupUrl = "https://docs.devcentr.org/general-knowledge/latest/how-to/wsl-setup.html";
    g.wslSettingsDocsUrl = "https://learn.microsoft.com/windows/wsl/wsl-config";
    g.microsoftWslDocsUrl = "https://learn.microsoft.com/windows/wsl/";
    g.intro = "Pick a default distro for bare wsl. Ubuntu LTS is the merit-based default; never default docker-desktop or podman-machine.";
    g.distros = [
        DistroGuideEntry("ubuntu", ["ubuntu"], "Ubuntu LTS", "Ideal system default",
            "Real Ubuntu LTS for the release you installed. Stable baseline with security backports—not rolling newest Ubuntu.",
            "Daily shell and docs/CI match.", "Bleeding-edge system libs without a second distro."),
        DistroGuideEntry("tumbleweed", ["tumbleweed", "opensuse"], "openSUSE Tumbleweed", "Ideal rolling workshop",
            "Curated rolling with strong packaging.", "Fresh packages.", "Max docs overlap as default."),
        DistroGuideEntry("arch", ["arch"], "Arch Linux", "Enthusiast / experiment",
            "Rolling + AUR; you maintain it.", "Experiments.", "Boring shared default."),
        DistroGuideEntry("alma", ["alma", "rocky", "rhel"], "AlmaLinux / RHEL clones", "Prod-parity specialty",
            "Match RHEL-shaped production.", "Enterprise CI parity.", "General personal default."),
        DistroGuideEntry("managed", ["docker-desktop", "podman-machine"], "Engine-managed (Docker / Podman)", "Never set as default",
            "Helper distros for container engines.", "Leave for the engine.", "Daily default shell."),
        DistroGuideEntry("other", ["*"], "Other distro", "Named specialist",
            "Use on purpose; keep a clear default.", "Specific required image.", "Replacing Ubuntu without need."),
    ];
    return g;
}
