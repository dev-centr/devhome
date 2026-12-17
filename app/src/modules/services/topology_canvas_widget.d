module modules.services.topology_canvas_widget;

import dui;
import ui.kit;
import modules.services.ai_stack_model;

struct CanvasHit
{
    enum Kind
    {
        none,
        vacancy,
        node,
    }

    Kind kind;
    string roleId;
    string nodeId;
}

/// AI stack layer spine: one column per role (spine order) with its nodes and
/// "+ Add…" / "+ alternative" vacancies. Wide windows lay the columns side by side;
/// narrow windows stack them.
private ClickHandler makeCanvasNodeHit(void delegate(CanvasHit) @safe onHit, string rid, string nid) @trusted
{
    return () @trusted { onHit(CanvasHit(CanvasHit.Kind.node, rid, nid)); };
}

private ClickHandler makeCanvasVacancyHit(void delegate(CanvasHit) @safe onHit, string rid) @trusted
{
    return () @trusted { onHit(CanvasHit(CanvasHit.Kind.vacancy, rid, null)); };
}

Widget TopologySpine(ref AIStackDomainPack pack, const ref AIStackTopologyState state, string selectedNodeId,
    void delegate(CanvasHit) @safe onHit) @trusted
{
    auto roles = sortedRoles(pack.roles);
    Widget[] cols;
    foreach (role; roles)
    {
        auto nodes = nodesForRole(state, role.id);
        const rid = role.id;
        Widget[] k = [Label(role.title, LabelStyle.headline).wrap(true)];
        if (role.memoryBin.length)
            k ~= Label(role.memoryBin, LabelStyle.caption).wrap(true);
        foreach (n; nodes)
        {
            const nid = n.id;
            k ~= ClickRow(Col(Label(n.label.length ? n.label : n.productId).wrap(true),
                Label(n.primary ? "primary" : "alternative", LabelStyle.caption)).spacing(2),
                nid == selectedNodeId, makeCanvasNodeHit(onHit, rid, nid));
        }
        const allowMore = role.cardinality != "1" || nodes.length == 0;
        if (allowMore)
            k ~= Btn(nodes.length ? "+ alternative" : "+ Add…",
                makeCanvasVacancyHit(onHit, rid), ButtonVariant.bordered);
        cols ~= hintSurface(VStack(k).spacing(6).padding(8).alignItems(AlignItems.Stretch), SurfaceRole.muted, true, 8);
    }
    if (!cols.length)
        return Muted("This domain pack defines no layers.");
    const w = contentWidth();
    if (w >= cols.length * 150 + 300)
    {
        foreach (ref c; cols)
            c = c.flexGrow(1).width(0);
        return HStack(cols).spacing(8).alignItems(AlignItems.Start).width(Length.percent(100));
    }
    return LongCol(cols, 8);
}
