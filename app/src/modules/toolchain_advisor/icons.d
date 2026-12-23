/// Stack Advisor icon registry: colored brand icons for options and terms,
/// monochrome section icons, and decoded example-app preview images.
module modules.toolchain_advisor.icons;

import dui;
import dew.svg : parseSvgIcon;
import modules.toolchain_advisor.assets_data : advisorIconSvg, advisorPreviewPng;
import modules.toolchain_advisor.png_decode : decodePng, DecodedImage;
import std.string : toLower, indexOf;

private IconGlyph*[string] gGlyphs;

/// Colored brand glyph for "key" (file stem under assets/stack-advisor/icons), or null.
const(IconGlyph)* brandGlyph(string key) @trusted nothrow
{
    if (!key.length)
        return null;
    if (auto p = key in gGlyphs)
        return *p;
    IconGlyph* g = null;
    try
    {
        auto svg = advisorIconSvg(key);
        if (svg.length)
        {
            auto parsed = parseSvgIcon(cast(string) svg, key);
            if (parsed.layers.length)
                g = new IconGlyph(parsed.name, parsed.viewBox, parsed.layers);
        }
    }
    catch (Exception)
        g = null;
    gGlyphs[key] = g;
    return g;
}

/// One run of a label: optional leading icon key plus the text.
struct LabelTerm
{
    string icon; /// brand icon key, empty for plain text
    string text;
}

private struct TermRule
{
    string phrase; /// matched case-insensitively
    string icon;
}

/// Longest phrases first so "Visual Studio" wins over "Studio" etc.
private immutable TermRule[] termRules = [
    TermRule("javascript / typescript", "typescript"),
    TermRule("visual studio build tools", "visualstudio"),
    TermRule("docker/podman", "docker"),
    TermRule("windows", "windows"),
    TermRule("win32", "windows"),
    TermRule("winui", "winui"),
    TermRule("wsl2", "linux"),
    TermRule("wsl", "linux"),
    TermRule("linux", "linux"),
    TermRule("ubuntu", "ubuntu"),
    TermRule("freebsd", "freebsd"),
    TermRule("macos", "apple"),
    TermRule("android", "android"),
    TermRule("ios", "apple"),
    TermRule("ssh", "ssh"),
    TermRule("container", "docker"),
    TermRule("docker", "docker"),
    TermRule("podman", "podman"),
    TermRule("webassembly", "webassembly"),
    TermRule("browser", "html5"),
    TermRule("c / c++", "cplusplus"),
    TermRule("c# / .net", "dotnet"),
    TermRule(".net", "dotnet"),
    TermRule("c++", "cplusplus"),
    TermRule("rust", "rust"),
    TermRule("python", "python"),
    TermRule("node", "nodedotjs"),
    TermRule("java", "java"),
    TermRule("kotlin", "kotlin"),
    TermRule("swift", "swift"),
    TermRule("dart", "dart"),
    TermRule("flutter", "flutter"),
    TermRule("zig", "zig"),
    TermRule("ruby", "ruby"),
    TermRule("php", "php"),
    TermRule("haskell", "haskell"),
    TermRule("elixir", "elixir"),
    TermRule("lua", "lua"),
    TermRule("julia", "julia"),
    TermRule("nim", "nim"),
    TermRule("msvc", "visualstudio"),
    TermRule("mingw-w64", "mingww64"),
    TermRule("mingw", "mingww64"),
    TermRule("msys2", "mingww64"),
    TermRule("clang", "llvm"),
    TermRule("llvm", "llvm"),
    TermRule("gcc", "gnu"),
    TermRule("dmd", "d"),
    TermRule("ldc", "d"),
    TermRule("gdc", "d"),
    TermRule("jdk", "java"),
    TermRule("powershell", "powershell"),
    TermRule("gtk", "gnome"),
    TermRule("qt", "qt"),
    TermRule("gnome", "gnome"),
];

private bool isWordChar(char c) @safe pure nothrow
{
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9');
}

