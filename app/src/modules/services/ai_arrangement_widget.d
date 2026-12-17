module modules.services.ai_arrangement_widget;

import dui;
import ui.kit;
import ui.context;
import ui.modal;
import modules.infra.logging : logInfo;
import modules.infra.ui : openUrlInBrowser;
import modules.services.ai_stack_loader : loadAIStackDomainPack;
import modules.services.ai_stack_model;
import modules.services.ai_stack_state;
import modules.services.topology_canvas_widget;
import std.conv : to;

/// Arrangement tab: layer spine + layout recipes + guided add.
final class AIArrangementPanel
{
    AIStackDomainPack pack;
    AIStackTopologyState state;
    AIStackLayoutRecipe[] recipes;
    State!size_t recipeIndex;
    State!bool recipeOpen;
    string selectedNodeId;
    string inspector = "Blank map: use Add an AI tool… or click + Add on a layer.\n\nOrthogonal follow-ons (Providers / MCP / Skills) stay on the other tabs.";
    string status;

    this()
    {
        pack = loadAIStackDomainPack();
        state = loadTopologyState();
        ensureHumanShell(state, pack.humanShellProduct);
        saveTopologyState(state);
        recipes = pack.layoutRecipes;
        foreach (i, r; recipes)
            if (r.id == state.layoutRecipeId)
                recipeIndex = i;
        if (state.nodes.length <= 1)
            status = "Map is nearly empty — Add an AI tool… walks the layer spine (first-run guided add).";
    }

    private string statusLine()
    {
        string msg = "Pack " ~ pack.id ~ " v" ~ pack.version_ ~ " · " ~ to!string(state.nodes.length) ~ " nodes";
        if (state.layoutRecipeId.length)
            msg ~= " · layout " ~ state.layoutRecipeId;
        return msg;
    }

    private void applyRecipe()
    {
        if (recipeIndex.value >= recipes.length)
            return;
        auto r = recipes[recipeIndex.value];
        applyLayoutRecipeSoft(state, r.id, pack.humanShellProduct);
        saveTopologyState(state);
        inspector = r.title ~ "\n\n" ~ r.fit ~ (r.avoidWhen.length ? "\n\nAvoid when: " ~ r.avoidWhen : "");
        uiRebuild();
    }

    private void onHit(CanvasHit hit)
    {
        if (hit.kind == CanvasHit.Kind.vacancy)
        {
            openGuidedAdd(hit.roleId);
            return;
        }
        if (hit.kind != CanvasHit.Kind.node)
            return;
        selectedNodeId = hit.nodeId;
        foreach (n; state.nodes)
        {
            if (n.id != hit.nodeId)
                continue;
            string text = n.label ~ "\nrole: " ~ n.roleId ~ "\nproduct: " ~ n.productId;
            auto prod = findProduct(pack, n.productId);
            if (prod !is null)
            {
                if (prod.notes.length)
                    text ~= "\n\n" ~ prod.notes;
                if (prod.homepage.length)
                    text ~= "\n\n" ~ prod.homepage;
            }
            if (n.roleId == "human-shell")
                text ~= "\n\nThis is DevCentr’s env-aware ops shell — independent of agent-manager PTYs.";
            inspector = text;
        }
        uiRebuild();
    }

    Widget build() @trusted
    {
        const(char)[][] recipeLabels;
        foreach (r; recipes)
            recipeLabels ~= r.title.length ? r.title : r.id;
        Widget[] toolbar = [PrimaryBtn(pack.guidedAddLabel.length ? pack.guidedAddLabel : "Add an AI tool…",
            () @trusted { openGuidedAdd(""); })];
        if (recipes.length)
        {
            toolbar ~= ComboBox(recipeLabels, recipeIndex, recipeOpen, "Layout").width(280);
            toolbar ~= Btn("Apply layout", () @trusted { applyRecipe(); });
        }
        toolbar ~= Btn("Save map", () @trusted {
            saveTopologyState(state);
            uiMessage("AI stack", "Saved topology map.");
        });

        auto spine = TopologySpine(pack, state, selectedNodeId, (CanvasHit h) @trusted { onHit(h); });
        auto side = Card(Label("Inspector", LabelStyle.headline), Para(inspector, LabelStyle.body, 260),
            Btn("Remove selected node", () @trusted {
                if (!selectedNodeId.length)
                    return;
                removeNode(state, selectedNodeId);
                ensureHumanShell(state, pack.humanShellProduct);
                saveTopologyState(state);
                selectedNodeId = null;
                inspector = "Node removed.";
                uiRebuild();
            }, ButtonVariant.destructive, selectedNodeId.length == 0),
            Muted("Use the Providers, MCP Setup, and Skills tabs for orthogonal config. Those are not layer rungs on this spine.", 260));

        Widget[] k = [
            Label(pack.canvasLabel.length ? pack.canvasLabel : "AI stack", LabelStyle.title3),
            Para(pack.charter, LabelStyle.secondary),
            Row(toolbar),
            Label(status.length ? status : statusLine(), LabelStyle.caption),
        ];
        if (contentWidth() >= 1000)
            k ~= HStack(VStack(spine).flexGrow(1).alignItems(AlignItems.Stretch), VStack(side).width(300).alignItems(AlignItems.Stretch))
                .spacing(12).alignItems(AlignItems.Start).width(Length.percent(100));
        else
            k ~= [spine, side];
        return Col(k).spacing(10);
    }

