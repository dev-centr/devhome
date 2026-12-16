module modules.repo_tools.git_viewer_widget;

import dui;
import ui.kit;
import ui.context;
import ui.modal;
import modules.repo_tools.git_viewer_indexer;
import modules.repo_tools.git_attributes_helper;
import std.algorithm : max, min, sort;
import std.array : array;
import std.conv : to;
import std.datetime.systime : SysTime, unixTimeToStdTime;
import std.file : dirEntries, SpanMode;
import std.path : baseName;
import std.string : toLower;

private enum bucketCount = 96;

/// Built-in Git viewer: file list, commit timeline (bucketed), indexing controls.
private final class GitViewerModal : Modal
{
    GitViewerIndexer indexer;
    string repoRoot;
    string[] files;
    int selectedBucket = -1;
    size_t lastCount;

    this(string repoRoot)
    {
        super("Git Viewer — " ~ baseName(repoRoot));
        this.repoRoot = repoRoot;
        indexer = new GitViewerIndexer(repoRoot);
        indexer.start();
        try
        {
            foreach (entry; dirEntries(repoRoot, SpanMode.shallow))
                files ~= baseName(entry.name);
        }
        catch (Exception)
        {
        }
        files.sort!((a, b) => a.toLower() < b.toLower());
    }

    override bool tick() @trusted
    {
        const n = indexer.commits.length;
        if (n != lastCount || indexer.isIndexing)
        {
            lastCount = n;
            return true;
        }
        return false;
    }

    override void closed() @trusted
    {
        indexer.pause();
    }

    override Widget[] actions() @trusted
    {
        return [Btn(indexer.isPaused ? "Resume Indexing" : "Pause Indexing", () @trusted {
            if (indexer.isPaused)
                indexer.resume();
            else
                indexer.pause();
            uiRebuild();
        })];
    }

    override Widget build() @trusted
    {
        auto commits = indexer.commits;
        Widget[] fileRows = [Label("Files", LabelStyle.headline)];
        foreach (f; files)
        {
            auto disp = f.length > 25 ? (f[0 .. 24] ~ "…") : f;
            if (f == ".gitattributes")
                fileRows ~= ClickRow(HStack(Label(disp).flexGrow(1), Badge("locations…", BadgeVariant.outline))
                    .alignItems(AlignItems.Center).width(Length.percent(100)), false,
                    () @trusted { showGitAttributesLocationsDialog(repoRoot); });
            else
                fileRows ~= Label(disp);
        }

        Widget[] detail;
        if (commits.length == 0)
            detail ~= Muted(indexer.isIndexing ? "Reading history…" : "No commits found.");
        else
        {
            const long minTs = commits[$ - 1].timestamp;
            const long maxTs = commits[0].timestamp;
            const long span = max(1L, maxTs - minTs);
            size_t[bucketCount] counts;
            size_t[bucketCount] indexed;
            foreach (ref c; commits)
            {
                auto b = cast(size_t) min(bucketCount - 1, (c.timestamp - minTs) * bucketCount / span);
                counts[b]++;
                if (c.isIndexed)
                    indexed[b]++;
            }
            size_t peak = 1;
            foreach (c; counts)
                peak = max(peak, c);
            Widget[] bars;
            foreach (i; 0 .. bucketCount)
            {
                const h = counts[i] ? 6 + 74.0f * counts[i] / peak : 2;
                const color = cast(int) i == selectedBucket ? ColorRgba(255, 255, 255, 255)
                    : indexed[i] == counts[i] && counts[i] ? ColorRgba(0, 122, 255, 255)
                    : indexer.isIndexing ? ColorRgba(155, 77, 255, 255) : ColorRgba(110, 110, 110, 255);
                const bi = cast(int) i;
                bars ~= ClickRow(VStack(Spacer().flexGrow(1), Container().height(h).width(Length.percent(100)).background(color))
                    .height(84).width(Length.percent(100)).alignItems(AlignItems.Stretch), false,
                    () @trusted { selectedBucket = bi; uiRebuild(); }).flexGrow(1);
            }
            detail ~= Label("Timeline (" ~ to!string(commits.length) ~ " commits)", LabelStyle.headline);
            detail ~= HStack(bars).spacing(1).width(Length.percent(100)).alignItems(AlignItems.End);
            detail ~= Row(Label(fmtDate(minTs), LabelStyle.caption), Spacer().flexGrow(1), Label(fmtDate(maxTs), LabelStyle.caption));
            detail ~= Muted("Blue = indexed, purple = indexing, grey = pending. Click a bar to list its commits.");
            if (selectedBucket >= 0)
            {
                Widget[] rows;
                foreach (ref c; commits)
                {
                    auto b = cast(int) min(bucketCount - 1, (c.timestamp - minTs) * bucketCount / span);
                    if (b != selectedBucket)
                        continue;
                    rows ~= Card(Label(c.subject, LabelStyle.headline),
                        Label(c.hash[0 .. min(10, c.hash.length)] ~ "  " ~ fmtDate(c.timestamp)
                            ~ (c.isIndexed ? "  +" ~ to!string(c.linesAdded) ~ " −" ~ to!string(c.linesRemoved)
                                ~ "  " ~ to!string(c.filesChanged) ~ " files" : ""), LabelStyle.caption));
                    if (rows.length >= 100)
                        break;
                }
                detail ~= LongCol(rows, 4);
            }
            else
                detail ~= Muted("Select a commit range on the timeline to view changes…");
        }

        if (contentWidth() >= 760)
            return HStack(VStack(Card(LongCol(fileRows, 2))).width(240).clipContent(true).alignItems(AlignItems.Stretch),
                VStack(detail).spacing(8).flexGrow(1).alignItems(AlignItems.Stretch))
                .spacing(16).alignItems(AlignItems.Start).width(Length.percent(100));
        return Col(Col(detail), Card(LongCol(fileRows, 2)));
    }
}

private string fmtDate(long ts) @trusted
{
    try
    {
        auto t = SysTime(unixTimeToStdTime(ts));
        return t.toISOExtString()[0 .. 10];
    }
    catch (Exception)
        return "?";
}

/// Open the built-in Git viewer for `repoRoot`.
void showGitViewer(string repoRoot)
{
    pushModal(new GitViewerModal(repoRoot));
}