/// Split a label into runs, putting a brand icon in front of each distinct term.
LabelTerm[] splitLabelTerms(string label) @trusted
{
    LabelTerm[] result;
    const lower = toLower(label);
    size_t pos = 0;
    size_t plainStart = 0;
    while (pos < label.length)
    {
        const(TermRule)* hit = null;
        foreach (ref rule; termRules)
        {
            if (pos + rule.phrase.length > lower.length)
                continue;
            if (lower[pos .. pos + rule.phrase.length] != rule.phrase)
                continue;
            if (pos > 0 && isWordChar(label[pos - 1]) && isWordChar(rule.phrase[0]))
                continue;
            const end = pos + rule.phrase.length;
            if (end < label.length && isWordChar(label[end]) && isWordChar(rule.phrase[$ - 1]))
                continue;
            hit = &rule;
            break;
        }
        // Single-letter "C" and "D" and "Go" are case-sensitive.
        string specialIcon;
        size_t specialLen = 0;
        if (hit is null && (pos == 0 || !isWordChar(label[pos - 1])))
        {
            if (label[pos] == 'D' && (pos + 1 == label.length || !isWordChar(label[pos + 1])))
            {
                specialIcon = "d";
                specialLen = 1;
            }
            else if (label[pos] == 'C' && (pos + 1 == label.length || !isWordChar(label[pos + 1])))
            {
                specialIcon = "c";
                specialLen = 1;
            }
            else if (label.length - pos >= 2 && label[pos .. pos + 2] == "Go"
                && (pos + 2 == label.length || !isWordChar(label[pos + 2])))
            {
                specialIcon = "go";
                specialLen = 2;
            }
        }
        if (hit !is null || specialLen)
        {
            const len = hit !is null ? hit.phrase.length : specialLen;
            const icon = hit !is null ? hit.icon : specialIcon;
            if (pos > plainStart)
                result ~= LabelTerm("", label[plainStart .. pos]);
            result ~= LabelTerm(icon, label[pos .. pos + len]);
            pos += len;
            plainStart = pos;
            continue;
        }
        pos++;
    }
    if (plainStart < label.length)
        result ~= LabelTerm("", label[plainStart .. $]);
    return result;
}

/// Primary brand icon for an option, used for the large preview and the hierarchy.
string primaryIconForOption(string optionId) @safe pure nothrow
{
    switch (optionId)
    {
    case "windows-native", "windows-console", "windows-desktop", "win32-desktop": return "windows";
    case "windows-wsl2", "wsl-build": return "linux";
    case "linux", "linux-server", "linux-desktop", "gcc-native": return "linux";
    case "macos", "macos-desktop", "apple-clang": return "apple";
    case "freebsd": return "freebsd";
    case "remote", "remote-build": return "ssh";
    case "web": return "html5";
    case "mobile": return "android";
    case "wasm", "emscripten": return "webassembly";
    case "embedded": return "cplusplus";
    case "cpp": return "cplusplus";
    case "c": return "c";
    case "dotnet", "dotnet-sdk": return "dotnet";
    case "rust", "rustup": return "rust";
    case "go", "go-toolchain": return "go";
    case "python", "python-tools": return "python";
    case "node", "node-tools": return "nodedotjs";
    case "d", "dmd", "ldc", "gdc": return "d";
    case "java", "jdk": return "java";
    case "kotlin": return "kotlin";
    case "swift", "swift-toolchain": return "swift";
    case "dart": return "flutter";
    case "flutter-sdk": return "flutter";
    case "zig", "zig-toolchain": return "zig";
    case "ruby": return "ruby";
    case "php": return "php";
    case "haskell": return "haskell";
    case "elixir": return "elixir";
    case "lua": return "lua";
    case "julia": return "julia";
    case "nim": return "nim";
    case "msvc": return "visualstudio";
    case "mingw": return "mingww64";
    case "clang": return "llvm";
    case "container": return "docker";
    case "cross-on-host": return "mingww64";
    case "native-host": return "gnubash";
    case "ci-only": return "github";
    default: return "";
    }
}

/// Monochrome section icon for a step card.
const(IconGlyph)* sectionGlyph(string stepId) @trusted
{
    switch (stepId)
    {
    case "host": return lucideHouse();
    case "target": return lucideLayoutGrid();
    case "language": return lucideCode();
    case "toolchain": return lucideWrench();
    case "execution": return lucideCpu();
    default: return lucideLayers();
    }
}

private DecodedImage[string] gPreviews;
private bool[string] gPreviewMiss;

/// Decoded preview image for an option id. Returns false when none exists.
bool previewImage(string optionId, out DecodedImage img) @trusted nothrow
{
    if (auto p = optionId in gPreviews)
    {
        img = *p;
        return true;
    }
    if (optionId in gPreviewMiss)
        return false;
    try
    {
        auto png = advisorPreviewPng(optionId);
        if (png.length && decodePng(png, img))
        {
            gPreviews[optionId] = img;
            return true;
        }
    }
    catch (Exception)
    {
    }
    gPreviewMiss[optionId] = true;
    return false;
}
