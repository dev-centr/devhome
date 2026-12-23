/**
 * Reusable Font Preview & Comparison Lab / Font Browser panel for DevCentr apps.
 *
 * Lets developers compare UI and monospace typefaces side-by-side in the real
 * native/GPU font renderer, adjust size/weight, inspect glyph disambiguation
 * (`0O 1lI 8B`), install to machine (Scriptbook), and view stack-tailored
 * "Install to Project" instructions for the active project selected in Vibrato.
 */
module modules.appearance.font_preview;

import dew.backend.font : preloadSystemFontFamily;
import dui;
import ui.kit;
import ui.context;
import modules.appearance.fonts;
import modules.appearance.font_install;
import modules.appearance.settings;
import modules.infra.ui : openUrlInBrowser;
import std.algorithm : canFind;
import std.conv : to;
import std.file : exists, readText;
import std.format : format;
import std.path : baseName, buildPath;
import std.string : replace, toLower;

struct FontCandidate
{
    string face;
    string category;
    string warehouseUrl;
    bool installableViaScriptbook;
}

static immutable FontCandidate[] defaultFontCandidates = [
    FontCandidate("Google Sans", "UI Sans", "https://fonts.google.com/specimen/Google+Sans", false),
    FontCandidate("Segoe UI Variable Text", "UI Sans", "https://learn.microsoft.com/en-us/windows/apps/design/signature-experiences/typography", false),
    FontCandidate("Segoe UI", "UI Sans", "https://learn.microsoft.com/en-us/typography/font-list/segoe-ui", false),
    FontCandidate(CODE_FONT_CASCADIA_MONO, "Monospace", "https://github.com/microsoft/cascadia-code", true),
    FontCandidate(CODE_FONT_JETBRAINS_MONO, "Monospace", "https://fonts.google.com/specimen/JetBrains+Mono", true),
    FontCandidate(CODE_FONT_FIRA_CODE, "Monospace", "https://fonts.google.com/specimen/Fira+Code", true),
    FontCandidate(CODE_FONT_IOSEVKA, "Monospace", "https://typeof.net/Iosevka/", true),
    FontCandidate(CODE_FONT_MONASPACE, "Monospace", "https://monaspace.githubnext.com/", true),
    FontCandidate("Consolas", "Monospace", "https://learn.microsoft.com/en-us/typography/font-list/consolas", false),
];

/// Stack-tailored instructions for self-hosting / bundling a font in a selected project.
struct ProjectFontGuide
{
    string stackLabel;
    string summary;
    string commands;
    string snippet;
}

ProjectFontGuide buildProjectFontGuide(string face, string projectPath) @trusted
{
    ProjectFontGuide g;
    const slug = face.toLower.replace(" ", "-");
    const pkgSlug = "@fontsource/" ~ slug;

    const hasPkgJson = projectPath.length && exists(buildPath(projectPath, "package.json"));
    const hasDub = projectPath.length
        && (exists(buildPath(projectPath, "dub.json")) || exists(buildPath(projectPath, "dub.sdl")));
    const hasCargo = projectPath.length && exists(buildPath(projectPath, "Cargo.toml"));

    if (hasPkgJson)
    {
        string pkgText;
        try
            pkgText = readText(buildPath(projectPath, "package.json")).toLower;
        catch (Exception)
        {
        }
        if (pkgText.canFind("astro"))
            g.stackLabel = "Node / Astro";
        else if (pkgText.canFind("next"))
            g.stackLabel = "Node / Next.js";
        else if (pkgText.canFind("solid"))
            g.stackLabel = "Node / Solid";
        else if (pkgText.canFind("react"))
            g.stackLabel = "Node / React";
        else
            g.stackLabel = "Node / Web";
        g.summary = "Prefer self-hosted fonts (Fontsource or local .woff2 + preload) so first paint never blocks on Google Fonts CDN.";
        g.commands = "pnpm add " ~ pkgSlug ~ "\n# or copy .woff2 files into public/fonts/";
        g.snippet = "/* In your app entry CSS / layout */\nimport \"" ~ pkgSlug ~ "/400.css\";\nimport \"" ~ pkgSlug ~ "/700.css\";\n\nbody {\n  font-family: \"" ~ face ~ "\", system-ui, sans-serif;\n}";
        return g;
    }
    if (hasDub)
    {
        g.stackLabel = "D / DUB (dew/dui)";
        g.summary = "Bundle the font under assets/fonts/ and register it with dew.backend.font.registerUiFontFamily so GPU Vello renders it cleanly.";
        g.commands = "# Copy " ~ face ~ ".ttf into:\n" ~ buildPath(projectPath, "assets", "fonts");
        g.snippet = "import dew.backend.font : registerUiFontFamily;\nimport std.file : read;\n\nauto raw = cast(const(ubyte)[]) read(\"assets/fonts/" ~ face.replace(" ", "") ~ ".ttf\");\nregisterUiFontFamily(\"" ~ face ~ "\", raw);";
        return g;
    }
    if (hasCargo)
    {
        g.stackLabel = "Rust / Cargo";
        g.summary = "Embed or bundle the .ttf/.otf font inside assets/fonts/ and register it with your renderer's font collection.";
        g.commands = "# Place " ~ face ~ ".ttf into:\n" ~ buildPath(projectPath, "assets", "fonts");
        g.snippet = "const FONT_BYTES: &[u8] = include_bytes!(\"../assets/fonts/" ~ face.replace(" ", "") ~ ".ttf\");\n// Register FONT_BYTES with parley / fontdb / skrifa.";
        return g;
    }

    g.stackLabel = "Generic Project";
    g.summary = "Copy licensed .woff2 / .ttf font files into the project's assets/fonts/ folder and reference them locally.";
    g.commands = "# Download from warehouse and place in:\n" ~ (projectPath.length ? buildPath(projectPath, "assets", "fonts") : "assets/fonts/");
    g.snippet = "@font-face {\n  font-family: \"" ~ face ~ "\";\n  src: url(\"/fonts/" ~ slug ~ ".woff2\") format(\"woff2\");\n  font-display: swap;\n}";
    return g;
}