    void openGuidedAdd(string roleFilter)
    {
        logInfo("Opening AI guided add" ~ (roleFilter.length ? " for role " ~ roleFilter : " (full spine)"));
        pushModal(new GuidedAddModal(this, roleFilter));
    }

    private void added(string rid, AIStackCatalogProduct prod, bool keepAlternative)
    {
        bool multi = keepAlternative || (rid != "env-host" && rid != "human-shell");
        auto role = findRole(pack, rid);
        if (role !is null && role.cardinality == "1")
            multi = false;
        addOrReplaceProduct(state, rid, prod.id, prod.displayName, multi);
        ensureHumanShell(state, pack.humanShellProduct);
        saveTopologyState(state);
        status = null;
        inspector = "Added " ~ prod.displayName ~ " to " ~ rid;
    }
}

private final class GuidedAddModal : Modal
{
    AIArrangementPanel panel;
    string[] roleIds;
    const(char)[][] roleLabels;
    State!size_t roleIndex;
    State!bool roleOpen;
    size_t lastRole = size_t.max;
    AIStackCatalogProduct[] products;
    int product = -1;
    bool keepAlternative;

    this(AIArrangementPanel panel, string roleFilter)
    {
        super("Add an AI tool");
        this.panel = panel;
        foreach (r; sortedRoles(panel.pack.roles))
        {
            if (r.id == "human-shell" && roleFilter.length == 0)
                continue; // auto-managed unless vacancy targeted
            roleIds ~= r.id;
            roleLabels ~= r.title ~ " — " ~ r.memoryBin;
            if (roleFilter.length && r.id == roleFilter)
                roleIndex = roleIds.length - 1;
        }
        if (roleFilter == "human-shell")
        {
            roleIds = ["human-shell"];
            roleLabels = ["Human ops shell"];
            roleIndex = 0;
        }
        keepAlternative = roleFilter.length > 0;
    }

    override Widget[] actions() @trusted
    {
        return [PrimaryBtn("Add to map", () @trusted { add(); }, product < 0)];
    }

    private void add()
    {
        if (roleIndex.value >= roleIds.length)
            return;
        if (product < 0 || product >= cast(int) products.length)
        {
            uiMessage("Add an AI tool", "Select a product in the list.");
            return;
        }
        panel.added(roleIds[roleIndex.value], products[product], keepAlternative);
        closeModal(this);
    }

    private ClickHandler makeProductClick(int ii) @trusted
    {
        return () @trusted { product = ii; uiRebuild(); };
    }

    override Widget build() @trusted
    {
        if (roleIndex.value != lastRole)
        {
            lastRole = roleIndex.value;
            product = -1;
            products = roleIndex.value < roleIds.length ? productsForRole(panel.pack, roleIds[roleIndex.value]) : null;
        }
        Widget[] k = [formRow("Layer (memory bin)", ComboBox(roleLabels, roleIndex, roleOpen, "Layer")),
            Label("Product", LabelStyle.headline)];
        if (!products.length)
            k ~= Muted("No catalog products for this layer.");
        foreach (i, p; products)
        {
            const ii = cast(int) i;
            k ~= TextRow(p.displayName ~ (p.status.length ? " (" ~ p.status ~ ")" : ""), ii == product,
                makeProductClick(ii));
        }
        k ~= Toggle("Keep as alternative (do not replace existing in this layer)", keepAlternative,
            (bool on) @trusted { keepAlternative = on; uiRebuild(); });
        k ~= Row(PrimaryBtn("Add to map", () @trusted { add(); }, product < 0),
            Btn("Open selected homepage", () @trusted {
                if (product >= 0 && products[product].homepage.length)
                    openUrlInBrowser(products[product].homepage);
            }, ButtonVariant.plain, product < 0 || !products[product].homepage.length));
        return LongCol(k, 6);
    }
}
