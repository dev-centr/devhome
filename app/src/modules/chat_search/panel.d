/// Embedded Chat Search page inside DevCentr Vibrato communicating with Chat Atlas over Named Pipe.
module modules.chat_search.panel;

import std.algorithm : max;
import std.conv : to;

import dui;
import ui.context;
import ui.kit;
import modules.chat_search.pipe_client;

class ChatSearchPanel
{
    State!string query;
    string mode = "hybrid";
    int sinceDays = 14;
    bool loading;
    string status = "Search across local agent harnesses (Antigravity, Cursor, Codex, Claude, Hermes, Grok Bot, Gemini) via Chat Atlas.";
    ChatHit[] hits;
    string selectedId;
    ChatSessionDetail detail;

    this()
    {
        query = State!string("");
    }

    void searchAsync() @trusted
    {
        if (loading)
            return;
        loading = true;
        status = "Searching via Named Pipe (\\\\.\\pipe\\devcentr-chat-atlas-v1)…";
        const q = query.value;
        const m = mode;
        const sd = sinceDays;
        ChatHit[] found;
        string err;
        AtlasStats st;
        runAsync("chat-atlas-search", () {
            found = searchChatsPipe(q, m, "", sd, 30, err);
            st = queryStatsPipe();
        }, (string taskErr) {
            loading = false;
            if (taskErr.length)
            {
                status = "Search error: " ~ taskErr;
                uiRebuild();
                return;
            }
            if (err.length)
            {
                status = err;
                uiRebuild();
                return;
            }
            hits = found;
            status = to!string(hits.length) ~ " result(s) across " ~ to!string(st.sessionCount) ~ " sessions";
            if (hits.length)
                selectHitAsync(hits[0].sessionId);
            else
                detail = ChatSessionDetail.init;
            uiRebuild();
        });
    }

    void reindexAsync() @trusted
    {
        if (loading)
            return;
        loading = true;
        status = "Reindexing local harness logs/DBs via Chat Atlas…";
        AtlasStats st;
        runAsync("chat-atlas-reindex", () {
            st = reindexChatsPipe();
        }, (string taskErr) {
            loading = false;
            if (taskErr.length)
                status = "Reindex failed: " ~ taskErr;
            else if (st.error.length)
                status = st.error;
            else
            {
                status = "Indexed " ~ to!string(st.sessionCount) ~ " sessions (" ~ to!string(st.shardCount) ~ " shards).";
                searchAsync();
                return;
            }
            uiRebuild();
        });
    }

    void selectHitAsync(string sid) @trusted
    {
        selectedId = sid;
        ChatSessionDetail loaded;
        runAsync("chat-atlas-session", () {
            loaded = fetchSessionPipe(sid);
        }, (string taskErr) {
            if (!taskErr.length && loaded.sessionId == selectedId)
                detail = loaded;
            uiRebuild();
        });
    }

    Widget build() @trusted
    {
        const cw = contentWidth();
        Widget[] chips;
        foreach (m; ["hybrid", "keyword", "semantic"])
        {
            auto mv = m;
            auto lbl = m == "hybrid" ? "Hybrid" : (m == "keyword" ? "Keyword" : "Semantic");
            chips ~= Btn(lbl, () @trusted {
                mode = mv;
                searchAsync();
            }, mode == mv ? ButtonVariant.accent : ButtonVariant.secondary);
        }
        static immutable int[5] dayVals = [1, 7, 14, 30, 0];
        static immutable string[5] dayLbls = ["24h", "7d", "14d", "30d", "All"];
        foreach (i, dv; dayVals)
        {
            const dVal = dv;
            chips ~= Btn(dayLbls[i], () @trusted {
                sinceDays = dVal;
                searchAsync();
            }, sinceDays == dVal ? ButtonVariant.accent : ButtonVariant.secondary);
        }
        chips ~= Btn("Open Chat Atlas", () @trusted { launchStandaloneChatAtlas(query.value); });

        Widget[] leftRows;
        const leftWrap = max(160f, cw * 0.42f - 40f);
        foreach (ref h; hits)
        {
            auto sid = h.sessionId;
            leftRows ~= ClickRow(
                VStack(
                    Muted(h.title.length ? h.title : sid, leftWrap),
                    Label(h.harnessLabel ~ " · " ~ h.whyMatched, LabelStyle.caption)
                ).spacing(2).width(Length.percent(100)).alignItems(AlignItems.Stretch),
                sid == selectedId,
                () @trusted { selectHitAsync(sid); }
            );
        }
        if (!leftRows.length)
            leftRows ~= Muted("Enter a query and click Search (e.g. vibrato mismatch button cog).", leftWrap);

        Widget[] detailKids;
        const detailWrap = max(200f, cw * 0.54f - 48f);
        if (detail.sessionId.length)
        {
            detailKids ~= Label(detail.title.length ? detail.title : detail.sessionId, LabelStyle.title3);
            detailKids ~= Label(detail.harnessLabel ~ " · " ~ to!string(detail.messages.length) ~ " turns", LabelStyle.caption);
            if (detail.sourcePath.length)
                detailKids ~= Muted("Source: " ~ detail.sourcePath, detailWrap);
            size_t shown;
            foreach (ref t; detail.messages)
            {
                if (shown++ >= 40)
                    break;
                detailKids ~= Card(
                    Label(t.role, LabelStyle.headline),
                    Muted(t.text.length > 600 ? t.text[0 .. 600] ~ "…" : t.text, detailWrap - 24f)
                );
            }
        }
        else
        {
            detailKids ~= Muted("Select a conversation hit to inspect its context.", detailWrap);
        }

        auto topControls = WideRow(
            VStack(Field(&query, "Search all agent chats (vibrato mismatch, button cog, themes)…"))
                .flexGrow(1).alignItems(AlignItems.Stretch),
            PrimaryBtn(loading ? "Working…" : "Search", () @trusted { searchAsync(); }),
            Btn("Reindex", () @trusted { reindexAsync(); })
        );

        Widget body;
        if (cw >= 760)
        {
            body = HStack(
                Card(LongCol(leftRows, 4)).width(max(240f, cw * 0.43f)).clipContent(true),
                VStack(detailKids).spacing(8).flexGrow(1).alignItems(AlignItems.Stretch).clipContent(true)
            ).spacing(14).alignItems(AlignItems.Start).width(Length.percent(100));
        }
        else
        {
            body = Col(Card(LongCol(leftRows, 4)), Col(detailKids)).spacing(12);
        }

        return Col(
            PageHeader("Chat Search", "Unified FTS5 + chained vector search across AI harnesses via Chat Atlas Named Pipe."),
            topControls,
            ButtonWrap(chips, null, cw - 32f),
            Muted(status),
            body
        ).spacing(12);
    }
}
