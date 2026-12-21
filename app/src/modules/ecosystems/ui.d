module modules.ecosystems.ui;

import dui;
import ui.kit;
import modules.ecosystems.model;
import modules.infra.ui : openUrlInBrowser;
import modules.ui.advisory_banner : AdvisoryBanner;

/// Deep management surface for one language ecosystem (advisory + bridge tools).
class EcosystemManagerPanel
{
    EcosystemDefinition _def;
    string _docsUrl;
    string _setupHowToUrl;

    this(EcosystemDefinition def, string docsUrl = defaultTcpDocsUrl, string setupHowToUrl = null)
    {
        _def = def;
        _docsUrl = docsUrl.length > 0 ? docsUrl : defaultTcpDocsUrl;
        _setupHowToUrl = setupHowToUrl;
    }

    Widget build() @trusted
    {
        auto def = _def;
        Widget[] kids = [Label("Control plane: " ~ controlPlaneStatusLabel(def.controlPlane.status), LabelStyle.title3)];
        if (def.controlPlane.entrypoint.length)
            kids ~= Muted("Official entrypoint: " ~ def.controlPlane.entrypoint);
        Act[] acts = [Act("Toolchain Management docs", () @trusted { openUrlInBrowser(_docsUrl); })];
        if (_setupHowToUrl.length)
            acts ~= Act("Setup how-to", () @trusted { openUrlInBrowser(_setupHowToUrl); });
        kids ~= Actions(acts);

        if (def.controlPlane.communityTools.length)
        {
            Widget[] b = [Label("Community bridge tools", LabelStyle.headline),
                Muted("Use these until the ecosystem ships an official Toolchain Control Plane in its main entrypoint.")];
            foreach (tool; def.controlPlane.communityTools)
                b ~= Label("• " ~ tool);
            kids ~= Card(b);
        }
        if (def.runtimes.length)
        {
            Widget[] b = [Label("Runtimes", LabelStyle.headline)];
            foreach (rt; def.runtimes)
                b ~= Label("• " ~ (rt.name.length ? rt.name : rt.id));
            kids ~= Card(b);
        }
        if (def.packageManagers.length)
        {
            Widget[] b = [Label("Package managers", LabelStyle.headline)];
            foreach (pm; def.packageManagers)
            {
                string label = pm.name.length ? pm.name : pm.id;
                if (pm.status.length)
                    label ~= " [" ~ pm.status ~ "]";
                b ~= Label("• " ~ label);
                if (pm.notes.length)
                    b ~= Muted("   " ~ pm.notes);
            }
            kids ~= Card(b);
        }
        if (def.storage.present)
        {
            const w = contentWidth() - 48f;
            Widget[] b = [Label("Storage & Cache Profile", LabelStyle.headline)];
            if (def.storage.dedupModel.length)
                b ~= Label("Deduplication model: " ~ def.storage.dedupModel);
            if (def.storage.dedupNotes.length)
                b ~= Muted(def.storage.dedupNotes, w);
            if (def.storage.artifactPaths.length)
            {
                string joined;
                foreach (i, ap; def.storage.artifactPaths)
                    joined ~= (i > 0 ? ", " : "") ~ ap;
                b ~= Muted("Tracked artifact folders: " ~ joined, w);
            }
            if (def.storage.cleanHint.length)
                b ~= Muted("Cleanup: " ~ def.storage.cleanHint, w);
            kids ~= Card(b);
        }
        return Col(kids).spacing(10);
    }
}

string controlPlaneStatusLabel(ControlPlaneStatus s)
{
    final switch (s)
    {
    case ControlPlaneStatus.missing:
        return "missing (no official plane)";
    case ControlPlaneStatus.community:
        return "community bridges only";
    case ControlPlaneStatus.official:
        return "official";
    }
}

/// Page-top advisory when the ecosystem definition requires it; otherwise an
/// invalid widget (check `.id.valid`).
Widget controlPlaneAdvisory(EcosystemDefinition def, string docsUrl = defaultTcpDocsUrl) @trusted
{
    if (!def.showAdvisory())
        return Widget.init;
    return AdvisoryBanner(defaultTcpAdvisoryCopy, docsUrl, true);
}
