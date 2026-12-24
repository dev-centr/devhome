/// README internationalization standard (`README.<locale>.<ext>`) discovery,
/// BCP 47 locale matching, native endonym lookup, RTL detection, and block parsing.
///
/// Specification: https://docs.devcentr.org/general-knowledge/reference/readme-internationalization/
module modules.repo_tools.readme_i18n;

import std.algorithm : sort, startsWith;
import std.array : join, replace;
import std.file : DirEntry, SpanMode, dirEntries, exists, isDir, read;
import std.path : baseName;
import std.string : indexOf, lineSplitter, strip;

version (Windows)
{
    pragma(lib, "kernel32");
    private extern (Windows) int GetUserDefaultLocaleName(wchar* lpLocaleName, int cchLocaleName) nothrow @nogc;
}

/// Priority order of supported README extensions (earliest wins within the same directory + locale).
immutable string[] readmeExtensions = [
    "md", "markdown", "adoc", "asciidoc", "cmk", "rst", "txt",
];

/// Closed ISO 639-1 2-letter primary language registry (excluding `kr`, commonly misused for Korean `ko`).
private immutable string[] iso639_1 = [
    "aa", "ab", "ae", "af", "ak", "am", "an", "ar", "as", "av", "ay", "az",
    "ba", "be", "bg", "bh", "bi", "bm", "bn", "bo", "br", "bs",
    "ca", "ce", "ch", "co", "cr", "cs", "cu", "cv", "cy",
    "da", "de", "dv", "dz",
    "ee", "el", "en", "eo", "es", "et", "eu",
    "fa", "ff", "fi", "fj", "fo", "fr", "fy",
    "ga", "gd", "gl", "gn", "gu", "gv",
    "ha", "he", "hi", "ho", "hr", "ht", "hu", "hy", "hz",
    "ia", "id", "ie", "ig", "ii", "ik", "io", "is", "it", "iu",
    "ja", "jv",
    "ka", "kg", "ki", "kj", "kk", "kl", "km", "kn", "ko", "ks", "ku", "kv", "kw", "ky",
    "la", "lb", "lg", "li", "ln", "lo", "lt", "lu", "lv",
    "mg", "mh", "mi", "mk", "ml", "mn", "mr", "ms", "mt", "my",
    "na", "nb", "nd", "ne", "ng", "nl", "nn", "no", "nr", "nv", "ny",
    "oc", "oj", "om", "or", "os",
    "pa", "pi", "pl", "ps", "pt",
    "qu",
    "rm", "rn", "ro", "ru", "rw",
    "sa", "sc", "sd", "se", "sg", "si", "sk", "sl", "sm", "sn", "so", "sq", "sr", "ss", "st", "su", "sv", "sw",
    "ta", "te", "tg", "th", "ti", "tk", "tl", "tn", "to", "tr", "ts", "tt", "tw", "ty",
    "ug", "uk", "ur", "uz",
    "ve", "vi", "vo",
    "wa", "wo",
    "xh",
    "yi", "yo",
    "za", "zh", "zu",
];

/// Curated ISO 639-2/3 allowlist for widely translated languages without a 2-letter code.
private immutable string[] iso639_3Allowlist = [
    "ast", "ceb", "ckb", "fil", "haw", "jbo", "kab", "kok",
    "mai", "mni", "nds", "pap", "scn", "tok", "wuu", "yue",
];

private immutable string[] rtlPrimaryTags = [
    "ar", "ckb", "dv", "fa", "he", "iw", "ps", "sd", "ug", "ur", "yi",
];

private immutable string[] rtlScriptTags = [
    "Arab", "Hebr", "Syrc", "Thaa",
];

private struct EndonymEntry
{
    string tag;
    string name;
}