private ClickHandler makeSelectFontHandler(FontPreviewPanel panel, size_t idx) @trusted
{
    return () @trusted {
        panel.selectedIndex = idx;
        uiRebuild();
    };
}

private ClickHandler makeOpenUrlHandler(string url) @trusted
{
    return () @trusted { openUrlInBrowser(url); };
}

private ClickHandler makeInstallFontHandler(string faceName, string dataRoot) @trusted
{
    return () @trusted {
        auto r = launchFontInstall(faceName, dataRoot);
        uiMessage(r.ok ? "Font Install" : "Install Unavailable", r.message);
    };
}

private ClickHandler makeApplyDefaultUiFontHandler(FontPreviewPanel panel, string faceName) @trusted
{
    return () @trusted {
        auto s = loadAppearanceSettings(panel.dataRoot);
        s.uiFontFamily = faceName;
        saveAppearanceSettings(panel.dataRoot, s);
        uiSetDefaultFont(faceName);
        if (panel.onUiFontChanged !is null)
            panel.onUiFontChanged(faceName);
        else
            uiRebuild();
    };
}

private ClickHandler makeInstallToProjectHandler(FontPreviewPanel panel, string faceName) @trusted
{
    return () @trusted {
        const proj = panel.activeProjectPath();
        if (!proj.length)
            return;
        if (panel.onShowProjectInstallHelp !is null)
            panel.onShowProjectInstallHelp(faceName, proj);
        panel.guideFontFace = faceName;
        panel.guideProjectPath = proj;
        uiRebuild();
    };
}

class FontPreviewPanel
{
    string dataRoot;
    State!string sampleText;
    State!float previewSize = State!float(15f);
    bool previewBold;
    size_t selectedIndex = 3; // Cascadia Mono
    bool[string] installedMap;
    bool probed;
    /// Optional provider returning the project currently selected in Vibrato's Project Browser.
    string delegate() @trusted getSelectedProjectPath;
    /// Optional notification hook when the user applies a new UI font.
    void delegate(string face) @trusted onUiFontChanged;
    /// Optional hook when clicking "Install to Project".
    void delegate(string face, string projectPath) @trusted onShowProjectInstallHelp;
    /// Inline project install guide state (cleared when dismissed).
    string guideFontFace;
    string guideProjectPath;
    private bool preloaded;

    this(string dataRoot)
    {
        this.dataRoot = dataRoot;
        sampleText = "0O 1lI 8B {}[]() -> === !=  The quick brown fox jumps over the lazy dog.";
        preloadCandidates();
        refreshProbes();
    }

    string activeProjectPath() @trusted
    {
        return getSelectedProjectPath !is null ? getSelectedProjectPath() : "";
    }

    void preloadCandidates() @trusted
    {
        if (preloaded)
            return;
        preloaded = true;
        foreach (c; defaultFontCandidates)
            preloadSystemFontFamily(c.face);
    }

    void refreshProbes()
    {
        runAsync("font-preview-probe", () {
            bool[string] res;
            foreach (c; defaultFontCandidates)
            {
                if (c.face == "Google Sans")
                    res[c.face] = true; // Bundled in assets/fonts/
                else if (c.installableViaScriptbook)
                    res[c.face] = isCodeFontInstalled(c.face);
                else
                    res[c.face] = true; // OS stock / check best-effort
            }
            installedMap = res;
        }, (string err) {
            probed = true;
            uiRebuild();
        });
    }

