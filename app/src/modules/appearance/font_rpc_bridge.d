/**
 * Bidirectional `protorpc` bridge hosted by DevCentr Vibrato so the standalone
 * Font Browser (`dev-centr/font-browser`) can query the active project, apply UI
 * fonts live, and surgically patch font declarations inside the active repo.
 *
 * Field numbers match `font-browser/proto/font_browser.proto` identically.
 */
module modules.appearance.font_rpc_bridge;

import protorpc;
import std.algorithm : startsWith;
import std.conv : to;
import std.file : exists, readText;
import std.path : absolutePath, baseName, buildNormalizedPath;
import std.string : indexOf, replace, splitLines, strip, toLower;
import uniconfig.core.atomic_io : atomicWriteFile;

enum string fontBrowserPipeName = "devcentr-vibrato-fonts";

enum string methodGetActiveProject = "/devcentr.fontbrowser.v1.FontBrowserBridge/GetActiveProject";
enum string methodApplyUiFont = "/devcentr.fontbrowser.v1.FontBrowserBridge/ApplyUiFont";
enum string methodApplyFontToEditorSelection = "/devcentr.fontbrowser.v1.FontBrowserBridge/ApplyFontToEditorSelection";

struct RpcEmpty
{
    mixin AssertValidProtoSchema!RpcEmpty;
}

struct RpcActiveProjectInfo
{
    @protoField(1) string repoPath;
    @protoField(2) string projectName;
    @protoField(3) string detectedStack;
    @protoField(4) bool isDark;
    @protoField(5) float userZoom = 1.0f;
    mixin AssertValidProtoSchema!RpcActiveProjectInfo;
}

struct RpcApplyFontRequest
{
    @protoField(1) string fontFamily;
    mixin AssertValidProtoSchema!RpcApplyFontRequest;
}

struct RpcEditorFontPatch
{
    @protoField(1) string filePath;
    @protoField(2) uint lineNumber;
    @protoField(3) string oldFont;
    @protoField(4) string newFont;
    mixin AssertValidProtoSchema!RpcEditorFontPatch;
}

struct RpcActionResult
{
    @protoField(1) bool ok;
    @protoField(2) string message;
    mixin AssertValidProtoSchema!RpcActionResult;
}

struct FontRpcBridgeCallbacks
{
    string delegate() @trusted getActiveRepoPath;
    bool delegate() @trusted getIsDark;
    float delegate() @trusted getUserZoom;
    void delegate(string face) @trusted onApplyUiFont;
    void delegate(string msg) @trusted onStatusMessage;
}

private bool isPathInsideRepo(string repoPath, string filePath) @trusted
{
    if (!repoPath.length || !filePath.length)
        return false;
    const normRepo = buildNormalizedPath(absolutePath(repoPath)).toLower;
    const normFile = buildNormalizedPath(absolutePath(filePath)).toLower;
    if (!normFile.startsWith(normRepo))
        return false;
    return normFile.length == normRepo.length || normFile[normRepo.length] == '\\' || normFile[normRepo.length] == '/';
}

/// Surgically replace `oldFont` with `newFont` on `lineNumber` (1-based) inside `repoPath`.
RpcActionResult patchFontDeclarationInFile(string repoPath, const ref RpcEditorFontPatch patch) @trusted
{
    if (!isPathInsideRepo(repoPath, patch.filePath))
        return RpcActionResult(false, "Target file is outside the active repository.");
    if (!exists(patch.filePath))
        return RpcActionResult(false, "File does not exist: " ~ patch.filePath);
    if (!patch.newFont.length)
        return RpcActionResult(false, "New font name is empty.");
    if (patch.lineNumber == 0)
        return RpcActionResult(false, "Invalid line number.");

    try
    {
        const text = readText(patch.filePath);
        auto lines = text.splitLines();
        const idx = cast(size_t)(patch.lineNumber - 1);
        if (idx >= lines.length)
            return RpcActionResult(false, "Line number out of range.");
        const orig = lines[idx];
        string updated;
        if (patch.oldFont.length && orig.indexOf(patch.oldFont) >= 0)
            updated = orig.replace(patch.oldFont, patch.newFont);
        else
            return RpcActionResult(false, "Font token '" ~ patch.oldFont ~ "' not found on line " ~ to!string(patch.lineNumber));

        lines[idx] = updated;
        string joined;
        foreach (i, l; lines)
        {
            if (i > 0)
                joined ~= "\n";
            joined ~= l;
        }
        if (text.length && text[$ - 1] == '\n')
            joined ~= "\n";
        atomicWriteFile(patch.filePath, joined);
        return RpcActionResult(true, "Replaced '" ~ patch.oldFont ~ "' with '" ~ patch.newFont ~ "' at line " ~ to!string(patch.lineNumber));
    }
    catch (Exception ex)
    {
        return RpcActionResult(false, "Patch failed: " ~ ex.msg);
    }
}

