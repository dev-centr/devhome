module modules.ecosystems.loader;

import modules.ecosystems.model;
import modules.infra.kdl_util;
import std.file : exists, getcwd, thisExePath;
import std.path : buildPath, dirName;
import std.string : strip;

private ControlPlaneStatus parseStatus(string s)
{
    switch (s.strip())
    {
    case "official":
        return ControlPlaneStatus.official;
    case "community":
        return ControlPlaneStatus.community;
    case "missing":
    default:
        return ControlPlaneStatus.missing;
    }
}

/// Load ecosystem definition from a KDL file. Root node name should match `ecosystemId`.
EcosystemDefinition loadEcosystemFromKdl(string path, string ecosystemId)
{
    EcosystemDefinition def;
    def.id = ecosystemId;
    def.displayName = ecosystemId;
    def.controlPlane.advisory = true;

    KdlDocument doc;
    if (!tryParseKdlFile(path, doc))
        return fallbackDefinition(ecosystemId);

    auto eco = doc.node(ecosystemId);
    if (eco is null)
        return fallbackDefinition(ecosystemId);

    if (ecosystemId == "flutter")
        def.displayName = "Flutter";
    else if (ecosystemId == "node")
        def.displayName = "Node.js";

    auto ucp = kdlChild(eco, "unifiedControlPlane");
    if (ucp !is null)
    {
        def.controlPlane.status = parseStatus(kdlStr(ucp, "status"));
        def.controlPlane.entrypoint = kdlStr(ucp, "entrypoint");
        def.controlPlane.communityTools = kdlStrList(ucp, "communityTools");
        def.controlPlane.advisory = kdlBool(ucp, "advisory", true);
    }

    foreach (ref rt; eco.children)
    {
        if (rt.name == "runtime")
        {
            EcosystemRuntime r;
            r.id = kdlStr(&rt, "id");
            r.name = kdlStr(&rt, "name");
            def.runtimes ~= r;
        }
        else if (rt.name == "packageManager")
        {
            EcosystemPackageManager p;
            p.id = kdlStr(&rt, "id");
            p.name = kdlStr(&rt, "name");
            p.status = kdlStr(&rt, "status");
            p.notes = kdlStr(&rt, "notes");
            p.homepage = kdlStr(&rt, "homepage");
            def.packageManagers ~= p;
        }
        else if (rt.name == "framework")
        {
            EcosystemFramework f;
            f.id = kdlStr(&rt, "id");
            f.name = kdlStr(&rt, "name");
            def.frameworks ~= f;
        }
        else if (rt.name == "storage")
        {
            def.storage.present = true;
            def.storage.dedupModel = kdlStr(&rt, "dedupModel");
            def.storage.dedupNotes = kdlStr(&rt, "dedupNotes");
            def.storage.artifactPaths = kdlStrList(&rt, "artifactPaths");
            def.storage.cleanHint = kdlStr(&rt, "cleanHint");
        }
    }

    return def;
}

alias loadEcosystemFromSdl = loadEcosystemFromKdl;

EcosystemDefinition fallbackDefinition(string ecosystemId)
{
    EcosystemDefinition def;
    def.id = ecosystemId;
    def.displayName = ecosystemId;
    def.controlPlane.status = ControlPlaneStatus.community;
    def.controlPlane.advisory = true;
    if (ecosystemId == "flutter")
    {
        def.displayName = "Flutter";
        def.controlPlane.communityTools = ["fvm", "puro", "mise"];
    }
    else if (ecosystemId == "node")
    {
        def.displayName = "Node.js";
        def.controlPlane.communityTools = ["fnm", "nvm", "mise"];
    }
    return def;
}

string bundledLanguageKdlPath(string ecosystemId)
{
    string p = buildPath(getcwd(), "src", "modules", "languages", ecosystemId ~ ".kdl");
    if (exists(p))
        return p;
    return buildPath(dirName(thisExePath()), "languages", ecosystemId ~ ".kdl");
}

alias bundledLanguageSdlPath = bundledLanguageKdlPath;
