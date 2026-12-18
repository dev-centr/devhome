module modules.content_create.ui;

import dui;
import ui.kit;
import ui.context;
import ui.modal;
import modules.content_create.create : createContentStub;
import modules.content_create.ecosystem_tags : resolveInitialTags;
import modules.content_create.loader : loadContentTypesCatalog;
import modules.content_create.model;
import modules.infra.ui : openUrlInBrowser;
import std.algorithm : canFind, sort;
import std.array : join;
import std.conv : to;
import std.string : replace, strip;

private string indentSpaces(int depth)
{
    string prefix;
    foreach (i; 0 .. depth)
        prefix ~= "    ";
    return prefix;
}

private string jobTreeLabel(const ContentTypeListItem item)
{
    string line = indentSpaces(item.depth) ~ item.label;
    if (item.inventedYear > 0)
        line ~= "  (" ~ to!string(item.inventedYear) ~ ")";
    if (!item.creatable)
        line ~= "  (ref)";
    return line;
}

/// Small vitality LED (green=current, blue=mature, amber=legacy, red=outdated).
private Widget Led(string vitality) @trusted
{
    const c = vitalityLedColor(vitality);
    return Container().width(10).height(10)
        .background(ColorRgba(cast(ubyte)((c >> 16) & 0xFF), cast(ubyte)((c >> 8) & 0xFF), cast(ubyte)(c & 0xFF), 255));
}

private string tagHintText(string hint)
{
    switch (hint)
    {
    case "cli":
        return "Ecosystems from command line (toggle to refine).";
    case "inferred":
        return "Ecosystems inferred from project contents.";
    case "default":
    default:
        return "No stack detected — defaulting to general purpose.";
    }
}

private void reportCreated(string path, string err)
{
    if (err.length)
        uiMessage("Create failed", err);
    else
        uiMessage("Created", path);
}

/// Subtype picker for one classification with ecosystem filter chips.
private final class SubtypeModal : Modal
{
    ContentTypesCatalog catalog;
    ContentClassification classification;
    CreateContentOptions opts;
    string[] selectedTags;
    string[] chipIds;
    string selectedId;
    LineageScope* lin;
    bool hasLineage;

    this(ContentTypesCatalog catalog, ContentClassification classification, CreateContentOptions opts)
    {
        super("Create — " ~ classification.label);
        this.catalog = catalog;
        this.classification = classification;
        this.opts = opts;
        selectedTags = opts.initialTags.dup;
        if (!selectedTags.length)
            selectedTags = ["general"];
        bool[string] universe;
        foreach (t; selectedTags)
            universe[t] = true;
        universe["general"] = true;
        foreach (ref n; classification.types)
        {
            ContentTypeNode[] all;
            collectTypeNodes([n], all);
            foreach (ref x; all)
                foreach (e; x.ecosystems)
                    universe[e] = true;
        }
        foreach (k; universe.byKey)
            chipIds ~= k;
        chipIds.sort();
        lin = findLineage(this.catalog, classification.id);
        hasLineage = lin !is null && lin.edges.length > 0;
    }

    override Widget[] actions() @trusted
    {
        auto node = selectedId.length ? findTypeInClassification(classification, selectedId) : null;
        const can = node !is null && node.creatable && node.extension.length > 0;
        return [PrimaryBtn("Create", () @trusted { create(); }, !can)];
    }

    private void toggleTag(string id)
    {
        if (!opts.allowTagEdit)
            return;
        if (selectedTags.canFind(id))
        {
            string[] next;
            foreach (t; selectedTags)
                if (t != id)
                    next ~= t;
            selectedTags = next.length ? next : ["general"];
        }
        else
            selectedTags ~= id;
        uiRebuild();
    }

    private void create()
    {
        auto node = findTypeInClassification(classification, selectedId);
        if (node is null || !node.creatable)
            return;
        string err;
        auto path = createContentStub(opts.repoPath, *node, err);
        closeModal(this);
        reportCreated(path, err);
    }

