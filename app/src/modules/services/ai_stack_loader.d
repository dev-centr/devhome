module modules.services.ai_stack_loader;

import modules.infra.kdl_util;
import modules.services.ai_stack_model;
import std.algorithm : sort;
import std.array : array;
import std.file : exists, getcwd, thisExePath;
import std.path : buildPath, dirName;

string resolveServicesKdlPath(string fileName)
{
    string[] candidates = [
        buildPath(getcwd(), "src", "modules", "services", fileName),
        buildPath(getcwd(), "app", "src", "modules", "services", fileName),
        buildPath(dirName(thisExePath()), "src", "modules", "services", fileName),
        buildPath(dirName(thisExePath()), fileName),
    ];
    foreach (c; candidates)
        if (exists(c))
            return c;
    return candidates[0];
}

alias resolveServicesSdlPath = resolveServicesKdlPath;

private AIStackRole parseRole(const(KdlNode)* t)
{
    AIStackRole r;
    r.id = kdlStr(t, "id");
    r.title = kdlStr(t, "title");
    r.spineOrder = kdlInt(t, "spineOrder", 0);
    r.cardinality = kdlStr(t, "cardinality");
    r.memoryBin = kdlStr(t, "memoryBin");
    r.fixedProduct = kdlStr(t, "fixedProduct");
    r.notes = kdlStr(t, "notes");
    r.catalogFrom = kdlStrList(t, "catalogFrom");
    return r;
}

private AIStackEdgeKind parseEdgeKind(const(KdlNode)* t)
{
    AIStackEdgeKind e;
    e.id = kdlStr(t, "id");
    e.title = kdlStr(t, "title");
    e.fromRoles = kdlStrList(t, "from");
    e.toRoles = kdlStrList(t, "to");
    return e;
}

private AIStackLayoutRecipe parseLayoutRecipeRef(const(KdlNode)* t)
{
    AIStackLayoutRecipe r;
    r.id = kdlStr(t, "id");
    r.arrangementRef = kdlStr(t, "arrangementRef");
    if (r.arrangementRef.length == 0)
        r.arrangementRef = r.id;
    r.iconKey = kdlStr(t, "iconKey");
    return r;
}

private void enrichLayoutFromArrangement(ref AIStackLayoutRecipe recipe, const(KdlNode)* arr)
{
    if (arr is null)
        return;
    if (recipe.title.length == 0)
        recipe.title = kdlStr(arr, "title");
    recipe.fit = kdlStr(arr, "fit");
    recipe.avoidWhen = kdlStr(arr, "avoidWhen");
    recipe.preferShells = kdlStrList(arr, "preferShells");
    recipe.preferInference = kdlStrList(arr, "preferInference");
    recipe.preferInterconnects = kdlStrList(arr, "preferInterconnects");
    recipe.uiHost = kdlStr(arr, "uiHost");
    recipe.envHost = kdlStr(arr, "envHost");
    recipe.inferenceHost = kdlStr(arr, "inferenceHost");
    recipe.devcentrShell = kdlStr(arr, "devcentrShell");
    if (recipe.iconKey.length == 0)
        recipe.iconKey = kdlStr(arr, "iconKey");
}

private AIStackCatalogProduct parseProduct(const(KdlNode)* t, string category)
{
    AIStackCatalogProduct p;
    p.id = kdlStr(t, "id");
    p.displayName = kdlStr(t, "displayName");
    p.category = category;
    p.homepage = kdlStr(t, "homepage");
    p.launchCommand = kdlStr(t, "launchCommand");
    if (p.launchCommand.length == 0)
        p.launchCommand = kdlStr(t, "detectCommand");
    p.status = kdlStr(t, "status");
    p.notes = kdlStr(t, "notes");
    p.backends = kdlStrList(t, "backends");
    return p;
}

