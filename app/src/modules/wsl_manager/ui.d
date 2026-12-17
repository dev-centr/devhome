module modules.wsl_manager.ui;

import dui;
import ui.kit;
import ui.context;
import modules.wsl_manager.model;
import modules.wsl_manager.guide_loader;
import modules.infra.ui : openUrlInBrowser;
import std.conv : to;

/// WSL distro list + educational guide + links to official Settings / docs.
class WslManagerPanel
{
    DistroGuide _guide;
    WslDistro[] _distros;
    size_t _selected;
    string _status;
    bool _loading;

    this(DistroGuide guide)
    {
        _guide = guide;
    }

    /// Re-list distros (wsl.exe runs on a background thread, no console).
    void refresh()
    {
        version (Windows)
        {
            if (_loading)
                return;
            _loading = true;
            _status = "Listing distros…";
            bool avail;
            WslDistro[] list;
            runAsync("wsl-list", () {
                avail = wslAvailable();
                if (avail)
                    list = listInstalledDistros();
            }, (string err) {
                _loading = false;
                _distros = list;
                _selected = 0;
                if (err.length)
                    _status = "Could not list distros: " ~ err;
                else if (!avail)
                    _status = "wsl.exe not found. Install WSL from Microsoft docs or run: wsl --install";
                else if (!list.length)
                    _status = "No distros listed. Install one from the Store or: wsl --install -d Ubuntu-24.04";
                else
                {
                    string defName;
                    foreach (d; list)
                        if (d.isDefault)
                            defName = d.name;
                    _status = "Found " ~ to!string(list.length) ~ " distro(s)."
                        ~ (defName.length ? (" Default: " ~ defName) : " (no default marker parsed)")
                        ~ "  |  WSL Settings = global VM config; this page = distro choice + education.";
                }
            });
        }
        else
            _status = "WSL management is Windows-only.";
    }

    private ClickHandler makeDistroSelect(size_t idx) @trusted
    {
        return () @trusted { _selected = idx; uiRebuild(); };
    }

    Widget build() @trusted
    {
        Widget[] kids;
        if (_guide.intro.length)
            kids ~= Muted(_guide.intro);
        kids ~= Actions(Act("Refresh list", () @trusted { refresh(); }, ButtonVariant.secondary, _loading),
            Act("Open WSL Settings", () @trusted { openSettings(); }),
            Act("Distro comparison docs", () @trusted { openUrlInBrowser(_guide.docsComparisonUrl); }),
            Act("Setup how-to", () @trusted { openUrlInBrowser(_guide.docsSetupUrl); }),
            Act("Microsoft WSL docs", () @trusted { openUrlInBrowser(_guide.microsoftWslDocsUrl); }));
        if (_status.length)
            kids ~= Muted(_status);

        Widget[] rows = [Label("Installed distros", LabelStyle.headline)];
        foreach (i, d; _distros)
        {
            rows ~= TextRow((d.isDefault ? "★ " : "   ") ~ d.name ~ "  [" ~ d.state ~ "]  WSL" ~ d.version_,
                _selected == i, makeDistroSelect(i));
        }
        if (!_distros.length)
            rows ~= Muted(_loading ? "Loading…" : "None");
        rows ~= Row(Btn("Set as default", () @trusted { setDefault(); }));
        enum listW = 340f;
        auto left = Card(rows);
        auto right = Card(detail(contentWidth() >= 860 ? wrapBesideList(listW) : wrapInPane(contentWidth())));
        if (contentWidth() >= 860)
            kids ~= HStack(VStack(left).width(listW).alignItems(AlignItems.Stretch),
                VStack(right).flexGrow(1).alignItems(AlignItems.Stretch)).spacing(masterDetailGapPx)
                .alignItems(AlignItems.Start).width(Length.percent(100));
        else
            kids ~= [left, right];
        return Col(kids).spacing(10);
    }

    private void openSettings()
    {
        string via;
        if (openWslSettings(via))
            uiMessage("WSL Settings", "Opened official WSL Settings (" ~ via ~ "). Use it for memory/CPU/networking (.wslconfig).");
        else
        {
            openUrlInBrowser(_guide.wslSettingsDocsUrl.length > 0 ? _guide.wslSettingsDocsUrl
                    : "https://learn.microsoft.com/windows/wsl/wsl-config");
            uiMessage("WSL Settings", "Could not launch the Settings app on this PC. Opened Microsoft docs instead. Look for “WSL Settings” in the Start menu after updating WSL.");
        }
    }

    private void setDefault()
    {
        if (_selected >= _distros.length)
        {
            uiMessage("WSL", "Select a distro first.");
            return;
        }
        auto d = _distros[_selected];
        auto guide = findGuideForName(_guide, d.name);
        if (guide.id == "managed")
        {
            uiMessage("WSL", "Refusing to set an engine-managed distro (Docker/Podman) as default. Pick Ubuntu LTS or another real workstation distro.");
            return;
        }
        string err;
        if (!setDefaultDistro(d.name, err))
        {
            uiMessage("WSL", err.length ? err : "Failed to set default.");
            return;
        }
        uiMessage("WSL", "Default distro set to " ~ d.name);
        refresh();
    }

    private Widget detail(float w)
    {
        version (Windows)
        {
        }
        else
            return Muted("Open this page on Windows to list distros and launch WSL Settings.");
        if (_selected >= _distros.length)
            return Muted(_distros.length ? "Select a distribution." : "No installed distributions detected.");
        auto d = _distros[_selected];
        auto g = findGuideForName(_guide, d.name);
        Widget[] k = [
            Label(d.name, LabelStyle.title2),
            Label("State: " ~ d.state ~ "    WSL version: " ~ d.version_ ~ (d.isDefault ? "    (default)" : ""), LabelStyle.tertiary),
            Row(Label(g.role, LabelStyle.headline), g.id == "managed" ? Badge("Engine-managed", BadgeVariant.destructive)
                : Badge(g.id.length ? g.id : "distro", BadgeVariant.secondary)),
            Label(g.title, LabelStyle.body),
        ];
        if (g.summary.length)
            k ~= [Label("Overview", LabelStyle.headline), Para(g.summary, LabelStyle.body, w)];
        if (g.preferWhen.length)
            k ~= [Label("Prefer when", LabelStyle.headline), Muted(g.preferWhen, w)];
        if (g.avoidWhen.length)
            k ~= [Label("Avoid when", LabelStyle.headline), Muted(g.avoidWhen, w)];
        k ~= Muted("Official WSL Settings configures the shared WSL2 VM (.wslconfig). It does not replace picking which distro is default—that is still wsl --set-default (or the button on the left).", w);
        return LongCol(k, 6);
    }
}