private immutable EndonymEntry[] endonyms = [
    EndonymEntry("af", "Afrikaans"),
    EndonymEntry("ar", "العربية"),
    EndonymEntry("ast", "Asturianu"),
    EndonymEntry("bg", "Български"),
    EndonymEntry("bn", "বাংলা"),
    EndonymEntry("ca", "Català"),
    EndonymEntry("ceb", "Cebuano"),
    EndonymEntry("ckb", "کوردیی ناوەندی"),
    EndonymEntry("cs", "Čeština"),
    EndonymEntry("cy", "Cymraeg"),
    EndonymEntry("da", "Dansk"),
    EndonymEntry("de", "Deutsch"),
    EndonymEntry("el", "Ελληνικά"),
    EndonymEntry("en", "English"),
    EndonymEntry("en-GB", "English (UK)"),
    EndonymEntry("en-US", "English (US)"),
    EndonymEntry("es", "Español"),
    EndonymEntry("es-419", "Español (Latinoamérica)"),
    EndonymEntry("et", "Eesti"),
    EndonymEntry("eu", "Euskara"),
    EndonymEntry("fa", "فارسی"),
    EndonymEntry("fi", "Suomi"),
    EndonymEntry("fil", "Filipino"),
    EndonymEntry("fr", "Français"),
    EndonymEntry("ga", "Gaeilge"),
    EndonymEntry("gl", "Galego"),
    EndonymEntry("he", "עברית"),
    EndonymEntry("hi", "हिन्दी"),
    EndonymEntry("hr", "Hrvatski"),
    EndonymEntry("hu", "Magyar"),
    EndonymEntry("id", "Bahasa Indonesia"),
    EndonymEntry("is", "Íslenska"),
    EndonymEntry("it", "Italiano"),
    EndonymEntry("ja", "日本語"),
    EndonymEntry("ko", "한국어"),
    EndonymEntry("lt", "Lietuvių"),
    EndonymEntry("lv", "Latviešu"),
    EndonymEntry("ms", "Bahasa Melayu"),
    EndonymEntry("nb", "Norsk bokmål"),
    EndonymEntry("nds", "Plattdüütsch"),
    EndonymEntry("nl", "Nederlands"),
    EndonymEntry("no", "Norsk"),
    EndonymEntry("pl", "Polski"),
    EndonymEntry("pt", "Português"),
    EndonymEntry("pt-BR", "Português (Brasil)"),
    EndonymEntry("pt-PT", "Português (Portugal)"),
    EndonymEntry("ro", "Română"),
    EndonymEntry("ru", "Русский"),
    EndonymEntry("sk", "Slovenčina"),
    EndonymEntry("sl", "Slovenščina"),
    EndonymEntry("sr", "Српски"),
    EndonymEntry("sv", "Svenska"),
    EndonymEntry("sw", "Kiswahili"),
    EndonymEntry("ta", "தமிழ்"),
    EndonymEntry("te", "తెలుగు"),
    EndonymEntry("th", "ไทย"),
    EndonymEntry("tr", "Türkçe"),
    EndonymEntry("uk", "Українська"),
    EndonymEntry("ur", "اردو"),
    EndonymEntry("vi", "Tiếng Việt"),
    EndonymEntry("wuu", "吴语"),
    EndonymEntry("yue", "粵語"),
    EndonymEntry("zh", "中文"),
    EndonymEntry("zh-CN", "简体中文"),
    EndonymEntry("zh-HK", "繁體中文 (香港)"),
    EndonymEntry("zh-Hans", "简体中文"),
    EndonymEntry("zh-Hans-CN", "简体中文"),
    EndonymEntry("zh-Hant", "繁體中文"),
    EndonymEntry("zh-Hant-TW", "繁體中文"),
    EndonymEntry("zh-TW", "繁體中文"),
];

struct ReadmeVariant
{
    string locale;
    string declaredLocale;
    string displayName;
    string relPath;
    string fullPath;
    string ext;
    bool isDefault;
    bool isRtl;

    string effectiveLocale() const @safe pure nothrow @nogc
    {
        return locale.length ? locale : declaredLocale;
    }
}

struct ReadmeSet
{
    ReadmeVariant[] variants;
    size_t defaultIndex;

    bool empty() const @safe pure nothrow @nogc
    {
        return variants.length == 0;
    }

    bool hasTranslations() const @safe pure nothrow @nogc
    {
        return variants.length > 1;
    }
}

enum ReadmeBlockKind : ubyte
{
    heading1,
    heading2,
    heading3,
    paragraph,
    listItem,
    codeBlock,
    separator,
}

struct ReadmeBlock
{
    ReadmeBlockKind kind;
    string text;
}

private bool isAsciiAlphaString(string s) @safe pure nothrow @nogc
{
    if (s.length == 0)
        return false;
    foreach (c; s)
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')))
            return false;
    return true;
}

private bool isAsciiDigitString(string s) @safe pure nothrow @nogc
{
    if (s.length == 0)
        return false;
    foreach (c; s)
        if (c < '0' || c > '9')
            return false;
    return true;
}

private char asciiLowerChar(char c) @safe pure nothrow @nogc
{
    return (c >= 'A' && c <= 'Z') ? cast(char)(c + 32) : c;
}

private string asciiLower(string s) @safe pure
{
    char[] buf = new char[](s.length);
    foreach (i, c; s)
        buf[i] = asciiLowerChar(c);
    return buf.idup;
}