/// Build an `RpcDispatcher` wired to Vibrato's callbacks.
RpcDispatcher createFontRpcDispatcher(FontRpcBridgeCallbacks cb) @trusted
{
    auto disp = new RpcDispatcher();
    registerProto!(RpcEmpty, RpcActiveProjectInfo)(disp, methodGetActiveProject,
        (const ref RpcEmpty, out RpcActiveProjectInfo resp) @safe {
            () @trusted {
                const repo = cb.getActiveRepoPath !is null ? cb.getActiveRepoPath() : "";
                resp.repoPath = repo;
                resp.projectName = repo.length ? baseName(repo) : "";
                resp.detectedStack = "";
                resp.isDark = cb.getIsDark !is null ? cb.getIsDark() : true;
                resp.userZoom = cb.getUserZoom !is null ? cb.getUserZoom() : 1.0f;
            }();
            return RpcResult.ok();
        });
    registerProto!(RpcApplyFontRequest, RpcActionResult)(disp, methodApplyUiFont,
        (const ref RpcApplyFontRequest req, out RpcActionResult resp) @safe {
            const face = req.fontFamily.strip;
            if (!face.length)
            {
                resp = RpcActionResult(false, "Font family is empty");
                return RpcResult.ok();
            }
            () @trusted {
                if (cb.onApplyUiFont !is null)
                    cb.onApplyUiFont(face);
            }();
            resp = RpcActionResult(true, "Applied " ~ face);
            return RpcResult.ok();
        });
    registerProto!(RpcEditorFontPatch, RpcActionResult)(disp, methodApplyFontToEditorSelection,
        (const ref RpcEditorFontPatch req, out RpcActionResult resp) @safe {
            () @trusted {
                const repo = cb.getActiveRepoPath !is null ? cb.getActiveRepoPath() : "";
                resp = patchFontDeclarationInFile(repo, req);
                if (resp.ok && cb.onStatusMessage !is null)
                    cb.onStatusMessage(resp.message);
            }();
            return RpcResult.ok();
        });
    return disp;
}

/// Live background IPC bridge server for Vibrato.
final class FontRpcBridgeServer
{
    RpcDispatcher dispatcher;
    version (Windows)
        PipeServer pipeServer;
    else
        UnixServer unixServer;

    this(FontRpcBridgeCallbacks cb, string name = fontBrowserPipeName) @trusted
    {
        dispatcher = createFontRpcDispatcher(cb);
        version (Windows)
        {
            pipeServer = new PipeServer(name, dispatcher);
            pipeServer.startBackground();
        }
        else
        {
            unixServer = new UnixServer("/tmp/" ~ name ~ ".sock", dispatcher);
            unixServer.startBackground();
        }
    }

    void stop() @trusted
    {
        version (Windows)
        {
            if (pipeServer !is null)
            {
                pipeServer.stop();
                pipeServer = null;
            }
        }
        else
        {
            if (unixServer !is null)
            {
                unixServer.stop();
                unixServer = null;
            }
        }
    }
}

/// One detected font declaration inside a repository file (for surgical "Change font…" actions).
struct DetectedFontBlock
{
    string filePath;
    string relPath;
    uint lineNumber;
    string fontName;
    string snippet;
}