    override Widget build() @trusted
    {
        Widget[] k = [Muted(tagHintText(opts.tagSourceHint))];
        Widget[] chips;
        const(char)[][] chipLabels;
        foreach (id; chipIds)
        {
            const cid = id;
            chips ~= Toggle(id, selectedTags.canFind(id), (bool on) @trusted { toggleTag(cid); });
            chipLabels ~= id ~ "      ";
        }
        k ~= ButtonWrap(chips, chipLabels);

        auto filtered = classification;
        filtered.types = filterTypeTree(classification.types, selectedTags);
        ContentTypeListItem[] jobItems;
        buildJobTreeItems(filtered.types, 0, jobItems);
        bool still;
        foreach (ref it; jobItems)
            if (it.typeId == selectedId)
                still = true;
        if (!still)
            selectedId = "";

        Widget[] jobs = [Label("By job / role", LabelStyle.headline)];
        foreach (ref it; jobItems)
        {
            const tid = it.typeId;
            jobs ~= TextRow(jobTreeLabel(it), it.typeId == selectedId && selectedId.length,
                makeSelectTypeClick(tid), it.creatable ? LabelStyle.body : LabelStyle.secondary);
        }
        if (!jobItems.length)
            jobs ~= Muted("No types for these ecosystems — enable General or another tag.");

        Widget[] right;
        if (hasLineage)
        {
            right ~= Row(Label("Lineage (evolution)", LabelStyle.headline),
                Label("LED: green=current  blue=mature  amber=legacy  red=outdated", LabelStyle.caption));
            ContentTypeListItem[] raw;
            buildLineageItems(lin, &classification, selectedId, raw);
            Widget[] rows;
            foreach (ref it; raw)
            {
                if (!itemMatchesTags(it, &classification, selectedTags))
                    continue;
                const tid = it.typeId;
                string label = it.label;
                if (it.edgeKind.length)
                    label ~= "  [" ~ it.edgeKind ~ "]";
                rows ~= ClickRow(HStack(Spacer().width(it.depth * 12), Led(it.vitality),
                    Label(it.inventedYear > 0 ? to!string(it.inventedYear) : "—", LabelStyle.headline).width(44),
                    Label(label)).spacing(6).alignItems(AlignItems.Center),
                    it.typeId == selectedId && selectedId.length, () @trusted { selectedId = tid; uiRebuild(); });
            }
            right ~= ScrollBox("lineage-" ~ classification.id, 200, LongCol(rows, 2));
        }
        right ~= Card(detail());

        const wide = contentWidth() >= 820;
        enum listW = 300f;
        auto left = Card(jobs);
        if (wide)
            k ~= HStack(VStack(left).width(listW).alignItems(AlignItems.Stretch),
                VStack(right).flexGrow(1).spacing(10).alignItems(AlignItems.Stretch))
                .spacing(masterDetailGapPx).alignItems(AlignItems.Start).width(Length.percent(100));
        else
            k ~= [left, Col(right)];
        return Col(k).spacing(10);
    }

    private Widget detail()
    {
        if (!selectedId.length)
            return Muted("Select a type on the left or in the lineage list.");
        auto node = findTypeInClassification(classification, selectedId);
        if (node is null)
            return Muted("Unknown type: " ~ selectedId);
        Widget[] d = [Row(Led(node.vitality), Label(node.label, LabelStyle.title3), Badge(vitalityLabel(node.vitality), BadgeVariant.outline))];
        if (node.role.length)
            d ~= Muted(node.role.strip());
        d ~= Label("Facts", LabelStyle.headline);
        if (node.inventedYear > 0)
            d ~= KeyValue("Invented", to!string(node.inventedYear));
        if (node.lastUpdated.length)
            d ~= KeyValue("Last updated", node.lastUpdated);
        if (node.extension.length)
            d ~= KeyValue("Extension", node.extension);
        d ~= KeyValue("Vitality", vitalityLabel(node.vitality));
        if (node.ecosystems.length)
            d ~= KeyValue("Ecosystems", node.ecosystems.join(", "));
        foreach (pair; [["Homepage", node.homepage], ["Repository", node.repoUrl], ["Specification", node.specUrl]])
        {
            if (!pair[1].length)
                continue;
            const url = pair[1];
            d ~= Row(Label(pair[0] ~ ":", LabelStyle.headline), LinkBtn(url, makeOpenContentUrl(url)));
        }
        if (node.description.length)
        {
            d ~= Label("Description", LabelStyle.headline);
            d ~= Para(node.description.replace("\r\n", "\n").strip(), LabelStyle.body, wrapBesideList(300f));
        }
        if (!node.creatable)
            d ~= Alert("Reference entry", "Lineage / reference entry — cannot create a stub.", AlertVariant.warning);
        else
            d ~= Row(PrimaryBtn("Create", () @trusted { create(); }, node.extension.length == 0));
        return LongCol(d, 6);
    }

