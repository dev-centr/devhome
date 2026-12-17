/// Named Pipe (`\\.\pipe\devcentr-chat-atlas-v1`) / Unix socket IPC client for DevCentr Chat Atlas.
module modules.chat_search.pipe_client;

import core.thread : Thread;
import core.time : msecs;
import std.algorithm : min;
import std.file : exists;
import std.json;
import std.path : buildPath;
import std.process : Config, environment, spawnProcess;

enum string chatAtlasPipeName = `\\.\pipe\devcentr-chat-atlas-v1`;

struct ChatHit
{
    string sessionId;
    string harness;
    string harnessLabel;
    string title;
    string workspace;
    string sourcePath;
    long updatedAt;
    string snippet;
    double score = 0;
    string whyMatched;
}

struct ChatTurn
{
    string role;
    string text;
    long timestamp;
}

struct ChatSessionDetail
{
    string sessionId;
    string harness;
    string harnessLabel;
    string workspace;
    string title;
    string sourcePath;
    ChatTurn[] messages;
}

struct AtlasStats
{
    bool available;
    size_t sessionCount;
    size_t messageCount;
    size_t shardCount;
    string error;
}

string findChatAtlasExe() @trusted
{
    import std.algorithm : splitter;
    version (Windows)
    {
        auto la = environment.get("LOCALAPPDATA", "");
        auto up = environment.get("USERPROFILE", "");
        foreach (cand; [
            buildPath(la, "Programs", "ChatAtlas", "chat-atlas.exe"),
            buildPath(up, ".local", "bin", "chat-atlas.exe"),
            `Z:\code\github.com\dev-centr\chat-atlas\chat-atlas.exe`,
            `Z:\code\github.com\Desktop-Tooling\chat-atlas\chat-atlas.exe`,
        ])
        {
            if (cand.length && exists(cand))
                return cand;
        }
        foreach (dir; splitter(environment.get("PATH", ""), ';'))
        {
            if (!dir.length)
                continue;
            auto p = buildPath(dir, "chat-atlas.exe");
            if (exists(p))
                return p;
        }
    }
    else
    {
        foreach (dir; splitter(environment.get("PATH", ""), ':'))
        {
            if (!dir.length)
                continue;
            auto p = buildPath(dir, "chat-atlas");
            if (exists(p))
                return p;
        }
    }
    return "";
}

bool isChatAtlasInstalled() @trusted
{
    return findChatAtlasExe().length > 0;
}

bool launchStandaloneChatAtlas(string query = "") @trusted
{
    auto exe = findChatAtlasExe();
    if (!exe.length)
        return false;
    try
    {
        if (query.length)
            spawnProcess([exe, "gui", query], cast(const(string[string])) null, Config.detached | Config.suppressConsole);
        else
            spawnProcess([exe, "gui"], cast(const(string[string])) null, Config.detached | Config.suppressConsole);
        return true;
    }
    catch (Exception)
    {
        return false;
    }
}

private bool ensureDaemonListening() @trusted
{
    JSONValue pingReq;
    pingReq["method"] = "ping";
    if (sendRawPipeRequest(pingReq, 250).length)
        return true;

    auto exe = findChatAtlasExe();
    if (!exe.length || !exists(exe))
        return false;
    try
    {
        spawnProcess([exe, "serve"], cast(const(string[string])) null, Config.detached | Config.suppressConsole);
        foreach (_; 0 .. 12)
        {
            Thread.sleep(100.msecs);
            if (sendRawPipeRequest(pingReq, 250).length)
                return true;
        }
    }
    catch (Exception)
    {
    }
    return false;
}

version (Windows)
{
    import core.sys.windows.windows;
    import std.utf : toUTF16z;

    private enum DWORD ERROR_PIPE_BUSY_ = 231;

    extern (Windows) nothrow
    {
        BOOL WaitNamedPipeW(LPCWSTR, DWORD);
        BOOL FlushFileBuffers(HANDLE);
    }

    string sendRawPipeRequest(JSONValue req, int timeoutMs = 1500) @trusted
    {
        auto wp = chatAtlasPipeName.toUTF16z;
        HANDLE hPipe = INVALID_HANDLE_VALUE;
        foreach (_; 0 .. 5)
        {
            hPipe = CreateFileW(wp, GENERIC_READ | GENERIC_WRITE, 0, null, OPEN_EXISTING, 0, null);
            if (hPipe != INVALID_HANDLE_VALUE)
                break;
            if (GetLastError() == ERROR_PIPE_BUSY_)
                WaitNamedPipeW(wp, cast(DWORD) timeoutMs);
            else
                break;
        }
        if (hPipe == INVALID_HANDLE_VALUE)
            return "";
        scope (exit)
            CloseHandle(hPipe);

        auto outStr = req.toString() ~ "\n";
        size_t off;
        while (off < outStr.length)
        {
            DWORD put;
            const n = cast(DWORD) min(cast(size_t) 32768, outStr.length - off);
            if (!WriteFile(hPipe, outStr.ptr + off, n, &put, null))
                return "";
            off += put;
        }
        FlushFileBuffers(hPipe);

        char[] resp;
        char[4096] buf = void;
        while (true)
        {
            DWORD got;
            if (!ReadFile(hPipe, buf.ptr, buf.length, &got, null) || got == 0)
                break;
            resp ~= buf[0 .. got];
            bool hasNl;
            foreach (c; buf[0 .. got])
                if (c == '\n')
                {
                    hasNl = true;
                    break;
                }
            if (hasNl)
                break;
        }
        return (cast(string) resp).idup;
    }
}
else
{
    string sendRawPipeRequest(JSONValue req, int timeoutMs = 1500) @trusted
    {
        return "";
    }
}