/// Bounded fast scan of top-level/src files in `repoPath` for font declarations.
DetectedFontBlock[] detectFontBlocksInRepo(string repoPath, size_t maxBlocks = 12) @trusted
{
    import std.file : dirEntries, isDir, SpanMode;
    import std.path : extension, relativePath;
    import std.algorithm : canFind;

    DetectedFontBlock[] found;
    if (!repoPath.length || !exists(repoPath) || !isDir(repoPath))
        return found;

    size_t filesScanned = 0;
    enum size_t maxFiles = 60;
    enum size_t maxBytes = 65_536;

    try
    {
        foreach (e; dirEntries(repoPath, SpanMode.depth))
        {
            if (filesScanned >= maxFiles || found.length >= maxBlocks)
                break;
            if (!e.isFile)
                continue;
            const rel = relativePath(e.name, repoPath);
            if (rel.canFind(".git") || rel.canFind("node_modules") || rel.canFind(".dub") || rel.canFind("target"))
                continue;
            const ext = extension(e.name).toLower;
            if (ext != ".css" && ext != ".scss" && ext != ".html" && ext != ".astro"
                && ext != ".tsx" && ext != ".jsx" && ext != ".ts" && ext != ".js"
                && ext != ".d" && ext != ".json" && ext != ".kdl" && ext != ".sdl")
                continue;
            if (e.size > maxBytes)
                continue;
            filesScanned++;
            string txt;
            try txt = readText(e.name);
            catch (Exception) continue;
            auto lines = txt.splitLines();
            foreach (li, line; lines)
            {
                if (found.length >= maxBlocks)
                    break;
                const low = line.toLower;
                string token;
                if (low.canFind("font-family:") || low.canFind("fontfamily"))
                    token = extractFontToken(line);
                else if (low.canFind("@fontsource/"))
                    token = extractFontsourceToken(line);
                else if (low.canFind("registeruifontfamily("))
                    token = extractQuotedToken(line);
                else if (low.canFind("googlesans") || low.canFind("google sans"))
                    token = "Google Sans";
                if (token.length)
                {
                    found ~= DetectedFontBlock(e.name, rel, cast(uint)(li + 1), token, line.strip);
                }
            }
        }
    }
    catch (Exception)
    {
    }
    return found;
}

private string extractQuotedToken(string line) @safe pure
{
    const q1 = line.indexOf('"');
    if (q1 < 0)
        return "";
    const q2 = line.indexOf('"', q1 + 1);
    if (q2 <= q1 + 1)
        return "";
    return line[q1 + 1 .. q2].strip;
}

private string extractFontsourceToken(string line) @safe pure
{
    const i = line.indexOf("@fontsource/");
    if (i < 0)
        return "";
    auto rest = line[i + "@fontsource/".length .. $];
    size_t end = 0;
    while (end < rest.length && rest[end] != '/' && rest[end] != '"' && rest[end] != '\'' && rest[end] != ' ')
        end++;
    return rest[0 .. end].strip;
}

private string extractFontToken(string line) @safe pure
{
    auto q = extractQuotedToken(line);
    if (q.length)
        return q;
    const colon = line.indexOf(':');
    if (colon >= 0 && colon + 1 < line.length)
    {
        auto rest = line[colon + 1 .. $].strip;
        const comma = rest.indexOf(',');
        if (comma > 0)
            rest = rest[0 .. comma].strip;
        const semi = rest.indexOf(';');
        if (semi > 0)
            rest = rest[0 .. semi].strip;
        if (rest.length && rest.length < 48)
            return rest;
    }
    return "";
}

unittest
{
    string applied;
    FontRpcBridgeCallbacks cb;
    cb.getActiveRepoPath = () @trusted => `Z:\code\github.com\dev-centr\vibrato`;
    cb.getIsDark = () @trusted => true;
    cb.getUserZoom = () @trusted => 1.0f;
    cb.onApplyUiFont = (string f) @trusted { applied = f; };

    auto disp = createFontRpcDispatcher(cb);
    registerMemEndpoint("vibrato-font-test", disp);
    scope (exit) unregisterMemEndpoint("vibrato-font-test");

    auto t = connect("mem://vibrato-font-test");
    scope (exit) t.close();

    RpcEmpty req;
    RpcActiveProjectInfo info;
    assert(callProto!(RpcEmpty, RpcActiveProjectInfo)(t, methodGetActiveProject, req, info).isOk);
    assert(info.projectName == "vibrato");

    RpcApplyFontRequest af;
    af.fontFamily = "Inter";
    RpcActionResult res;
    assert(callProto!(RpcApplyFontRequest, RpcActionResult)(t, methodApplyUiFont, af, res).isOk);
    assert(res.ok && applied == "Inter");
}