    Widget build() @trusted
    {
        preloadCandidates();
        const px = previewSize.value;
        const projPath = activeProjectPath();
        const hasProject = projPath.length > 0;
        const activeUiFont = loadAppearanceSettings(dataRoot).uiFontFamily;

        Widget[] controls = [
            PageHeader("Font Browser & Comparison",
                "Compare installed UI and monospace fonts in their real typefaces, install fonts to this machine, or view project setup instructions."),
            Card(
                Label("Preview Controls", LabelStyle.headline),
                Field(&sampleText, "Type sample text to compare across fonts…"),
                WideRow(
                    Label(format("Size: %.0f px", px), LabelStyle.secondary),
                    Btn("−", () @trusted {
                        if (previewSize.value > 11f)
                            previewSize = previewSize.value - 1f;
                    }),
                    Btn("+", () @trusted {
                        if (previewSize.value < 24f)
                            previewSize = previewSize.value + 1f;
                    }),
                    Toggle("Bold weight", previewBold, (bool on) @trusted {
                        previewBold = on;
                        uiRebuild();
                    }),
                    Spacer(),
                    Btn("Browse Google Fonts", () @trusted { openUrlInBrowser("https://fonts.google.com/?category=Monospace"); }),
                    Btn("Browse Nerd Fonts", () @trusted { openUrlInBrowser("https://www.nerdfonts.com/font-downloads"); })
                ),
                hasProject
                    ? Alert("Active project: " ~ baseName(projPath),
                        "Install to Project is enabled for " ~ projPath ~ ".", AlertVariant.info)
                    : Muted("Select a project in DevCentr Home's Project Browser to enable Install to Project.")
            ),
        ];

        if (guideFontFace.length)
        {
            const targetProj = guideProjectPath.length ? guideProjectPath : projPath;
            auto guide = buildProjectFontGuide(guideFontFace, targetProj);
            controls ~= Card(
                WideRow(
                    Label("Install \"" ~ guideFontFace ~ "\" to Project", LabelStyle.title3),
                    Badge(guide.stackLabel, BadgeVariant.accent),
                    Spacer(),
                    Btn("Close Guide", () @trusted {
                        guideFontFace = "";
                        guideProjectPath = "";
                        uiRebuild();
                    }, ButtonVariant.secondary)
                ),
                Muted(guide.summary),
                Label("Commands", LabelStyle.headline),
                CodeBlock(guide.commands, 8),
                Label("Snippet", LabelStyle.headline),
                CodeBlock(guide.snippet, 16)
            );
        }

        Widget[] cards;
        foreach (i, cand; defaultFontCandidates)
        {
            const inst = !probed || installedMap.get(cand.face, false);
            const selected = i == selectedIndex;
            const isDefaultUi = cand.face == activeUiFont;
            auto previewLine = Text(sampleText.value.length ? sampleText.value : FONT_PREVIEW_PANGRAM)
                .fontSize(px)
                .bold(previewBold)
                .fontFamily(cand.face)
                .wrap(true);
            auto codeSample = Text("fn render(x: f32) -> bool => x != 0 && x <= 1024; // 0O 1lI")
                .fontSize(px > 13f ? px - 1f : 12f)
                .bold(false)
                .fontFamily(cand.face)
                .wrap(true);

            Act[] acts = [
                Act(selected ? "Selected" : "Compare / Select",
                    makeSelectFontHandler(this, i),
                    selected ? ButtonVariant.accent : ButtonVariant.secondary),
                Act(isDefaultUi ? "Active UI Font" : "Set as UI Font",
                    makeApplyDefaultUiFontHandler(this, cand.face),
                    isDefaultUi ? ButtonVariant.accent : ButtonVariant.bordered),
                Act("Install to Project",
                    makeInstallToProjectHandler(this, cand.face),
                    hasProject ? ButtonVariant.bordered : ButtonVariant.secondary,
                    !hasProject),
                Act("Warehouse Page", makeOpenUrlHandler(cand.warehouseUrl)),
            ];
            if (cand.installableViaScriptbook && !inst)
            {
                acts ~= Act("Install to Machine",
                    makeInstallFontHandler(cand.face, dataRoot),
                    ButtonVariant.bordered);
            }

            cards ~= hintSurface(
                VStack(
                    WideRow(
                        Label(cand.face, LabelStyle.headline),
                        Badge(cand.category, BadgeVariant.secondary),
                        inst ? Badge("Installed", BadgeVariant.accent) : Badge("Not installed", BadgeVariant.outline),
                        Spacer()
                    ),
                    hintSurface(VStack(previewLine, codeSample).spacing(4).padding(10)
                        .width(Length.percent(100)).alignItems(AlignItems.Stretch), SurfaceRole.muted, true),
                    Actions(acts)
                ).spacing(8).padding(12).width(Length.percent(100)).alignItems(AlignItems.Stretch),
                selected ? SurfaceRole.highlightTarget : SurfaceRole.card, true);
        }

        return Col(controls ~ [LongCol(cards, 10)]).spacing(12);
    }
}