private string asciiUpper(string s) @safe pure
{
    char[] buf = new char[](s.length);
    foreach (i, c; s)
        buf[i] = (c >= 'a' && c <= 'z') ? cast(char)(c - 32) : c;
    return buf.idup;
}

private string asciiTitle(string s) @safe pure
{
    if (s.length == 0)
        return s;
    char[] buf = new char[](s.length);
    foreach (i, c; s)
    {
        if (i == 0)
            buf[i] = (c >= 'a' && c <= 'z') ? cast(char)(c - 32) : c;
        else
            buf[i] = asciiLowerChar(c);
    }
    return buf.idup;
}

private bool asciiLowerEqual(string a, string b) @safe pure nothrow @nogc
{
    if (a.length != b.length)
        return false;
    foreach (i; 0 .. a.length)
        if (asciiLowerChar(a[i]) != asciiLowerChar(b[i]))
            return false;
    return true;
}

private ptrdiff_t lastIndexOfChar(string s, char ch) @safe pure nothrow @nogc
{
    for (ptrdiff_t i = cast(ptrdiff_t) s.length - 1; i >= 0; i--)
        if (s[i] == ch)
            return i;
    return -1;
}

private bool isKnownPrimarySubtag(string lowerLang) @safe pure nothrow @nogc
{
    if (lowerLang.length == 2)
    {
        foreach (code; iso639_1)
            if (code == lowerLang)
                return true;
        return false;
    }
    if (lowerLang.length == 3)
    {
        foreach (code; iso639_3Allowlist)
            if (code == lowerLang)
                return true;
        return false;
    }
    return false;
}

bool isValidBcp47Locale(string raw, out string normalized) @safe pure
{
    normalized = "";
    const s = strip(raw);
    if (s.length < 2 || s.length > 15)
        return false;

    string[] parts;
    size_t start = 0;
    foreach (i, c; s)
    {
        if (c == '-')
        {
            if (i == start)
                return false;
            parts ~= s[start .. i];
            start = i + 1;
        }
    }
    if (start >= s.length)
        return false;
    parts ~= s[start .. $];

    if (parts.length < 1 || parts.length > 3)
        return false;

    const p0 = parts[0];
    if ((p0.length != 2 && p0.length != 3) || !isAsciiAlphaString(p0))
        return false;
    const lang = asciiLower(p0);
    if (!isKnownPrimarySubtag(lang))
        return false;

    if (parts.length == 1)
    {
        normalized = lang;
        return true;
    }
    if (parts.length == 2)
    {
        const p1 = parts[1];
        if (p1.length == 4 && isAsciiAlphaString(p1))
        {
            normalized = lang ~ "-" ~ asciiTitle(p1);
            return true;
        }
        if (p1.length == 2 && isAsciiAlphaString(p1))
        {
            normalized = lang ~ "-" ~ asciiUpper(p1);
            return true;
        }
        if (p1.length == 3 && isAsciiDigitString(p1))
        {
            normalized = lang ~ "-" ~ p1;
            return true;
        }
        return false;
    }

    const script = parts[1];
    const region = parts[2];
    if (script.length != 4 || !isAsciiAlphaString(script))
        return false;
    if (!((region.length == 2 && isAsciiAlphaString(region))
        || (region.length == 3 && isAsciiDigitString(region))))
        return false;

    const normRegion = isAsciiAlphaString(region) ? asciiUpper(region) : region;
    normalized = lang ~ "-" ~ asciiTitle(script) ~ "-" ~ normRegion;
    return true;
}

string normalizeEnvLocale(string raw) @safe pure
{
    auto s = strip(raw);
    if (s.length == 0)
        return "";
    const dot = s.indexOf('.');
    if (dot >= 0)
        s = s[0 .. dot];
    const at = s.indexOf('@');
    if (at >= 0)
        s = s[0 .. at];
    const low = asciiLower(s);
    if (low == "c" || low == "posix")
        return "";
    char[] replaced = new char[](s.length);
    foreach (i, c; s)
        replaced[i] = (c == '_') ? '-' : c;
    string norm;
    if (isValidBcp47Locale(replaced.idup, norm))
        return norm;
    return "";
}

string detectSystemLocale() @trusted
{
    import std.process : environment;

    foreach (varName; ["DEVCENTR_README_LOCALE", "LC_ALL", "LC_MESSAGES", "LANG"])
    {
        const val = environment.get(varName, "");
        if (val.length)
        {
            const norm = normalizeEnvLocale(val);
            if (norm.length)
                return norm;
        }
    }

    version (Windows)
    {
        wchar[85] buf;
        const len = GetUserDefaultLocaleName(buf.ptr, cast(int) buf.length);
        if (len > 1)
        {
            import std.conv : to;
            try
            {
                const raw = to!string(buf[0 .. len - 1]);
                const norm = normalizeEnvLocale(raw);
                if (norm.length)
                    return norm;
            }
            catch (Exception)
            {
            }
        }
    }

    return "en";
}