private AIStackDomainPack builtinFallbackPack()
{
    AIStackDomainPack pack;
    pack.id = "ai-stack";
    pack.title = "AI stack";
    pack.version_ = "0.1.0-fallback";
    pack.charter = "Cast only layered AI-stack concerns into a hierarchy so users get clean memory bins.";
    pack.guidedAddLabel = "Add an AI tool…";
    pack.canvasLabel = "AI stack";
    pack.humanShellProduct = "devcentr-repo-terminal";

    pack.roles = [
        AIStackRole("env-host", "Environment / ops host", 1, "1-n", "Where tools and the working tree run", "", null, ""),
        AIStackRole("inference-host", "Inference", 2, "0-n", "Where model weights run", "", ["inference", "interconnect"], ""),
        AIStackRole("agent-runtime", "Agent runtime", 3, "0-n", "What plans, tools, and edits", "", ["runtime"], ""),
        AIStackRole("control-plane-ui", "Control plane UI", 4, "0-n", "Agent manager / IDE surface", "", ["shell", "ide"], ""),
        AIStackRole("human-shell", "Human ops shell", 5, "1", "Always-on env-aware terminal on the env host",
            "devcentr-repo-terminal", null, "DevCentr repository browser terminal"),
    ];

    pack.layoutRecipes = [
        AIStackLayoutRecipe("all-local", "all-local", "arr-all-local", "All local",
            "Everyday; UI, tools, and repo on one machine.", "", null, null, null, "local", "local", "local-or-cloud-api", "local-repo-terminal"),
        AIStackLayoutRecipe("inference-remote-session-local", "inference-remote-session-local", "arr-infer-remote",
            "Inference remote, session local",
            "Session on laptop; owned GPU for weights.", "", null, null, null, "local", "local", "network-local", "local-repo-terminal"),
        AIStackLayoutRecipe("remote-env", "remote-env", "arr-remote-env", "Remote environment host",
            "Theo/T3-style: tools on a dedicated ops machine.", "", null, null, null, "local-or-thin", "remote", "cloud-or-with-env", "env-host-terminal"),
        AIStackLayoutRecipe("three-tier", "three-tier", "arr-three-tier", "Three-tier travel",
            "Travel laptop → env machine → DGX Spark inference.", "", null, null, null, "travel-laptop", "remote", "network-local", "env-host-terminal"),
    ];

    pack.products = [
        AIStackCatalogProduct("this-machine", "This machine", "env-host", "", "", "active", "Local env / ops host", null),
        AIStackCatalogProduct("remote-env-box", "Remote environment machine", "env-host", "", "", "active",
            "Dedicated ops host (Linux box, etc.)", null),
        AIStackCatalogProduct("cloud-api", "Vendor cloud API", "inference", "", "", "active", "Frontier hosted models", null),
        AIStackCatalogProduct("lm-studio", "LM Studio", "inference", "https://lmstudio.ai/", "", "active", "", null),
        AIStackCatalogProduct("ollama", "Ollama", "inference", "https://ollama.com/", "ollama", "active", "", null),
        AIStackCatalogProduct("llmster", "llmster (headless LM Studio)", "inference", "", "", "active", "DGX Spark / server", null),
        AIStackCatalogProduct("lm-link", "LM Link", "interconnect", "https://lmstudio.ai/link", "", "active", "", null),
        AIStackCatalogProduct("claude-code", "Claude Code", "runtime", "", "claude", "active", "", null),
        AIStackCatalogProduct("openai-codex", "OpenAI Codex", "runtime", "", "codex", "active", "", null),
        AIStackCatalogProduct("opencode", "OpenCode", "runtime", "https://opencode.ai", "opencode", "active", "", null),
        AIStackCatalogProduct("t3-code", "T3 Code", "shell", "https://github.com/pingdotgg/t3code", "", "active", "", null),
        AIStackCatalogProduct("hermes-desktop", "Hermes Desktop", "shell", "", "hermes", "active", "", null),
        AIStackCatalogProduct("lm-studio-bionic", "LM Studio Bionic", "shell", "https://lmstudio.ai/docs/bionic", "", "active", "", null),
        AIStackCatalogProduct("cursor", "Cursor", "ide", "https://cursor.com", "cursor", "active", "", null),
        AIStackCatalogProduct("devcentr-repo-terminal", "DevCentr repository terminal", "human-shell", "", "", "active",
            "Env-aware human ops shell", null),
    ];
    return pack;
}