    private ClickHandler makeSelectTypeClick(string tid) @trusted
    {
        return () @trusted { selectedId = tid; uiRebuild(); };
    }

    private ClickHandler makeOpenContentUrl(string url) @trusted
    {
        return () @trusted { openUrlInBrowser(url); };
    }
}

void beginCreateForClassification(ContentTypesCatalog catalog, string classificationId, CreateContentOptions opts)
{
    auto klass = findClassification(catalog, classificationId);
    if (klass is null)
    {
        uiMessage("Create", "Unknown classification.");
        return;
    }
    opts.classificationId = classificationId;
    auto leaves = creatableLeavesFiltered(*klass, opts.initialTags);
    if (leaves.length == 0 && opts.initialTags != ["general"])
    {
        // widen to general
        opts.initialTags = ["general"];
        opts.tagSourceHint = "default";
        leaves = creatableLeavesFiltered(*klass, opts.initialTags);
    }
    if (leaves.length == 1 && opts.initialTags.canFind("general") && opts.initialTags.length == 1
        && classificationId == "plaintext")
    {
        string err;
        auto path = createContentStub(opts.repoPath, leaves[0], err);
        reportCreated(path, err);
        return;
    }
    if (leaves.length == 0)
    {
        uiMessage("Create", "No creatable types under " ~ klass.label ~ " for these ecosystems.");
        return;
    }
    pushModal(new SubtypeModal(catalog, *klass, opts));
}

/// Classification picker (New File flow): pick a classification, then a subtype.
private final class ClassificationModal : Modal
{
    ContentTypesCatalog catalog;
    CreateContentOptions opts;

    this(ContentTypesCatalog catalog, CreateContentOptions opts, string title)
    {
        super(title);
        this.catalog = catalog;
        this.opts = opts;
    }

    private ClickHandler makeClassificationPick(string cid) @trusted
    {
        return () @trusted {
            closeModal(this);
            beginCreateForClassification(catalog, cid, opts);
        };
    }

    override Widget build() @trusted
    {
        Widget[] k = [Muted("Folder: " ~ opts.repoPath), Muted(tagHintText(opts.tagSourceHint)),
            Label("Choose a classification", LabelStyle.headline)];
        foreach (ref c; catalog.classifications)
            k ~= TextRow(c.label, false, makeClassificationPick(c.id));
        return LongCol(k, 4);
    }
}

private bool prepare(ref ContentTypesCatalog catalog, ref CreateContentOptions opts)
{
    catalog = loadContentTypesCatalog();
    if (catalog.classifications.length == 0)
    {
        uiMessage("Create", "Could not load content-types.kdl.");
        return false;
    }
    if (opts.initialTags.length == 0)
    {
        auto inferred = resolveInitialTags(opts.repoPath, null);
        opts.initialTags = inferred.tags;
        opts.tagSourceHint = inferred.hint;
    }
    else if (opts.tagSourceHint.length == 0)
        opts.tagSourceHint = "cli";
    return true;
}

/// "Create…" menu for a repository: classification picker then subtype dialog.
void showCreateContentMenu(CreateContentOptions opts)
{
    ContentTypesCatalog catalog;
    if (prepare(catalog, opts))
        pushModal(new ClassificationModal(catalog, opts, "Create…"));
}

/// Open New File flow as a classification picker (Explorer / CLI).
void showNewFileLauncher(CreateContentOptions opts)
{
    ContentTypesCatalog catalog;
    if (prepare(catalog, opts))
        pushModal(new ClassificationModal(catalog, opts, "New File — choose classification"));
}
