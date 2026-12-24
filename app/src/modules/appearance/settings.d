module modules.appearance.settings;

import std.algorithm : equal;
import std.file : exists, readText, write, mkdirRecurse;
import std.path : buildPath, dirName;
import std.json : JSONValue, parseJSON, JSONType;
import std.process : environment;
import std.string : strip, toLower;
import uniconfig.core.atomic_io : atomicWriteFile;

/// Allowed code / terminal monospace faces in DevCentr.
enum string CODE_FONT_CASCADIA_MONO = "Cascadia Mono";
enum string CODE_FONT_JETBRAINS_MONO = "JetBrains Mono";
enum string CODE_FONT_FIRA_CODE = "Fira Code";
enum string CODE_FONT_IOSEVKA = "Iosevka";
/// Primary Monaspace cut for Appearance; other variants are install-detection fallbacks.
enum string CODE_FONT_MONASPACE = "Monaspace Neon";

struct AppearanceSettings
{
    /// Primary monospace face for terminals and code panels. Default: Cascadia Mono.
    string codeFontFace = CODE_FONT_CASCADIA_MONO;
    /// Preview-only ligature demo line in Appearance (the renderer does not apply OpenType features).
    bool codeFontLigatures = false;
    /// When true, Refresh injects and runs the env refresh command without requiring Enter.
    bool envRefreshAutoRun = false;
    /// Terminal shell preference: auto | nushell | powershell | cmd | bash | zsh | fish | sh
    string terminalShell = "auto";
    /// Custom code root override (empty = use CODE_ROOT env var or OS default).
    string codeRoot;
    /// In-app UI zoom factor (`1.0` = 100%, adjusted via Ctrl++ / Ctrl+- or Settings).
    float uiZoom = 1.0f;
    /// Theme preference: system | light | dark
    string themePreference = "system";
    /// Scrollbar interaction mode: proximity | macos
    string scrollbarStyle = "proximity";
    /// Default UI sans font family.
    string uiFontFamily = "Google Sans";
    /// 2D font smoothing policy (`os-default`, `subpixel`, `subpixel-grid`, `grayscale`, `aliased`).
    string fontSmoothing = "os-default";
    /// 2D vector AA policy (`os-default`, `linear-aa`, `srgb-aa`, `crisp`).
    string vectorSmoothing = "os-default";
    /// Selected app icon id (`current` | `legacy`).
    string appIconId = "current";
    /// Check for updates automatically when DevCentr Home launches.
    bool autoCheckUpdates = true;
    /// Auto-open What's new once on the next launch after upgrading.
    bool showWhatsNewAfterUpdate = true;
    /// Last app version whose What's new screen has been seen (or seeded on fresh install).
    string lastSeenChangelogVersion;
    /// Enable volume pressure and stale build-cache threshold warnings.
    bool storageWarningsEnabled = true;
    /// Volume usage percent threshold for warning alerts (50–98).
    int storageDriveWarnPercent = 85;
    /// Volume usage percent threshold for critical alerts (60–99).
    int storageDriveCriticalPercent = 95;
    /// Artifact size threshold in MiB (combined with stale age for warnings).
    int storageArtifactWarnSizeMb = 2048;
    /// Idle age threshold in days (combined with size for warnings).
    int storageStaleWarnDays = 14;
}

string normalizeScrollbarStyle(string pref)
{
    auto p = pref.strip.toLower;
    if (p == "macos" || p == "overlay" || p == "autohide")
        return "macos";
    return "proximity";
}

string normalizeUiFontFamily(string face)
{
    auto f = face.strip;
    return f.length ? f : "Google Sans";
}

bool isAllowedCodeFont(string face)
{
    return face == CODE_FONT_CASCADIA_MONO
        || face == CODE_FONT_JETBRAINS_MONO
        || face == CODE_FONT_FIRA_CODE
        || face == CODE_FONT_IOSEVKA
        || face == CODE_FONT_MONASPACE;
}

string normalizeCodeFontFace(string face)
{
    auto f = face.strip;
    if (f.equal("GitHub Monaspace"))
        return CODE_FONT_MONASPACE;
    if (isAllowedCodeFont(f))
        return f;
    return CODE_FONT_CASCADIA_MONO;
}

string normalizeTerminalShell(string pref)
{
    auto p = pref.strip.toLower;
    foreach (allowed; [
            "auto", "nushell", "nu", "powershell", "pwsh", "cmd",
            "bash", "zsh", "fish", "sh"
        ])
    {
        if (p == allowed)
        {
            if (p == "nu")
                return "nushell";
            if (p == "pwsh")
                return "powershell";
            return p;
        }
    }
    return "auto";
}

