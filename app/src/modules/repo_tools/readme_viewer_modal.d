/// In-app localized README viewer modal for DevCentr Home's fallback Project Browser.
module modules.repo_tools.readme_viewer_modal;

import std.file : readText;

import dui;
import ui.context : uiRebuild;
import ui.kit;
import ui.modal;

import modules.infra.os_open : openPath;
import modules.repo_tools.hallmark_toolbar : showEditorSelectorDialog;
import modules.repo_tools.readme_i18n;

/// Modal displaying a repository's README with automatic locale matching and switching.
/// Uses a fixed-height `ScrollBox` so switching languages never resizes the dialog or shifts controls.
final class ReadmeViewerModal : Modal
{
    string repoPath;
    ReadmeSet readmes;
    size_t selectedIndex;
    string activeContent;
    ReadmeBlock[] activeBlocks;

    this(string repoPath, string initialLocale = "")
    {
        super("README \u2014 " ~ repoPath);
        this.repoPath = repoPath;
        this.readmes = discoverReadmes(repoPath);
        if (!readmes.empty)
        {
            const pref = initialLocale.length ? initialLocale : detectSystemLocale();
            loadVariant(resolveReadmeIndex(readmes, [pref]));
        }
    }

    private void loadVariant(size_t idx) @trusted
    {
        if (readmes.empty || idx >= readmes.variants.length)
        {
            activeContent = "";
            activeBlocks = null;
            return;
        }
        selectedIndex = idx;
        const v = readmes.variants[idx];
        string raw;
        try
            raw = readText(v.fullPath);
        catch (Exception)
            raw = "";
        activeContent = readmes.hasTranslations ? stripManualLangBar(raw) : raw;
        activeBlocks = parseReadmeBlocks(activeContent, v.ext);
    }

    override Widget[] actions() @trusted
    {
        if (readmes.empty)
            return null;
        const fp = readmes.variants[selectedIndex].fullPath;
        return [
            Btn("Open With\u2026", () @trusted { showEditorSelectorDialog(fp); }),
            Btn("Open External", () @trusted { openPath(fp); }, ButtonVariant.accent),
        ];
    }

    override Widget build() @trusted
    {
        if (readmes.empty)
            return Muted("No README found in this repository.");

        const v = readmes.variants[selectedIndex];
        const eff = v.effectiveLocale;
        Widget[] metaRow = [
            Badge(v.relPath, BadgeVariant.secondary),
        ];
        if (eff.length)
            metaRow ~= Badge(eff, BadgeVariant.accent);
        if (v.isRtl)
            metaRow ~= Badge("RTL", BadgeVariant.outline);

        Widget[] header = [
            HStack(metaRow).spacing(6).alignItems(AlignItems.Center).width(Length.percent(100)),
        ];

        if (readmes.hasTranslations)
        {
            const(char)[][] labels;
            labels.reserve(readmes.variants.length);
            foreach (ref item; readmes.variants)
            {
                const itemEff = item.effectiveLocale;
                labels ~= item.isDefault
                    ? (itemEff.length ? item.displayName ~ " \u00b7 " ~ itemEff : "Default")
                    : item.displayName ~ " (" ~ item.locale ~ ")";
            }
            header ~= Chips(labels, selectedIndex, (size_t i) @safe {
                loadVariant(i);
                uiRebuild();
            }, contentWidth() - 48f);
        }

        const wrapW = contentWidth() > 140f ? contentWidth() - 72f : 240f;
        Widget[] bodyRows;
        if (activeBlocks.length == 0)
            bodyRows ~= Muted("(Empty README)");
        else
        {
            foreach (b; activeBlocks)
            {
                final switch (b.kind)
                {
                case ReadmeBlockKind.heading1:
                    bodyRows ~= Para(b.text, LabelStyle.title2, wrapW);
                    break;
                case ReadmeBlockKind.heading2:
                    bodyRows ~= Para(b.text, LabelStyle.title3, wrapW);
                    break;
                case ReadmeBlockKind.heading3:
                    bodyRows ~= Para(b.text, LabelStyle.headline, wrapW);
                    break;
                case ReadmeBlockKind.paragraph:
                    bodyRows ~= Para(b.text, LabelStyle.body, wrapW);
                    break;
                case ReadmeBlockKind.listItem:
                    bodyRows ~= Para("\u2022 " ~ b.text, LabelStyle.body, wrapW);
                    break;
                case ReadmeBlockKind.codeBlock:
                    bodyRows ~= hintSurface(Para(b.text, LabelStyle.secondary, wrapW - 16f),
                        SurfaceRole.muted, true, 6f);
                    break;
                case ReadmeBlockKind.separator:
                    bodyRows ~= Separator();
                    break;
                }
            }
        }

        // Fixed-height scroll viewport keeps outer dialog height stable across language switches.
        auto viewport = ScrollBox("readme-viewer", 460f, LongCol(bodyRows, 8));
        return Col(header ~ [Separator(), viewport]).spacing(10);
    }
}

/// Open the localized README viewer modal for `repoPath`.
void showReadmeViewer(string repoPath, string initialLocale = "")
{
    pushModal(new ReadmeViewerModal(repoPath, initialLocale));
}