AIStackDomainPack loadAIStackDomainPack()
{
    auto pack = builtinFallbackPack();
    auto packPath = resolveServicesKdlPath("ai_stack_domain_pack.kdl");
    KdlDocument doc;
    if (!tryParseKdlFile(packPath, doc))
        return enrichFromRegistry(pack);

    auto domain = doc.node("domainPack");
    if (domain is null)
        return enrichFromRegistry(pack);

    auto id = kdlStr(domain, "id");
    if (id.length > 0)
        pack.id = id;
    auto title = kdlStr(domain, "title");
    if (title.length > 0)
        pack.title = title;
    auto ver = kdlStr(domain, "version");
    if (ver.length > 0)
        pack.version_ = ver;
    auto charter = kdlStr(domain, "charter");
    if (charter.length > 0)
        pack.charter = charter;
    auto guided = kdlStr(domain, "guidedAddLabel");
    if (guided.length > 0)
        pack.guidedAddLabel = guided;
    auto canvas = kdlStr(domain, "canvasLabel");
    if (canvas.length > 0)
        pack.canvasLabel = canvas;
    auto human = kdlStr(domain, "humanShellProduct");
    if (human.length > 0)
        pack.humanShellProduct = human;

    AIStackRole[] roles;
    AIStackEdgeKind[] edges;
    AIStackLayoutRecipe[] recipes;
    foreach (ref child; domain.children)
    {
        if (child.name == "role")
            roles ~= parseRole(&child);
        else if (child.name == "edgeKind")
            edges ~= parseEdgeKind(&child);
        else if (child.name == "layoutRecipe")
            recipes ~= parseLayoutRecipeRef(&child);
    }
    if (roles.length > 0)
        pack.roles = roles.sort!((a, b) => a.spineOrder < b.spineOrder).array;
    if (edges.length > 0)
        pack.edgeKinds = edges;
    if (recipes.length > 0)
        pack.layoutRecipes = recipes;

    return enrichFromRegistry(pack);
}

private AIStackDomainPack enrichFromRegistry(AIStackDomainPack pack)
{
    auto regPath = resolveServicesKdlPath("agent_shell_registry.kdl");
    KdlDocument doc;
    if (!tryParseKdlFile(regPath, doc))
        return pack;

    auto reg = doc.node("registry");
    if (reg is null)
        return pack;

    // Map arrangement id -> child index
    size_t[string] arrangements;
    foreach (idx, ref child; reg.children)
    {
        if (child.name != "arrangement")
            continue;
        auto aid = kdlStr(&child, "id");
        if (aid.length > 0)
            arrangements[aid] = idx;
    }

    foreach (ref recipe; pack.layoutRecipes)
    {
        auto key = recipe.arrangementRef.length ? recipe.arrangementRef : recipe.id;
        if (auto pIdx = key in arrangements)
            enrichLayoutFromArrangement(recipe, &reg.children[*pIdx]);
        if (recipe.title.length == 0)
            recipe.title = recipe.id;
    }

    // Also add any arrangement not already listed as a recipe
    foreach (aid, idx; arrangements)
    {
        bool known = false;
        foreach (r; pack.layoutRecipes)
            if (r.id == aid || r.arrangementRef == aid)
            {
                known = true;
                break;
            }
        if (known)
            continue;
        AIStackLayoutRecipe extra;
        extra.id = aid;
        extra.arrangementRef = aid;
        enrichLayoutFromArrangement(extra, &reg.children[idx]);
        if (extra.title.length == 0)
            extra.title = aid;
        pack.layoutRecipes ~= extra;
    }

    string[string] categoryByNodeName = [
        "shell": "shell",
        "runtime": "runtime",
        "ide": "ide",
        "inference": "inference",
        "interconnect": "interconnect",
    ];

    bool hasProduct(string id)
    {
        foreach (p; pack.products)
            if (p.id == id)
                return true;
        return false;
    }

    foreach (ref child; reg.children)
    {
        if (child.name !in categoryByNodeName)
            continue;
        auto p = parseProduct(&child, categoryByNodeName[child.name]);
        if (p.id.length == 0 || hasProduct(p.id))
            continue;
        if (p.status == "archived")
            continue;
        pack.products ~= p;
    }

    // Ensure synthetic env hosts exist
    if (!hasProduct("this-machine"))
        pack.products ~= AIStackCatalogProduct("this-machine", "This machine", "env-host", "", "", "active",
            "Local env / ops host", null);
    if (!hasProduct("remote-env-box"))
        pack.products ~= AIStackCatalogProduct("remote-env-box", "Remote environment machine", "env-host", "", "",
            "active", "Dedicated ops host", null);
    if (!hasProduct("cloud-api"))
        pack.products ~= AIStackCatalogProduct("cloud-api", "Vendor cloud API", "inference", "", "", "active",
            "Frontier hosted models", null);
    if (!hasProduct("devcentr-repo-terminal"))
        pack.products ~= AIStackCatalogProduct("devcentr-repo-terminal", "DevCentr repository terminal",
            "human-shell", "", "", "active", "Env-aware human ops shell", null);

    return pack;
}