string nativeLocaleName(string locale) @safe pure
{
    string norm;
    if (!isValidBcp47Locale(locale, norm))
        return locale;
    foreach (entry; endonyms)
        if (asciiLowerEqual(entry.tag, norm))
            return entry.name;
    return norm;
}

bool isRtlLocale(string locale) @safe pure nothrow @nogc
{
    if (locale.length < 2)
        return false;
    size_t pos = 0;
    size_t segIdx = 0;
    while (pos <= locale.length)
    {
        size_t end = pos;
        while (end < locale.length && locale[end] != '-')
            end++;
        const seg = locale[pos .. end];
        if (segIdx == 0)
        {
            foreach (p; rtlPrimaryTags)
                if (asciiLowerEqual(seg, p))
                    return true;
        }
        else if (seg.length == 4)
        {
            foreach (sc; rtlScriptTags)
                if (asciiLowerEqual(seg, sc))
                    return true;
        }
        segIdx++;
        if (end >= locale.length)
            break;
        pos = end + 1;
    }
    return false;
}

int readmeExtPriority(string ext) @safe pure nothrow @nogc
{
    foreach (i, candidate; readmeExtensions)
        if (asciiLowerEqual(ext, candidate))
            return cast(int) i;
    return -1;
}

bool parseReadmeName(string fileName, out bool isDefault, out string locale, out string ext) @safe pure
{
    isDefault = false;
    locale = "";
    ext = "";

    const dotLast = lastIndexOfChar(fileName, '.');
    if (dotLast <= 0 || dotLast + 1 >= fileName.length)
        return false;

    const rawExt = asciiLower(fileName[dotLast + 1 .. $]);
    if (readmeExtPriority(rawExt) < 0)
        return false;

    const stemPart = fileName[0 .. dotLast];
    if (asciiLower(stemPart) == "readme")
    {
        isDefault = true;
        ext = rawExt;
        return true;
    }

    const dotFirst = stemPart.indexOf('.');
    if (dotFirst <= 0 || dotFirst + 1 >= stemPart.length)
        return false;
    if (asciiLower(stemPart[0 .. dotFirst]) != "readme")
        return false;

    const rawLocale = stemPart[dotFirst + 1 .. $];
    if (rawLocale.indexOf('.') >= 0)
        return false;

    string norm;
    if (!isValidBcp47Locale(rawLocale, norm))
        return false;

    isDefault = false;
    locale = norm;
    ext = rawExt;
    return true;
}

string detectDeclaredLocale(string content, string ext) @safe pure
{
    const isAdoc = (ext == "adoc" || ext == "asciidoc");
    size_t lineCount = 0;
    foreach (rawLine; content.lineSplitter)
    {
        if (lineCount++ >= 25)
            break;
        const line = strip(rawLine);
        if (line.length == 0)
            continue;

        if (line.startsWith("<!--") && line.length >= 9)
        {
            const closeIdx = line.indexOf("-->");
            if (closeIdx > 4)
            {
                const inner = strip(line[4 .. closeIdx]);
                const colon = inner.indexOf(':');
                if (colon > 0 && asciiLower(strip(inner[0 .. colon])) == "readme-locale")
                {
                    string norm;
                    if (isValidBcp47Locale(strip(inner[colon + 1 .. $]), norm))
                        return norm;
                }
            }
        }

        if (isAdoc)
        {
            if (line.startsWith(":") && line.length > 7)
            {
                const low = asciiLower(line);
                if (low.startsWith(":lang:"))
                {
                    string norm;
                    if (isValidBcp47Locale(strip(line[6 .. $]), norm))
                        return norm;
                }
            }
            if (line.startsWith("//"))
            {
                const inner = strip(line[2 .. $]);
                const colon = inner.indexOf(':');
                if (colon > 0 && asciiLower(strip(inner[0 .. colon])) == "readme-locale")
                {
                    string norm;
                    if (isValidBcp47Locale(strip(inner[colon + 1 .. $]), norm))
                        return norm;
                }
            }
        }
    }
    return "";
}

private string readHead(string path, size_t maxBytes = 4096) @trusted
{
    try
    {
        auto data = cast(const(char)[]) read(path, maxBytes);
        return data.idup;
    }
    catch (Exception)
        return "";
}