/// Comma-separated font faces, tried in order until one exists.
string codeFontFaceList(string primary)
{
    auto p = normalizeCodeFontFace(primary);
    if (p == CODE_FONT_JETBRAINS_MONO)
        return "JetBrains Mono,Cascadia Mono,Consolas,Courier New";
    if (p == CODE_FONT_FIRA_CODE)
        return "Fira Code,Cascadia Mono,JetBrains Mono,Consolas,Courier New";
    if (p == CODE_FONT_IOSEVKA)
        return "Iosevka,Iosevka Fixed,Cascadia Mono,JetBrains Mono,Consolas,Courier New";
    if (p == CODE_FONT_MONASPACE)
        return "Monaspace Neon,Monaspace Argon,Monaspace Radon,Monaspace Krypton,Monaspace Xenon,Cascadia Mono,JetBrains Mono,Consolas,Courier New";
    return "Cascadia Mono,JetBrains Mono,Consolas,Courier New";
}

string appearanceDataRoot()
{
    version (Windows)
    {
        auto home = environment.get("USERPROFILE");
        if (home.length == 0)
            home = environment.get("HOME");
        return buildPath(home, ".dev-center");
    }
    else
    {
        return buildPath(environment.get("HOME"), ".dev-center");
    }
}

AppearanceSettings loadAppearanceSettings(string dataRoot = null)
{
    if (dataRoot is null || dataRoot.length == 0)
        dataRoot = appearanceDataRoot();
    auto path = buildPath(dataRoot, "ui-settings.json");
    AppearanceSettings s;
    if (!exists(path))
        return s;
    try
    {
        auto j = parseJSON(readText(path));
        if ("codeFontFace" in j && j["codeFontFace"].type == JSONType.string)
            s.codeFontFace = normalizeCodeFontFace(j["codeFontFace"].str);
        if ("codeFontLigatures" in j && j["codeFontLigatures"].type == JSONType.true_)
            s.codeFontLigatures = true;
        else if ("codeFontLigatures" in j && j["codeFontLigatures"].type == JSONType.false_)
            s.codeFontLigatures = false;
        if ("envRefreshAutoRun" in j && j["envRefreshAutoRun"].type == JSONType.true_)
            s.envRefreshAutoRun = true;
        else if ("envRefreshAutoRun" in j && j["envRefreshAutoRun"].type == JSONType.false_)
            s.envRefreshAutoRun = false;
        if ("terminalShell" in j && j["terminalShell"].type == JSONType.string)
            s.terminalShell = normalizeTerminalShell(j["terminalShell"].str);
        if ("codeRoot" in j && j["codeRoot"].type == JSONType.string)
            s.codeRoot = j["codeRoot"].str.strip;
        if ("uiZoom" in j && (j["uiZoom"].type == JSONType.float_ || j["uiZoom"].type == JSONType.integer))
        {
            const z = j["uiZoom"].type == JSONType.float_ ? cast(float) j["uiZoom"].floating : cast(float) j["uiZoom"].integer;
            if (z >= 0.6f && z <= 2.5f)
                s.uiZoom = z;
        }
        if ("themePreference" in j && j["themePreference"].type == JSONType.string)
        {
            auto tp = j["themePreference"].str.strip.toLower;
            if (tp == "light" || tp == "dark" || tp == "system")
                s.themePreference = tp;
        }
        if ("scrollbarStyle" in j && j["scrollbarStyle"].type == JSONType.string)
            s.scrollbarStyle = normalizeScrollbarStyle(j["scrollbarStyle"].str);
        if ("uiFontFamily" in j && j["uiFontFamily"].type == JSONType.string)
            s.uiFontFamily = normalizeUiFontFamily(j["uiFontFamily"].str);
        if ("fontSmoothing" in j && j["fontSmoothing"].type == JSONType.string)
        {
            auto fs = j["fontSmoothing"].str.strip.toLower;
            if (fs.length)
                s.fontSmoothing = fs;
        }
        if ("vectorSmoothing" in j && j["vectorSmoothing"].type == JSONType.string)
        {
            auto vs = j["vectorSmoothing"].str.strip.toLower;
            if (vs.length)
                s.vectorSmoothing = vs;
        }
        if ("appIconId" in j && j["appIconId"].type == JSONType.string)
        {
            auto ic = j["appIconId"].str.strip.toLower;
            if (ic.length)
                s.appIconId = ic;
        }
        if ("autoCheckUpdates" in j)
        {
            if (j["autoCheckUpdates"].type == JSONType.true_)
                s.autoCheckUpdates = true;
            else if (j["autoCheckUpdates"].type == JSONType.false_)
                s.autoCheckUpdates = false;
        }
        if ("showWhatsNewAfterUpdate" in j)
        {
            if (j["showWhatsNewAfterUpdate"].type == JSONType.true_)
                s.showWhatsNewAfterUpdate = true;
            else if (j["showWhatsNewAfterUpdate"].type == JSONType.false_)
                s.showWhatsNewAfterUpdate = false;
        }
        if ("lastSeenChangelogVersion" in j && j["lastSeenChangelogVersion"].type == JSONType.string)
            s.lastSeenChangelogVersion = j["lastSeenChangelogVersion"].str.strip;
        if ("storageWarningsEnabled" in j)
        {
            if (j["storageWarningsEnabled"].type == JSONType.true_)
                s.storageWarningsEnabled = true;
            else if (j["storageWarningsEnabled"].type == JSONType.false_)
                s.storageWarningsEnabled = false;
        }
        if ("storageDriveWarnPercent" in j && j["storageDriveWarnPercent"].type == JSONType.integer)
        {
            const v = cast(int) j["storageDriveWarnPercent"].integer;
            if (v >= 50 && v <= 98)
                s.storageDriveWarnPercent = v;
        }
        if ("storageDriveCriticalPercent" in j && j["storageDriveCriticalPercent"].type == JSONType.integer)
        {
            const v = cast(int) j["storageDriveCriticalPercent"].integer;
            if (v >= 60 && v <= 99)
                s.storageDriveCriticalPercent = v;
        }
        if (s.storageDriveCriticalPercent <= s.storageDriveWarnPercent)
            s.storageDriveCriticalPercent = s.storageDriveWarnPercent + 5 <= 99 ? s.storageDriveWarnPercent + 5 : 99;
        if ("storageArtifactWarnSizeMb" in j && j["storageArtifactWarnSizeMb"].type == JSONType.integer)
        {
            const v = cast(int) j["storageArtifactWarnSizeMb"].integer;
            if (v >= 128 && v <= 102400)
                s.storageArtifactWarnSizeMb = v;
        }
        if ("storageStaleWarnDays" in j && j["storageStaleWarnDays"].type == JSONType.integer)
        {
            const v = cast(int) j["storageStaleWarnDays"].integer;
            if (v >= 1 && v <= 365)
                s.storageStaleWarnDays = v;
        }
    }
    catch (Exception) { }
    return s;
}

