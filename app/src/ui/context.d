/// Shared UI services for DevCentr pages (dui/dew host-agnostic).
module ui.context;

import dui;

/// Host-provided services. The Win32 host and the headless test host implement this.
interface UiHost
{
    /// Blocking themed message window (owner = main window).
    void message(string title, string body) @trusted;
    /// Blocking yes/no confirmation window.
    bool confirm(string title, string body) @trusted;
    /// Mark the root dirty and repaint on the next frame.
    void requestRebuild() @trusted nothrow;
    /// Run `dg` on the UI thread (safe to call from worker threads).
    void post(void delegate() dg) @trusted nothrow;
    /// Copy text to the system clipboard.
    void setClipboard(string text) @trusted;
    /// Current logical viewport size.
    float viewportWidth() @trusted nothrow;
    float viewportHeight() @trusted nothrow;
    /// Re-apply the OS window chrome after a theme switch (title bar dark mode).
    void themeChanged(bool dark) @trusted nothrow;
    /// Capture current rendered client area to PNG + RGBA8.
    bool captureScreenshotPng(out ubyte[] pngBytes, out ubyte[] rgba, out uint w, out uint h) @trusted;
    /// Copy an RGBA8 screenshot image to the system clipboard.
    bool copyScreenshotToClipboard(const(ubyte)[] rgba, uint w, uint h) @trusted;
    /// Native OS folder picker dialog; returns empty string when cancelled.
    string browseFolder(string title, string initialDir) @trusted;
    /// Window frame controls for rimless mode.
    void minimizeWindow() @trusted nothrow;
    void toggleMaximizeWindow() @trusted nothrow;
    void closeWindow() @trusted nothrow;
    bool isWindowMaximized() @trusted nothrow;
    /// User UI zoom factor (`1.0` = 100%).
    float uiZoom() @trusted nothrow;
    void setUiZoom(float z) @trusted;
    /// Toggle live layout/overflow inspector overlay (`F12`).
    void toggleInspector() @trusted nothrow;
}

private __gshared UiHost gHost;
private __gshared void delegate() @trusted nothrow gRebuildBroadcaster;
private shared int gInFlight;

/// Number of runAsync tasks whose `done` callback has not run yet.
int uiPendingTasks() @trusted nothrow
{
    import core.atomic : atomicLoad;

    return atomicLoad(gInFlight);
}

void setUiHost(UiHost h) @trusted nothrow
{
    gHost = h;
}

/// Swap the active UiHost and return the previous one (use with `scope (exit)`).
UiHost swapUiHost(UiHost h) @trusted nothrow
{
    auto prev = gHost;
    gHost = h;
    return prev;
}

/// Register an app-level broadcaster so `uiRebuild()` refreshes all open windows.
void registerRebuildBroadcaster(void delegate() @trusted nothrow fn) @trusted nothrow
{
    gRebuildBroadcaster = fn;
}

UiHost uiHost() @trusted nothrow
{
    return gHost;
}

/// Show a message box (no-op when no host is attached, e.g. unit tests).
void uiMessage(string title, string body) @trusted
{
    import modules.infra.logging : logInfo;

    if (gHost !is null)
        gHost.message(title, body);
    else
        logInfo("[message] " ~ title ~ ": " ~ body);
}

bool uiConfirm(string title, string body) @trusted
{
    if (gHost !is null)
        return gHost.confirm(title, body);
    return false;
}

void uiRebuild() @trusted nothrow
{
    if (gRebuildBroadcaster !is null)
        gRebuildBroadcaster();
    else if (gHost !is null)
        gHost.requestRebuild();
}

void uiPost(void delegate() dg) @trusted nothrow
{
    if (gHost !is null)
        gHost.post(dg);
    else
    {
        try
            dg();
        catch (Exception)
        {
        }
    }
}

/**
 * Run `work` on a background thread, then `done` on the UI thread.
 * Exceptions in `work` are logged and passed to `done` as a message.
 */
void runAsync(string label, void delegate() work, void delegate(string error) done = null) @trusted
{
    import core.atomic : atomicOp;
    import core.thread : Thread;
    import modules.infra.logging : logError, logInfo;

    atomicOp!"+="(gInFlight, 1);
    auto t = new Thread({
        string err;
        try
        {
            work();
        }
        catch (Throwable e)
        {
            err = e.msg;
            try
                logError("Background task '" ~ label ~ "' failed: " ~ e.msg);
            catch (Exception)
            {
            }
        }
        uiPost(() {
            scope (exit)
                atomicOp!"-="(gInFlight, 1);
            if (done !is null)
                done(err);
            uiRebuild();
        });
    });
    t.isDaemon = true;
    t.start();
}

void uiSetClipboard(string text) @trusted
{
    if (gHost !is null)
        gHost.setClipboard(text);
}

float uiViewportWidth() @trusted nothrow
{
    return gHost !is null ? gHost.viewportWidth() : 1280;
}

float uiViewportHeight() @trusted nothrow
{
    return gHost !is null ? gHost.viewportHeight() : 800;
}

bool uiCaptureScreenshotPng(out ubyte[] pngBytes, out ubyte[] rgba, out uint w, out uint h) @trusted
{
    if (gHost !is null)
        return gHost.captureScreenshotPng(pngBytes, rgba, w, h);
    return false;
}

bool uiCopyScreenshotToClipboard(const(ubyte)[] rgba, uint w, uint h) @trusted
{
    return gHost !is null ? gHost.copyScreenshotToClipboard(rgba, w, h) : false;
}

string uiBrowseFolder(string title, string initialDir) @trusted
{
    return gHost !is null ? gHost.browseFolder(title, initialDir) : null;
}

void uiMinimizeWindow() @trusted nothrow
{
    if (gHost !is null)
        gHost.minimizeWindow();
}

void uiToggleMaximizeWindow() @trusted nothrow
{
    if (gHost !is null)
        gHost.toggleMaximizeWindow();
}

void uiCloseWindow() @trusted nothrow
{
    if (gHost !is null)
        gHost.closeWindow();
}

bool uiIsWindowMaximized() @trusted nothrow
{
    return gHost !is null ? gHost.isWindowMaximized() : false;
}

float uiZoom() @trusted nothrow
{
    return gHost !is null ? gHost.uiZoom() : 1.0f;
}

void uiSetZoom(float z) @trusted
{
    if (gHost !is null)
        gHost.setUiZoom(z);
}

void uiToggleInspector() @trusted nothrow
{
    if (gHost !is null)
        gHost.toggleInspector();
}

private __gshared void function(string) @trusted nothrow gDefaultFontSetter;

void registerDefaultFontSetter(void function(string) @trusted nothrow fn) @trusted nothrow
{
    gDefaultFontSetter = fn;
}

void uiSetDefaultFont(string face) @trusted
{
    if (gDefaultFontSetter !is null)
        gDefaultFontSetter(face);
    uiRebuild();
}