private string formatDisplayName(const ReadmeVariant v) @safe pure
{
    if (v.isDefault)
    {
        if (v.declaredLocale.length)
            return nativeLocaleName(v.declaredLocale) ~ " (Default)";
        return "Default";
    }
    return nativeLocaleName(v.locale);
}

ReadmeSet discoverReadmes(string repoPath) @trusted
{
    ReadmeSet result;
    if (!exists(repoPath) || !isDir(repoPath))
        return result;

    ReadmeVariant defaultVar;
    bool hasDefault = false;
    int defaultPrio = int.max;

    struct LocEntry
    {
        ReadmeVariant v;
        bool fromRoot;
        int extPrio;
    }
    LocEntry[string] localized;

    void considerFile(string fullPath, string fileName, string relDir, bool fromRoot)
    {
        bool isDef;
        string loc, ext;
        if (!parseReadmeName(fileName, isDef, loc, ext))
            return;
        const prio = readmeExtPriority(ext);
        if (prio < 0)
            return;
        const relPath = relDir.length ? (relDir ~ "/" ~ fileName) : fileName;

        if (isDef)
        {
            if (!fromRoot)
                return;
            if (!hasDefault || prio < defaultPrio)
            {
                hasDefault = true;
                defaultPrio = prio;
                defaultVar = ReadmeVariant("", "", "", relPath, fullPath, ext, true, false);
            }
            return;
        }

        const key = asciiLower(loc);
        if (auto existing = key in localized)
        {
            if (existing.fromRoot && !fromRoot)
                return;
            if (existing.fromRoot == fromRoot && prio >= existing.extPrio)
                return;
        }
        localized[key] = LocEntry(
            ReadmeVariant(loc, "", "", relPath, fullPath, ext, false, isRtlLocale(loc)),
            fromRoot,
            prio
        );
    }

    string readmeSubDirPath;
    string readmeSubDirName;
    try
    {
        foreach (DirEntry e; dirEntries(repoPath, SpanMode.shallow, false))
        {
            const n = baseName(e.name);
            if (e.isFile)
                considerFile(e.name, n, "", true);
            else if (e.isDir && asciiLower(n) == "readme")
            {
                if (readmeSubDirPath.length == 0 || n == "readme")
                {
                    readmeSubDirPath = e.name;
                    readmeSubDirName = n;
                }
            }
        }
    }
    catch (Exception)
    {
    }

    if (readmeSubDirPath.length)
    {
        try
        {
            foreach (DirEntry e; dirEntries(readmeSubDirPath, SpanMode.shallow, false))
                if (e.isFile)
                    considerFile(e.name, baseName(e.name), readmeSubDirName, false);
        }
        catch (Exception)
        {
        }
    }

    if (hasDefault)
    {
        defaultVar.declaredLocale = detectDeclaredLocale(readHead(defaultVar.fullPath), defaultVar.ext);
        defaultVar.isRtl = isRtlLocale(defaultVar.effectiveLocale);
        defaultVar.displayName = formatDisplayName(defaultVar);
        result.variants ~= defaultVar;
        result.defaultIndex = 0;
    }

    ReadmeVariant[] locs;
    foreach (entry; localized.byValue)
    {
        auto v = entry.v;
        v.displayName = formatDisplayName(v);
        locs ~= v;
    }
    locs.sort!((a, b) => asciiLower(a.locale) < asciiLower(b.locale));
    result.variants ~= locs;

    if (!hasDefault && result.variants.length > 0)
    {
        size_t fallbackIdx = 0;
        bool foundEn = false;
        foreach (i, v; result.variants)
        {
            const low = asciiLower(v.locale);
            if (low == "en")
            {
                fallbackIdx = i;
                break;
            }
            if (!foundEn && low.startsWith("en-"))
            {
                fallbackIdx = i;
                foundEn = true;
            }
        }
        result.defaultIndex = fallbackIdx;
    }

    return result;
}

private string primarySubtag(string lowerTag) @safe pure nothrow @nogc
{
    const dash = lowerTag.indexOf('-');
    return dash >= 0 ? lowerTag[0 .. dash] : lowerTag;
}

private bool isZhHans(string lowerTag) @safe pure nothrow @nogc
{
    return lowerTag == "zh-hans" || lowerTag == "zh-hans-cn" || lowerTag == "zh-cn"
        || lowerTag == "zh-sg" || lowerTag == "zh-hans-sg";
}

