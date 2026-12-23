/// Structured in-app changelog highlights for DevCentr Home ("What's new").
module modules.infra.changelog_data;

struct ChangelogHighlight
{
    string icon; /// "grid" | "layers" | "download" | "settings" | "code" | "shield"
    string title;
    string body;
    string settingTarget; /// optional Settings section/item ID
    string actionLabel;
}

struct ChangelogRelease
{
    string version_;
    string summary;
    string fullNotesHost;
    string fullNotesUrl;
    immutable(ChangelogHighlight)[] items;
}

static immutable ChangelogRelease[] devHomeChangelogReleases = [
    ChangelogRelease(
        "0.4.0",
        "DevCentr Home now uses a calm nested workspace, square full-color app cards with noun titles, and script-installed standalone tools.",
        "GitHub",
        "https://github.com/dev-centr/devhome/releases/tag/v0.4.0",
        [
            ChangelogHighlight(
                "grid",
                "Square full-color launcher cards",
                "Wide text-heavy home cards are replaced by a clean grid of square tiles featuring each app's full-color icon and crisp noun titles like Projects, Tools, and Storage."
            ),
            ChangelogHighlight(
                "layers",
                "Nested workspace instead of a flat sidebar maze",
                "14 flat sidebar entries are consolidated into five clear areas: Home, Project Browser, Tools, Environments, and Storage — with a collapsible sidebar toggle for pure launcher focus."
            ),
            ChangelogHighlight(
                "download",
                "Unbundled DevCentr tools",
                "Standalone apps including Projects, Vibrato, Meditation, UniConfig, Font Browser, Chat Atlas, Rundock, and Pathman install through the same equivalence-rules-cli scripting pipeline.",
                "workspace.sources",
                "Open this setting"
            ),
            ChangelogHighlight(
                "settings",
                "Real UniConfig and Settings icons",
                "Fixed the misplaced Vibrato mark on the UniConfig and Settings footer links. Settings now links directly to UniConfig for editing ui-settings.json and engine defaults.",
                "appearance.scrollbars",
                "Open this setting"
            ),
            ChangelogHighlight(
                "code",
                "Meditation editor integration",
                "Launch or install Meditation — DevCentr's fast native code editor with warm-resident launcher, memory-mapped open, and Alt+Z soft-wrap — directly from Home."
            ),
        ]
    ),
];