void saveAppearanceSettings(string dataRoot, AppearanceSettings s)
{
    auto path = buildPath(dataRoot, "ui-settings.json");
    auto dir = dirName(path);
    if (!exists(dir))
        mkdirRecurse(dir);
    s.codeFontFace = normalizeCodeFontFace(s.codeFontFace);
    s.terminalShell = normalizeTerminalShell(s.terminalShell);

    JSONValue j = parseJSON("{}");
    if (exists(path))
    {
        try
        {
            auto loaded = parseJSON(readText(path));
            if (loaded.type == JSONType.object)
                j = loaded;
        }
        catch (Exception) { }
    }

    j["codeFontFace"] = JSONValue(s.codeFontFace);
    j["codeFontLigatures"] = JSONValue(s.codeFontLigatures);
    j["envRefreshAutoRun"] = JSONValue(s.envRefreshAutoRun);
    j["terminalShell"] = JSONValue(s.terminalShell);
    j["codeRoot"] = JSONValue(s.codeRoot);
    j["uiZoom"] = JSONValue(cast(double) s.uiZoom);
    j["themePreference"] = JSONValue(s.themePreference);
    j["scrollbarStyle"] = JSONValue(normalizeScrollbarStyle(s.scrollbarStyle));
    j["uiFontFamily"] = JSONValue(normalizeUiFontFamily(s.uiFontFamily));
    j["fontSmoothing"] = JSONValue(s.fontSmoothing);
    j["vectorSmoothing"] = JSONValue(s.vectorSmoothing);
    j["appIconId"] = JSONValue(s.appIconId);
    j["autoCheckUpdates"] = JSONValue(s.autoCheckUpdates);
    j["showWhatsNewAfterUpdate"] = JSONValue(s.showWhatsNewAfterUpdate);
    j["lastSeenChangelogVersion"] = JSONValue(s.lastSeenChangelogVersion);
    j["storageWarningsEnabled"] = JSONValue(s.storageWarningsEnabled);
    j["storageDriveWarnPercent"] = JSONValue(s.storageDriveWarnPercent);
    j["storageDriveCriticalPercent"] = JSONValue(s.storageDriveCriticalPercent);
    j["storageArtifactWarnSizeMb"] = JSONValue(s.storageArtifactWarnSizeMb);
    j["storageStaleWarnDays"] = JSONValue(s.storageStaleWarnDays);
    atomicWriteFile(path, j.toPrettyString());
}