private bool isZhHant(string lowerTag) @safe pure nothrow @nogc
{
    return lowerTag == "zh-hant" || lowerTag == "zh-hant-tw" || lowerTag == "zh-tw"
        || lowerTag == "zh-hk" || lowerTag == "zh-mo" || lowerTag == "zh-hant-hk";
}

private ptrdiff_t findExactLocale(const ReadmeSet set, string lowerWant) @safe pure nothrow @nogc
{
    foreach (i, ref v; set.variants)
    {
        const eff = v.effectiveLocale;
        if (eff.length && asciiLowerEqual(eff, lowerWant))
            return cast(ptrdiff_t) i;
    }
    return -1;
}

size_t resolveReadmeIndex(const ReadmeSet set, const(string)[] preferredLocales) @safe pure
{
    if (set.variants.length == 0)
        return 0;

    foreach (rawPref; preferredLocales)
    {
        const trimmed = asciiLower(strip(rawPref));
        if (trimmed.length == 0)
            continue;
        if (trimmed == "default")
            return set.defaultIndex;

        const norm = normalizeEnvLocale(rawPref);
        if (norm.length == 0)
            continue;
        const low = asciiLower(norm);

        const exact = findExactLocale(set, low);
        if (exact >= 0)
            return cast(size_t) exact;

        if (isZhHans(low))
        {
            foreach (cand; ["zh-cn", "zh-hans", "zh-hans-cn"])
            {
                const hit = findExactLocale(set, cand);
                if (hit >= 0)
                    return cast(size_t) hit;
            }
        }
        else if (isZhHant(low))
        {
            foreach (cand; ["zh-tw", "zh-hant", "zh-hant-tw", "zh-hk"])
            {
                const hit = findExactLocale(set, cand);
                if (hit >= 0)
                    return cast(size_t) hit;
            }
        }

        string prefix = low;
        while (true)
        {
            const dash = lastIndexOfChar(prefix, '-');
            if (dash < 0)
                break;
            prefix = prefix[0 .. dash];
            const hit = findExactLocale(set, prefix);
            if (hit >= 0)
                return cast(size_t) hit;
        }

        const wantPrimary = primarySubtag(low);
        const wantHans = isZhHans(low);
        const wantHant = isZhHant(low);

        if (wantHans || wantHant)
        {
            size_t zhCount = 0;
            size_t onlyZhIdx = 0;
            foreach (i, ref v; set.variants)
            {
                const effLow = asciiLower(v.effectiveLocale);
                if (effLow.length && primarySubtag(effLow) == "zh")
                {
                    zhCount++;
                    onlyZhIdx = i;
                }
            }
            if (zhCount == 1)
                return onlyZhIdx;
        }
        else
        {
            foreach (i, ref v; set.variants)
            {
                const effLow = asciiLower(v.effectiveLocale);
                if (effLow.length && primarySubtag(effLow) == wantPrimary)
                    return i;
            }
        }
    }

    return set.defaultIndex;
}

string stripManualLangBar(string content) @safe pure
{
    string cur = content;
    foreach (pair; [
        ["readme-i18n:start", "readme-i18n:end"],
        ["languages:start", "languages:end"],
    ])
    {
        while (true)
        {
            const low = asciiLower(cur);
            const startTag = findCommentMarker(low, pair[0]);
            if (startTag < 0)
                break;
            const endTag = findCommentMarker(low, pair[1], cast(size_t) startTag);
            if (endTag < 0)
                break;
            const closeEnd = cur.indexOf("-->", cast(size_t) endTag);
            if (closeEnd < 0)
                break;
            size_t cutEnd = cast(size_t) closeEnd + 3;
            while (cutEnd < cur.length && (cur[cutEnd] == '\r' || cur[cutEnd] == '\n'))
                cutEnd++;
            cur = cur[0 .. cast(size_t) startTag] ~ cur[cutEnd .. $];
        }
    }
    return cur;
}

private ptrdiff_t findCommentMarker(string lowerContent, string marker, size_t fromIdx = 0) @safe pure
{
    size_t pos = fromIdx;
    while (pos < lowerContent.length)
    {
        const openRel = lowerContent[pos .. $].indexOf("<!--");
        if (openRel < 0)
            return -1;
        const openIdx = pos + cast(size_t) openRel;
        const closeRel = lowerContent[openIdx + 4 .. $].indexOf("-->");
        if (closeRel < 0)
            return -1;
        const closeIdx = openIdx + 4 + cast(size_t) closeRel;
        const inner = strip(lowerContent[openIdx + 4 .. closeIdx]);
        if (inner.startsWith(marker))
            return cast(ptrdiff_t) openIdx;
        pos = closeIdx + 3;
    }
    return -1;
}