private JSONValue callPipe(JSONValue req, out bool ok) @trusted
{
    ok = false;
    if (!ensureDaemonListening())
        return JSONValue.init;
    auto raw = sendRawPipeRequest(req, 4000);
    if (!raw.length)
        return JSONValue.init;
    try
    {
        auto j = parseJSON(raw);
        ok = ("ok" in j) && j["ok"].boolean;
        return j;
    }
    catch (Exception)
    {
        return JSONValue.init;
    }
}

AtlasStats queryStatsPipe() @trusted
{
    AtlasStats st;
    JSONValue req;
    req["method"] = "status";
    bool ok;
    auto resp = callPipe(req, ok);
    if (!ok || !("stats" in resp))
    {
        st.error = "Chat Atlas daemon unavailable. Install DevCentr.ChatAtlas or launch chat-atlas serve.";
        return st;
    }
    st.available = true;
    auto js = resp["stats"];
    if ("session_count" in js) st.sessionCount = cast(size_t) js["session_count"].integer;
    if ("message_count" in js) st.messageCount = cast(size_t) js["message_count"].integer;
    if ("shard_count" in js) st.shardCount = cast(size_t) js["shard_count"].integer;
    return st;
}

ChatHit[] searchChatsPipe(string query, string mode = "hybrid", string harness = "", int sinceDays = 14, size_t limit = 30,
    out string statusMsg) @trusted
{
    JSONValue req;
    req["method"] = "search";
    req["query"] = query;
    req["mode"] = mode;
    req["harness"] = harness;
    req["since_days"] = sinceDays;
    req["limit"] = cast(long) limit;

    bool ok;
    auto resp = callPipe(req, ok);
    if (!ok || !("hits" in resp) || resp["hits"].type != JSONType.array)
    {
        statusMsg = "Chat Atlas Named Pipe unavailable (" ~ chatAtlasPipeName ~ ").";
        return null;
    }

    ChatHit[] out_;
    foreach (ref el; resp["hits"].array)
    {
        ChatHit h;
        if ("session_id" in el) h.sessionId = el["session_id"].str;
        if ("harness" in el) h.harness = el["harness"].str;
        if ("harness_label" in el) h.harnessLabel = el["harness_label"].str;
        if ("title" in el) h.title = el["title"].str;
        if ("workspace" in el) h.workspace = el["workspace"].str;
        if ("source_path" in el) h.sourcePath = el["source_path"].str;
        if ("updated_at" in el) h.updatedAt = el["updated_at"].integer;
        if ("snippet" in el) h.snippet = el["snippet"].str;
        if ("score" in el) h.score = el["score"].floating;
        if ("why_matched" in el) h.whyMatched = el["why_matched"].str;
        out_ ~= h;
    }
    statusMsg = "";
    return out_;
}

AtlasStats reindexChatsPipe() @trusted
{
    JSONValue req;
    req["method"] = "reindex";
    bool ok;
    auto resp = callPipe(req, ok);
    AtlasStats st;
    if (!ok || !("stats" in resp))
    {
        st.error = "Reindex failed over Named Pipe.";
        return st;
    }
    st.available = true;
    auto js = resp["stats"];
    if ("session_count" in js) st.sessionCount = cast(size_t) js["session_count"].integer;
    if ("message_count" in js) st.messageCount = cast(size_t) js["message_count"].integer;
    if ("shard_count" in js) st.shardCount = cast(size_t) js["shard_count"].integer;
    return st;
}

ChatSessionDetail fetchSessionPipe(string sessionId) @trusted
{
    ChatSessionDetail d;
    d.sessionId = sessionId;
    JSONValue req;
    req["method"] = "get_session";
    req["session_id"] = sessionId;
    bool ok;
    auto resp = callPipe(req, ok);
    if (!ok || !("session" in resp))
        return d;
    auto js = resp["session"];
    if ("harness" in js) d.harness = js["harness"].str;
    if ("harness_label" in js) d.harnessLabel = js["harness_label"].str;
    if ("workspace" in js) d.workspace = js["workspace"].str;
    if ("title" in js) d.title = js["title"].str;
    if ("source_path" in js) d.sourcePath = js["source_path"].str;
    if ("messages" in js && js["messages"].type == JSONType.array)
    {
        foreach (ref jm; js["messages"].array)
        {
            ChatTurn t;
            if ("role" in jm) t.role = jm["role"].str;
            if ("text" in jm) t.text = jm["text"].str;
            if ("timestamp" in jm) t.timestamp = jm["timestamp"].integer;
            d.messages ~= t;
        }
    }
    return d;
}
