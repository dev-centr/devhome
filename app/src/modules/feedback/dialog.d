/**
 * Reusable in-app Feedback modal with pre-captured screenshot preview,
 * PNG export, clipboard DIB copy, and pre-filled GitHub issue submission.
 */
module modules.feedback.dialog;

import dui;
import ui.kit;
import ui.context;
import ui.modal;
import modules.infra.logging : logWarning, currentLogPath;
import modules.infra.os_open : openPath;
import modules.infra.self_update : vibratoVersion;
import modules.infra.ui : openUrlInBrowser;
import std.algorithm : max, min;
import std.datetime : Clock;
import std.file : exists, mkdirRecurse, write;
import std.format : format;
import std.path : buildPath, dirName;

private final class FeedbackModal : Modal
{
    string dataRoot;
    string currentRoute;
    string issueRepoUrl;
    State!string summary;
    State!string details;
    ubyte[] rgba;
    ubyte[] pngBytes;
    uint imgW, imgH;
    string savedPath;
    bool hasShot;

    this(string dataRoot, string currentRoute, string issueRepoUrl,
        ubyte[] preCapturedPng, ubyte[] preCapturedRgba, uint w, uint h)
    {
        super("Send Feedback");
        this.dataRoot = dataRoot;
        this.currentRoute = currentRoute;
        this.issueRepoUrl = issueRepoUrl;
        this.pngBytes = preCapturedPng;
        this.rgba = preCapturedRgba;
        this.imgW = w;
        this.imgH = h;
        this.hasShot = preCapturedPng.length > 0 && preCapturedRgba.length > 0 && w > 0 && h > 0;
        if (hasShot)
            persistScreenshot();
    }

    private void persistScreenshot()
    {
        try
        {
            const dir = buildPath(dataRoot, "feedback");
            if (!exists(dir))
                mkdirRecurse(dir);
            auto st = Clock.currTime();
            auto name = format("devhome-%04d%02d%02d-%02d%02d%02d.png",
                st.year, cast(int) st.month, st.day, st.hour, st.minute, st.second);
            savedPath = buildPath(dir, name);
            write(savedPath, pngBytes);
        }
        catch (Exception e)
        {
            logWarning("Could not save feedback screenshot: " ~ e.msg);
        }
    }

    override Widget[] actions() @trusted
    {
        return [
            PrimaryBtn("Copy Screenshot & Open Issue", () @trusted { submitIssue(); }),
        ];
    }

    override Widget build() @trusted
    {
        const w = contentWidth() - 48;
        Widget[] k = [
            Muted("Report a bug, layout glitch, or feature request. Your current window screenshot was captured automatically before opening this dialog.", w),
            Label("Summary", LabelStyle.headline),
            Field(&summary, "Short title (e.g. Button clipping on Helpers page)"),
            Label("Details", LabelStyle.headline),
            MultiField(&details, 110, "Steps to reproduce, expected behavior, or notes…"),
        ];

        if (hasShot)
        {
            const maxPreviewW = w > 520 ? 520f : w;
            const previewH = imgW > 0 ? max(140f, min(320f, maxPreviewW * (cast(float) imgH / imgW))) : 200f;
            const previewW = imgH > 0 ? previewH * (cast(float) imgW / imgH) : maxPreviewW;
            k ~= Label(format("Captured Screenshot (%ux%u px)", imgW, imgH), LabelStyle.headline);
            k ~= hintSurface(
                VStack(
                    MeshView(rgba, imgW, imgH).width(previewW).height(previewH),
                    Label(savedPath.length ? "Saved: " ~ savedPath : "In-memory PNG ready", LabelStyle.tertiary)
                ).spacing(6).padding(8).alignItems(AlignItems.Start),
                SurfaceRole.card, true);
        }
        else
        {
            k ~= Alert("No screenshot captured", "Headless or unrendered window — text diagnostics will still be included.", AlertVariant.info);
        }

        Act[] acts = [
            Act("Copy Screenshot & Open GitHub Issue", () @trusted { submitIssue(); }, ButtonVariant.accent),
        ];
        if (hasShot)
            acts ~= Act("Copy Screenshot Only", () @trusted {
                if (uiCopyScreenshotToClipboard(rgba, imgW, imgH))
                    uiMessage("Feedback", "Screenshot copied to clipboard. Paste with Ctrl+V into the GitHub issue.");
                else
                    uiMessage("Feedback", "Could not copy image to clipboard. File saved at:\n" ~ savedPath);
            });
        if (savedPath.length)
            acts ~= Act("Open Screenshot Folder", () @trusted { openPath(dirName(savedPath)); });
        k ~= Actions(acts);
        return LongCol(k, 10);
    }

    private void submitIssue()
    {
        import std.uri : encodeComponent;

        if (hasShot)
            uiCopyScreenshotToClipboard(rgba, imgW, imgH);
        const title = summary.value.length ? summary.value : "[Feedback] DevCentr Home " ~ vibratoVersion;
        string bodyText = details.value.length ? details.value ~ "\n\n" : "";
        bodyText ~= "---\n"
            ~ "**App:** DevCentr Home " ~ vibratoVersion ~ "\n"
            ~ "**Screen:** " ~ currentRoute ~ "\n"
            ~ "**Log:** `" ~ currentLogPath() ~ "`\n";
        if (hasShot)
            bodyText ~= "**Screenshot:** copied to clipboard (press Ctrl+V to paste) · saved locally at `" ~ savedPath ~ "`\n";

        const url = issueRepoUrl ~ "?title=" ~ encodeComponent(title) ~ "&body=" ~ encodeComponent(bodyText);
        openUrlInBrowser(url);
        closeModal(this);
    }
}

/// Capture the current window framebuffer FIRST, then push the Feedback modal showing it.
void showFeedbackModal(string dataRoot, string currentRoute,
    string issueRepoUrl = "https://github.com/dev-centr/devhome/issues/new")
{
    ubyte[] png, rgba;
    uint w, h;
    uiCaptureScreenshotPng(png, rgba, w, h);
    pushModal(new FeedbackModal(dataRoot, currentRoute, issueRepoUrl, png, rgba, w, h));
}