private string stripHtmlComments(string s) @safe pure
{
    string cur = s;
    while (true)
    {
        const a = cur.indexOf("<!--");
        if (a < 0)
            break;
        const b = cur[a + 4 .. $].indexOf("-->");
        if (b < 0)
        {
            cur = cur[0 .. a];
            break;
        }
        cur = cur[0 .. a] ~ cur[a + 4 + b + 3 .. $];
    }
    return cur;
}

private string cleanInlineText(string s) @safe pure
{
    string cur = stripHtmlComments(s);
    char[] outBuf;
    size_t i = 0;
    while (i < cur.length)
    {
        if (cur[i] == '<')
        {
            const close = cur[i .. $].indexOf('>');
            if (close >= 0)
            {
                const tag = asciiLower(strip(cur[i + 1 .. i + close]));
                if (tag == "br" || tag == "br/" || tag == "br /")
                    outBuf ~= ' ';
                i += close + 1;
                continue;
            }
        }
        outBuf ~= cur[i];
        i++;
    }
    string t = outBuf.idup;

    while (true)
    {
        const imgStart = t.indexOf("![");
        if (imgStart < 0)
            break;
        const mid = t[imgStart + 2 .. $].indexOf("](");
        if (mid < 0)
            break;
        const urlStart = imgStart + 2 + mid + 2;
        const urlEnd = t[urlStart .. $].indexOf(')');
        if (urlEnd < 0)
            break;
        const alt = t[imgStart + 2 .. imgStart + 2 + mid];
        t = t[0 .. imgStart] ~ (alt.length ? "[" ~ alt ~ "]" : "") ~ t[urlStart + urlEnd + 1 .. $];
    }
    while (true)
    {
        const a = t.indexOf('[');
        if (a < 0)
            break;
        const mid = t[a + 1 .. $].indexOf("](");
        if (mid < 0)
            break;
        const urlStart = a + 1 + mid + 2;
        const urlEnd = t[urlStart .. $].indexOf(')');
        if (urlEnd < 0)
            break;
        const label = t[a + 1 .. a + 1 + mid];
        t = t[0 .. a] ~ label ~ t[urlStart + urlEnd + 1 .. $];
    }

    t = t.replace("&middot;", "·")
         .replace("&amp;", "&")
         .replace("&lt;", "<")
         .replace("&gt;", ">")
         .replace("&quot;", "\"")
         .replace("&#39;", "'")
         .replace("**", "")
         .replace("__", "")
         .replace("`", "");

    return strip(t);
}

private string cleanAdocInline(string s) @safe pure
{
    string t = s;
    while (true)
    {
        const p = t.indexOf("link:");
        if (p < 0)
            break;
        const ob = t[p + 5 .. $].indexOf('[');
        if (ob < 0)
            break;
        const cb = t[p + 5 + ob + 1 .. $].indexOf(']');
        if (cb < 0)
            break;
        const label = t[p + 5 + ob + 1 .. p + 5 + ob + 1 + cb];
        const fallback = t[p + 5 .. p + 5 + ob];
        t = t[0 .. p] ~ (label.length ? label : fallback) ~ t[p + 5 + ob + 1 + cb + 1 .. $];
    }
    return strip(t.replace("`", "").replace("*", ""));
}

ReadmeBlock[] parseReadmeBlocks(string content, string ext, size_t maxBlocks = 160) @safe
{
    ReadmeBlock[] blocks;
    const isAdoc = (ext == "adoc" || ext == "asciidoc");
    const isPlain = (ext == "txt" || ext == "rst");

    void push(ReadmeBlockKind kind, string text)
    {
        if (blocks.length >= maxBlocks)
            return;
        blocks ~= ReadmeBlock(kind, text);
    }

    if (isPlain)
    {
        push(ReadmeBlockKind.codeBlock, strip(content));
        return blocks;
    }

    bool inCode = false;
    string codeFence;
    string[] codeLines;
    string[] paraLines;
    bool inAdocPassthrough = false;
    bool inHtmlComment = false;
    bool skipAdocIfdef = false;

    void flushPara()
    {
        if (paraLines.length == 0)
            return;
        const joined = strip(paraLines.join(" "));
        paraLines = null;
        if (joined.length)
            push(ReadmeBlockKind.paragraph, joined);
    }

    void flushCode()
    {
        if (codeLines.length == 0)
            return;
        push(ReadmeBlockKind.codeBlock, codeLines.join("\n"));
        codeLines = null;
    }

    bool truncated = false;
    foreach (rawLine; content.lineSplitter)
    {
        if (blocks.length >= maxBlocks)
        {
            truncated = true;
            break;
        }
        const trimmed = strip(rawLine);

        if (isAdoc)
        {
            if (trimmed == "++++")
            {
                inAdocPassthrough = !inAdocPassthrough;
                continue;
            }
            if (inAdocPassthrough)
                continue;
            if (trimmed.startsWith("ifdef::") || trimmed.startsWith("ifndef::"))
            {
                skipAdocIfdef = true;
                continue;
            }
            if (trimmed == "endif::[]")
            {
                skipAdocIfdef = false;
                continue;
            }
            if (skipAdocIfdef)
                continue;
            if (trimmed == "----" || trimmed == "....")
            {
                if (inCode)
                {
                    inCode = false;
                    flushCode();
                }
                else
                {
                    flushPara();
                    inCode = true;
                }
                continue;
            }
            if (inCode)
            {
                codeLines ~= rawLine;
                continue;
            }
            if (trimmed.length == 0)
            {
                flushPara();
                continue;
            }
            if (trimmed.startsWith(":") || trimmed.startsWith("[source") || trimmed.startsWith("//")
                || trimmed.startsWith("toc::") || trimmed.startsWith("image::"))
                continue;
            if (trimmed.startsWith("=== "))
            {
                flushPara();
                push(ReadmeBlockKind.heading3, cleanAdocInline(trimmed[4 .. $]));
                continue;
            }
            if (trimmed.startsWith("== "))
            {
                flushPara();
                push(ReadmeBlockKind.heading2, cleanAdocInline(trimmed[3 .. $]));
                continue;
            }
            if (trimmed.startsWith("= "))
            {
                flushPara();
                push(ReadmeBlockKind.heading1, cleanAdocInline(trimmed[2 .. $]));
                continue;
            }
            if (trimmed.startsWith("* ") || trimmed.startsWith("** ") || trimmed.startsWith("- ") || trimmed.startsWith(". "))
            {
                flushPara();
                const sp = trimmed.indexOf(' ');
                push(ReadmeBlockKind.listItem, cleanAdocInline(trimmed[sp + 1 .. $]));
                continue;
            }
            const clean = cleanAdocInline(trimmed);
            if (clean.length)
                paraLines ~= clean;
            continue;
        }

        if (inCode)
        {
            if (trimmed.startsWith(codeFence))
            {
                inCode = false;
                flushCode();
            }
            else
                codeLines ~= rawLine;
            continue;
        }
        if (trimmed.startsWith("```") || trimmed.startsWith("~~~"))
        {
            flushPara();
            inCode = true;
            codeFence = trimmed[0 .. 3];
            continue;
        }
        if (inHtmlComment)
        {
            if (trimmed.indexOf("-->") >= 0)
                inHtmlComment = false;
            continue;
        }
        if (trimmed.startsWith("<!--"))
        {
            if (trimmed.indexOf("-->") < 0)
                inHtmlComment = true;
            continue;
        }
        if (trimmed.length == 0)
        {
            flushPara();
            continue;
        }
        if (trimmed == "---" || trimmed == "***" || trimmed == "___")
        {
            flushPara();
            push(ReadmeBlockKind.separator, "");
            continue;
        }
        if (trimmed.startsWith("### "))
        {
            flushPara();
            push(ReadmeBlockKind.heading3, cleanInlineText(trimmed[4 .. $]));
            continue;
        }
        if (trimmed.startsWith("## "))
        {
            flushPara();
            push(ReadmeBlockKind.heading2, cleanInlineText(trimmed[3 .. $]));
            continue;
        }
        if (trimmed.startsWith("# "))
        {
            flushPara();
            push(ReadmeBlockKind.heading1, cleanInlineText(trimmed[2 .. $]));
            continue;
        }
        if (trimmed.startsWith("- ") || trimmed.startsWith("* ") || trimmed.startsWith("+ "))
        {
            flushPara();
            push(ReadmeBlockKind.listItem, cleanInlineText(trimmed[2 .. $]));
            continue;
        }
        if (trimmed.startsWith("> "))
        {
            flushPara();
            push(ReadmeBlockKind.paragraph, cleanInlineText(trimmed[2 .. $]));
            continue;
        }

        const clean = cleanInlineText(trimmed);
        if (clean.length)
            paraLines ~= clean;
    }

    if (inCode)
        flushCode();
    flushPara();

    if (truncated)
        blocks ~= ReadmeBlock(ReadmeBlockKind.paragraph, "\u2026 (truncated; open the file to view the rest)");

    return blocks;
}
