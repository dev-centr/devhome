/**
 * Native Win32 host for dui/dew: rimless/native window, input, DPI + zoom,
 * fast anti-aliased DIB renderer, ClearType Natural font rendering, and screenshots.
 */
module ui.host.win32;

version (Windows):

import core.sys.windows.windows;
import core.sync.mutex : Mutex;
import std.algorithm : max, min;
import std.file : exists, read, thisExePath;
import std.math : ceil, sqrt;
import std.path : buildPath, dirName;
import std.utf : toUTF16, toUTF16z;

import dui;
import dui.window.frame_chrome : applyExtendedTitleBarFrame, handleExtendedTitleBarNcCalcSize,
    hitTestExtendedTitleBar, syncNativeWindowFrame;
import dui.window.frame_pacer : Win32FramePacer, WM_APP_FRAME_TICK;
import dew.cache : ResampledImageCache;
import dew.raster;
import dew.resample : ImageFit, ResampleContext;
import dew.backend.font : registerUiFontFamily, setDefaultUiFontFamily, setUiFont;
import dew.backend.vello_backend : VelloRenderBackend;
import dew.screenshot : ScreenshotBackend, encodeRgbaToPng;
import ui.context;
import ui.kit;
import modules.infra.logging : logError, logInfo, logWarning;

private enum UINT IMAGE_ICON_ = 1;
private enum UINT LR_LOADFROMFILE_ = 0x0010;
private enum UINT LR_DEFAULTSIZE_ = 0x0040;
private enum UINT WM_SETICON_ = 0x0080;
private enum WPARAM ICON_SMALL_ = 0;
private enum WPARAM ICON_BIG_ = 1;

private enum UINT WM_NCCALCSIZE_ = 0x0083;
private enum UINT WM_NCHITTEST_ = 0x0084;
private enum UINT WM_NCMOUSEMOVE_ = 0x00A0;
private enum UINT WM_NCLBUTTONDOWN_ = 0x00A1;
private enum UINT WM_NCLBUTTONUP_ = 0x00A2;
private enum UINT WM_NCMOUSELEAVE_ = 0x02A2;
private enum DWORD TME_NONCLIENT_ = 0x00000010;
private enum UINT WM_KILLFOCUS_ = 0x0008;
private enum UINT WM_RBUTTONDOWN_ = 0x0204;
private enum UINT WM_MBUTTONDOWN_ = 0x0207;
private enum UINT WM_MBUTTONUP_ = 0x0208;
private enum UINT WM_XBUTTONDOWN_ = 0x020B;
private enum UINT WM_XBUTTONUP_ = 0x020C;
private enum UINT WM_CAPTURECHANGED_ = 0x0215;
private enum UINT WM_ENTERSIZEMOVE_ = 0x0231;
private enum UINT WM_EXITSIZEMOVE_ = 0x0232;
private enum UINT WM_DISPLAYCHANGE_ = 0x007E;
private enum UINT WM_DPICHANGED_ = 0x02E0;
private enum UINT WM_APPCOMMAND_ = 0x0319;
private enum UINT WM_COPYDATA_ = 0x004A;
private enum LPCWSTR IDC_SIZEALL_ = cast(LPCWSTR) 32646;
private enum UINT WM_APP_RUNQUEUE = WM_APP + 1;
private enum UINT WM_APP_ACTIVATE = WM_APP + 2;
private enum ULONG_PTR COPYDATA_VIBRATO_LAUNCH = 0x56494252;
private enum DWORD ERROR_ALREADY_EXISTS_ = 183;

private enum UINT_PTR TIMER_ANIM = 1;
private enum UINT_PTR TIMER_TICK = 2;

private enum LRESULT HTCLIENT_ = 1;
private enum LRESULT HTCAPTION_ = 2;
private enum LRESULT HTMINBUTTON_ = 8;
private enum LRESULT HTMAXBUTTON_ = 9;
private enum LRESULT HTCLOSE_ = 20;
private enum LRESULT HTLEFT_ = 10;
private enum LRESULT HTRIGHT_ = 11;
private enum LRESULT HTTOP_ = 12;
private enum LRESULT HTTOPLEFT_ = 13;
private enum LRESULT HTTOPRIGHT_ = 14;
private enum LRESULT HTBOTTOM_ = 15;
private enum LRESULT HTBOTTOMLEFT_ = 16;
private enum LRESULT HTBOTTOMRIGHT_ = 17;

private enum WPARAM VK_OEM_PLUS_ = 0xBB;
private enum WPARAM VK_OEM_MINUS_ = 0xBD;
private enum WPARAM VK_BROWSER_BACK_ = 0xA6;
private enum WPARAM VK_BROWSER_FORWARD_ = 0xA7;
private enum int APPCOMMAND_BROWSER_BACKWARD_ = 1;
private enum int APPCOMMAND_BROWSER_FORWARD_ = 2;

private enum DWORD MONITOR_DEFAULTTONEAREST_ = 2;
private enum int NONANTIALIASED_QUALITY_ = 3;
private enum int ANTIALIASED_QUALITY_ = 4;
private enum int CLEARTYPE_QUALITY_ = 5;
private enum int CLEARTYPE_NATURAL_QUALITY_ = 6;
private enum int BLACK_BRUSH_ = 4;
private enum UINT RDW_INVALIDATE_ = 0x0001;
private enum UINT RDW_NOERASE_ = 0x0020;
private enum UINT RDW_UPDATENOW_ = 0x0100;
private enum DWORD FR_PRIVATE_ = 0x10;

private struct MARGINS_
{
    int cxLeftWidth, cxRightWidth, cyTopHeight, cyBottomHeight;
}

private struct MONITORINFO_
{
    DWORD cbSize;
    RECT rcMonitor;
    RECT rcWork;
    DWORD dwFlags;
}

private struct COPYDATASTRUCT_
{
    ULONG_PTR dwData;
    DWORD cbData;
    PVOID lpData;
}

pragma(lib, "user32");
pragma(lib, "gdi32");
pragma(lib, "advapi32");
pragma(lib, "shell32");
pragma(lib, "ole32");

extern (Windows) nothrow @nogc
{
    alias SetDpiCtxFn = BOOL function(HANDLE);
    alias GetDpiForWindowFn = UINT function(HWND);
    alias DwmSetAttrFn = HRESULT function(HWND, DWORD, const(void)*, DWORD);
    alias DwmExtendFrameFn = HRESULT function(HWND, const(MARGINS_)*);
    LONG RegGetValueW(HKEY, LPCWSTR, LPCWSTR, DWORD, LPDWORD, PVOID, LPDWORD);
    BOOL SetProcessDPIAware();
    ulong GetTickCount64();
    HMONITOR MonitorFromWindow(HWND, DWORD);
    BOOL GetMonitorInfoW(HMONITOR, MONITORINFO_*);
    BOOL IsZoomed(HWND);
    int AddFontResourceExW(LPCWSTR, DWORD, PVOID);
    HANDLE CreateMutexW(void*, BOOL, LPCWSTR);
    BOOL AllowSetForegroundWindow(DWORD);
    BOOL AttachThreadInput(DWORD, DWORD, BOOL);
    LRESULT SendMessageTimeoutW(HWND, UINT, WPARAM, LPARAM, UINT, UINT, size_t*);
    BOOL UpdateLayeredWindow(HWND, HDC, POINT*, SIZE*, HDC, POINT*, COLORREF, void*, DWORD);
    HBRUSH CreateSolidBrush(COLORREF);
    HGDIOBJ GetStockObject(int);
    BOOL RedrawWindow(HWND, const(RECT)*, HRGN, UINT);
}

private enum DWORD ASFW_ANY_ = 0xFFFFFFFF;
private enum UINT SMTO_ABORTIFHUNG_ = 0x0002;
private enum DWORD DWMWA_EXTENDED_FRAME_BOUNDS_ = 9;
private enum DWORD DWMWA_BORDER_COLOR_ = 34;
private enum DWORD DWMWA_COLOR_DEFAULT_ = 0xFFFFFFFF;
private enum UINT SPI_GETCLIENTAREAANIMATION_ = 0x1042;
private enum DWORD MONITOR_DEFAULTTONULL_ = 0;
private enum DWORD WS_EX_LAYERED_ = 0x00080000;
private enum DWORD WS_EX_TRANSPARENT_ = 0x00000020;
private enum DWORD WS_EX_TOOLWINDOW_ = 0x00000080;
private enum DWORD WS_EX_NOACTIVATE_ = 0x08000000;
private enum DWORD WS_POPUP_ = 0x80000000;
private enum DWORD ULW_ALPHA_ = 0x00000002;
private enum uint DEFAULT_PULSE_GLOW_MS = 750;

private struct BlendFunction_
{
    ubyte BlendOp;
    ubyte BlendFlags;
    ubyte SourceConstantAlpha;
    ubyte AlphaFormat;
}

private shared ulong gPulseGeneration;
private __gshared bool gHaloClassRegistered;

float pulseGlowEnvelope(float t) @safe @nogc pure nothrow
{
    import std.algorithm : clamp;
    import std.math : cos, PI, sin;
    if (!(t > 0f) || !(t < 1f))
        return 0f;
    const float base = sin(cast(float) PI * t);
    const float swell = 0.85f - 0.15f * cos(2f * cast(float) PI * t);
    return clamp(base * swell, 0f, 1f);
}

private ColorRgba lerpRgb_(ColorRgba a, ColorRgba b, float t) @safe @nogc pure nothrow
{
    import std.algorithm : clamp;
    const float u = clamp(t, 0f, 1f);
    const float v = 1f - u;
    return ColorRgba(
        cast(ubyte)(a.r * v + b.r * u + 0.5f),
        cast(ubyte)(a.g * v + b.g * u + 0.5f),
        cast(ubyte)(a.b * v + b.b * u + 0.5f),
        255
    );
}

private float haloRoundedRectSdf_(float px, float py, float cx, float cy, float hw, float hh, float r) @safe @nogc pure nothrow
{
    const float dx = (px > cx ? px - cx : cx - px) - (hw - r);
    const float dy = (py > cy ? py - cy : cy - py) - (hh - r);
    const float ox = dx > 0f ? dx : 0f;
    const float oy = dy > 0f ? dy : 0f;
    return sqrt(ox * ox + oy * oy) + min(max(dx, dy), 0f) - r;
}

private void ensureHaloClass_() @trusted nothrow
{
    if (gHaloClassRegistered)
        return;
    WNDCLASSEXW wc;
    wc.cbSize = WNDCLASSEXW.sizeof;
    wc.lpfnWndProc = &DefWindowProcW;
    wc.hInstance = GetModuleHandleW(null);
    wc.lpszClassName = "DevHomePulseGlowHaloWnd"w.ptr;
    RegisterClassExW(&wc);
    gHaloClassRegistered = true;
}

private RECT queryVisualRect_(HWND hwnd) @trusted nothrow
{
    alias DwmGetAttrFn = extern (Windows) HRESULT function(HWND, DWORD, PVOID, DWORD) nothrow @nogc;
    RECT rc;
    auto dwm = LoadLibraryW("dwmapi.dll"w.ptr);
    if (dwm !is null)
    {
        auto fn = cast(DwmGetAttrFn) GetProcAddress(dwm, "DwmGetWindowAttribute");
        if (fn !is null && fn(hwnd, DWMWA_EXTENDED_FRAME_BOUNDS_, &rc, RECT.sizeof) == 0)
            return rc;
    }
    GetWindowRect(hwnd, &rc);
    return rc;
}

private void setDwmBorderColor_(HWND hwnd, DWORD colorRef) @trusted nothrow
{
    auto dwm = LoadLibraryW("dwmapi.dll"w.ptr);
    if (dwm is null)
        return;
    auto fn = cast(DwmSetAttrFn) GetProcAddress(dwm, "DwmSetWindowAttribute");
    if (fn !is null)
        fn(hwnd, DWMWA_BORDER_COLOR_, &colorRef, DWORD.sizeof);
}

private void renderHaloFrame_(HWND haloHwnd, HDC memDc, uint* bits, int w, int h,
    int pad, float cornerR, bool maximized, ColorRgba glowColor, float intensity, int dstX, int dstY) @trusted nothrow @nogc
{
    import std.algorithm : clamp;
    if (bits is null || w <= 0 || h <= 0)
        return;
    const float cx = w * 0.5f;
    const float cy = h * 0.5f;
    const float innerHw = maximized ? w * 0.5f : max(1f, w * 0.5f - pad);
    const float innerHh = maximized ? h * 0.5f : max(1f, h * 0.5f - pad);
    const float rimHalf = max(1.25f, pad * 0.14f);
    const float falloff = max(4f, cast(float) pad);
    const float gr = glowColor.r / 255f;
    const float gg = glowColor.g / 255f;
    const float gb = glowColor.b / 255f;

    foreach (int y; 0 .. h)
    {
        uint* row = bits + cast(size_t) y * cast(size_t) w;
        const float py = y + 0.5f;
        foreach (int x; 0 .. w)
        {
            const float sd = haloRoundedRectSdf_(x + 0.5f, py, cx, cy, innerHw, innerHh, cornerR);
            float a = 0f;
            if (!maximized)
            {
                if (sd >= -rimHalf && sd <= falloff)
                {
                    if (sd < 0f)
                    {
                        const float edge = 1f - (-sd / rimHalf);
                        a = 0.72f * edge * edge;
                    }
                    else if (sd <= rimHalf)
                        a = 0.88f;
                    else
                    {
                        const float u = clamp(1f - (sd - rimHalf) / (falloff - rimHalf), 0f, 1f);
                        a = 0.68f * u * u * u;
                    }
                }
            }
            else if (sd <= 0f && sd >= -falloff)
            {
                const float dist = -sd;
                if (dist <= rimHalf * 1.4f)
                    a = 0.88f;
                else
                {
                    const float u = clamp(1f - (dist - rimHalf * 1.4f) / (falloff - rimHalf * 1.4f), 0f, 1f);
                    a = 0.62f * u * u * u;
                }
            }
            const ubyte aByte = cast(ubyte)(clamp(a * intensity, 0f, 1f) * 255f + 0.5f);
            if (aByte == 0)
                row[x] = 0;
            else
            {
                const ubyte rByte = cast(ubyte)(gr * aByte + 0.5f);
                const ubyte gByte = cast(ubyte)(gg * aByte + 0.5f);
                const ubyte bByte = cast(ubyte)(gb * aByte + 0.5f);
                row[x] = (cast(uint) aByte << 24) | (cast(uint) rByte << 16) | (cast(uint) gByte << 8) | cast(uint) bByte;
            }
        }
    }
    POINT dstPos = POINT(dstX, dstY);
    SIZE sz = SIZE(w, h);
    POINT srcPos = POINT(0, 0);
    BlendFunction_ bf = BlendFunction_(0, 0, 255, 1); // AC_SRC_OVER, AC_SRC_ALPHA
    UpdateLayeredWindow(haloHwnd, null, &dstPos, &sz, memDc, &srcPos, 0, &bf, ULW_ALPHA_);
}

void pulseWindowGlow(HWND target, ColorRgba accent, ColorRgba restoreBorder, bool hasRestoreBorder = true) @trusted nothrow
{
    import core.atomic : atomicLoad, atomicOp;
    import core.thread : Thread;
    import core.time : msecs;
    if (target is null || !IsWindow(target) || !IsWindowVisible(target))
        return;
    const ulong gen = atomicOp!"+="(gPulseGeneration, 1UL);
    BOOL animEnabled = TRUE;
    SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION_, 0, &animEnabled, 0);
    const bool reduced = animEnabled == FALSE;
    const uint effDuration = reduced ? 380u : DEFAULT_PULSE_GLOW_MS;
    const ColorRgba bright = lerpRgb_(accent, ColorRgba(255, 255, 255, 255), 0.25f);
    const DWORD finalBorder = hasRestoreBorder ? RGB(restoreBorder.r, restoreBorder.g, restoreBorder.b) : DWMWA_COLOR_DEFAULT_;
    try
    {
        auto th = new Thread(() @trusted nothrow {
            if (!IsWindow(target) || !IsWindowVisible(target))
                return;
            const bool maximized = IsZoomed(target) != FALSE;
            RECT vis = queryVisualRect_(target);
            float dScale = 1.0f;
            auto user32 = LoadLibraryW("user32.dll"w.ptr);
            if (user32 !is null)
            {
                auto fn = cast(GetDpiForWindowFn) GetProcAddress(user32, "GetDpiForWindow");
                if (fn !is null)
                {
                    const UINT dpi = fn(target);
                    if (dpi > 0) dScale = cast(float) dpi / 96f;
                }
            }
            const int pad = max(8, cast(int)(14f * dScale + 0.5f));
            const float cornerR = maximized ? 0f : max(4f, 8f * dScale);
            const int winX = maximized ? vis.left : vis.left - pad;
            const int winY = maximized ? vis.top : vis.top - pad;
            const int winW = max(1, maximized ? (vis.right - vis.left) : (vis.right - vis.left + pad * 2));
            const int winH = max(1, maximized ? (vis.bottom - vis.top) : (vis.bottom - vis.top + pad * 2));

            ensureHaloClass_();
            HWND halo = CreateWindowExW(
                WS_EX_LAYERED_ | WS_EX_TRANSPARENT_ | WS_EX_TOOLWINDOW_ | WS_EX_NOACTIVATE_,
                "DevHomePulseGlowHaloWnd"w.ptr,
                ""w.ptr,
                WS_POPUP_,
                winX, winY, winW, winH,
                null, null, GetModuleHandleW(null), null
            );
            HDC memDc = null;
            HBITMAP dib = null;
            HGDIOBJ oldBmp = null;
            uint* bits = null;
            if (halo !is null)
            {
                memDc = CreateCompatibleDC(null);
                BITMAPINFO bi;
                bi.bmiHeader.biSize = BITMAPINFOHEADER.sizeof;
                bi.bmiHeader.biWidth = winW;
                bi.bmiHeader.biHeight = -winH;
                bi.bmiHeader.biPlanes = 1;
                bi.bmiHeader.biBitCount = 32;
                bi.bmiHeader.biCompression = BI_RGB;
                void* p = null;
                dib = CreateDIBSection(memDc, &bi, DIB_RGB_COLORS, &p, null, 0);
                bits = cast(uint*) p;
                if (dib !is null)
                    oldBmp = SelectObject(memDc, dib);
                SetWindowPos(halo, cast(HWND) 0, winX, winY, winW, winH, SWP_NOACTIVATE | SWP_SHOWWINDOW);
            }
            scope (exit)
            {
                if (hasRestoreBorder || atomicLoad(gPulseGeneration) == gen)
                    setDwmBorderColor_(target, finalBorder);
                if (halo !is null)
                    DestroyWindow(halo);
                if (dib !is null)
                {
                    SelectObject(memDc, oldBmp);
                    DeleteObject(dib);
                }
                if (memDc !is null)
                    DeleteDC(memDc);
            }
            const ulong startMs = GetTickCount64();
            while (atomicLoad(gPulseGeneration) == gen)
            {
                if (!IsWindow(target) || !IsWindowVisible(target))
                    break;
                const float progress = cast(float)(GetTickCount64() - startMs) / cast(float) effDuration;
                if (progress >= 1f)
                    break;
                const float intensity = reduced ? 0.72f : pulseGlowEnvelope(progress);
                const ColorRgba bc = lerpRgb_(hasRestoreBorder ? restoreBorder : accent, bright, intensity);
                setDwmBorderColor_(target, RGB(bc.r, bc.g, bc.b));
                if (halo !is null && bits !is null)
                {
                    RECT cur = queryVisualRect_(target);
                    const bool curMax = IsZoomed(target) != FALSE;
                    renderHaloFrame_(halo, memDc, bits, winW, winH, pad, cornerR, curMax, bright, intensity,
                        curMax ? cur.left : cur.left - pad, curMax ? cur.top : cur.top - pad);
                    SetWindowPos(halo, cast(HWND) 0, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
                }
                try Thread.sleep(16.msecs); catch (Exception) { break; }
            }
        });
        th.isDaemon = true;
        th.start();
    }
    catch (Exception) {}
}

/// Process-wide Win32 named-mutex guard enforcing a single DevHome main instance.
struct SingleInstanceGuard
{
    HANDLE handle;
    bool alreadyRunning;

    void release() @trusted nothrow
    {
        if (handle !is null)
        {
            CloseHandle(handle);
            handle = null;
        }
    }
}

/// Acquire the DevHome single-instance mutex; if already running, activate existing window (and forward `launchPayload`).
SingleInstanceGuard acquireDevHomeSingleInstance(string launchPayload = null,
    string mutexName = "Local\\DevCentr.DevHome.SingleInstance",
    string windowClass = "DevCentrDevHomeMainWindow") @trusted
{
    SingleInstanceGuard g;
    g.handle = CreateMutexW(null, FALSE, mutexName.toUTF16z);
    if (g.handle !is null && GetLastError() == ERROR_ALREADY_EXISTS_)
    {
        g.alreadyRunning = true;
        CloseHandle(g.handle);
        g.handle = null;
        if (windowClass.length)
        {
            auto existing = FindWindowW(windowClass.toUTF16z, null);
            if (existing !is null)
            {
                DWORD pid = 0;
                GetWindowThreadProcessId(existing, &pid);
                AllowSetForegroundWindow(pid != 0 ? pid : ASFW_ANY_);
                if (IsIconic(existing))
                    ShowWindow(existing, SW_RESTORE);
                if (launchPayload.length)
                {
                    COPYDATASTRUCT_ cds;
                    cds.dwData = COPYDATA_VIBRATO_LAUNCH;
                    cds.cbData = cast(DWORD) launchPayload.length;
                    cds.lpData = cast(PVOID) launchPayload.ptr;
                    size_t res = 0;
                    SendMessageTimeoutW(existing, WM_COPYDATA_, 0, cast(LPARAM) &cds, SMTO_ABORTIFHUNG_, 2000, &res);
                }
                size_t actRes = 0;
                SendMessageTimeoutW(existing, WM_APP_ACTIVATE, 0, 0, SMTO_ABORTIFHUNG_, 2000, &actRes);
            }
        }
    }
    return g;
}

/// Prefer packaged / checkout `devhome.ico` or `vibrato.ico`, then PE resource 1, then stock app icon.
private HICON loadAppIcon(HINSTANCE hInst) @trusted nothrow
{
    try
    {
        const exeDir = dirName(thisExePath());
        foreach (cand; [
            buildPath(exeDir, "devhome.ico"),
            buildPath(exeDir, "assets", "icons", "devhome.ico"),
            buildPath(exeDir, "vibrato.ico"),
            buildPath(exeDir, "assets", "icons", "vibrato.ico"),
        ])
        {
            if (!exists(cand))
                continue;
            auto h = cast(HICON) LoadImageW(null, cand.toUTF16z, IMAGE_ICON_, 0, 0,
                LR_LOADFROMFILE_ | LR_DEFAULTSIZE_);
            if (h !is null)
                return h;
        }
    }
    catch (Exception)
    {
    }
    auto res = LoadIconW(hInst, MAKEINTRESOURCEW(1));
    if (res !is null)
        return res;
    return LoadIconW(null, IDI_APPLICATION);
}

// ---------------------------------------------------------------------------
// Fonts + text measure (shared by layout and paint)
// ---------------------------------------------------------------------------

private struct NamedFontEntry
{
    char[64] fam = 0;
    ubyte famLen;
    int px;
    bool bold;
    HFONT font;
}

private __gshared NamedFontEntry[128] gNamedFontCache;
private __gshared size_t gNamedFontCount;
private __gshared size_t gNamedFontNextEvict;
private __gshared HFONT[2][257] gDefaultFontCache;
private __gshared HDC gMeasureDc;
private __gshared float gMeasureScale = 1.0f;
private __gshared const(char)[] gDefaultUiFont;
private __gshared string gUserUiFontOverride;
private __gshared bool gBundledFontsLoaded;
private __gshared FontSmoothingMode gFontSmoothingMode = FontSmoothingMode.osDefault;
private __gshared int gResolvedFontQuality = -1;

private int resolveWin32FontQuality(FontSmoothingMode mode) @trusted @nogc nothrow
{
    FontSmoothingMode effective = mode;
    if (effective == FontSmoothingMode.osDefault)
    {
        enum UINT SPI_GETFONTSMOOTHING_ = 0x004A;
        enum UINT SPI_GETFONTSMOOTHINGTYPE_ = 0x200A;
        enum UINT FE_FONTSMOOTHINGSTANDARD_ = 1;
        enum UINT FE_FONTSMOOTHINGCLEARTYPE_ = 2;

        BOOL enabled = 1;
        SystemParametersInfoW(SPI_GETFONTSMOOTHING_, 0, &enabled, 0);
        if (!enabled)
            effective = FontSmoothingMode.aliased;
        else
        {
            UINT st = FE_FONTSMOOTHINGCLEARTYPE_;
            SystemParametersInfoW(SPI_GETFONTSMOOTHINGTYPE_, 0, &st, 0);
            effective = st == FE_FONTSMOOTHINGSTANDARD_
                ? FontSmoothingMode.grayscale
                : FontSmoothingMode.subpixel;
        }
    }
    final switch (effective)
    {
    case FontSmoothingMode.osDefault:
    case FontSmoothingMode.subpixel:
        return CLEARTYPE_NATURAL_QUALITY_;
    case FontSmoothingMode.subpixelGridFit:
        return CLEARTYPE_QUALITY_;
    case FontSmoothingMode.grayscale:
        return ANTIALIASED_QUALITY_;
    case FontSmoothingMode.aliased:
        return NONANTIALIASED_QUALITY_;
    }
}

void setGdiFontSmoothing(FontSmoothingMode mode) @trusted @nogc nothrow
{
    const nextQ = resolveWin32FontQuality(mode);
    const changed = (gFontSmoothingMode != mode) || (gResolvedFontQuality != nextQ);
    gFontSmoothingMode = mode;
    gResolvedFontQuality = nextQ;
    if (!changed)
        return;
    foreach (ref pair; gDefaultFontCache)
    {
        foreach (ref f; pair)
        {
            if (f !is null)
            {
                DeleteObject(f);
                f = null;
            }
        }
    }
    foreach (i; 0 .. gNamedFontCount)
    {
        if (gNamedFontCache[i].font !is null)
        {
            DeleteObject(gNamedFontCache[i].font);
            gNamedFontCache[i].font = null;
        }
    }
    gNamedFontCount = 0;
    gNamedFontNextEvict = 0;
    gMeasureCache[] = GdiMeasureCacheEntry.init;
}

void loadBundledFonts() @trusted nothrow
{
    if (gBundledFontsLoaded)
        return;
    gBundledFontsLoaded = true;
    try
    {
        import std.file : getcwd;
        const exeDir = dirName(thisExePath());
        const cwd = getcwd();
        foreach (base; [
            buildPath(exeDir, "assets", "fonts"),
            buildPath(exeDir, "fonts"),
            exeDir,
            buildPath(cwd, "assets", "fonts"),
            buildPath(cwd, "app", "assets", "fonts"),
        ])
        {
            foreach (fname; ["GoogleSans.ttf", "GoogleSans-Italic.ttf"])
            {
                const p = buildPath(base, fname);
                if (exists(p))
                {
                    AddFontResourceExW(p.toUTF16z, FR_PRIVATE_, null);
                    registerWin32SmoothFontFile(p);
                    if (fname == "GoogleSans.ttf")
                    {
                        try
                        {
                            auto raw = cast(const(ubyte)[]) read(p);
                            if (raw.length)
                            {
                                registerUiFontFamily("Google Sans", raw);
                                registerUiFontFamily("GoogleSans", raw);
                                setUiFont(raw);
                            }
                        }
                        catch (Exception)
                        {
                        }
                    }
                }
            }
        }
    }
    catch (Exception)
    {
    }
}

/// Override default UI font family at runtime (e.g. from Fonts Lab) and clear font caches.
void setDefaultUiFont(string family) @trusted nothrow
{
    gUserUiFontOverride = family;
    gDefaultUiFont = family.length ? family : null;
    try
    {
        if (family.length)
            setDefaultUiFontFamily(family);
    }
    catch (Exception)
    {
    }
    foreach (ref pair; gDefaultFontCache)
    {
        foreach (ref f; pair)
        {
            if (f !is null)
            {
                DeleteObject(f);
                f = null;
            }
        }
    }
    gMeasureCache[] = GdiMeasureCacheEntry.init;
}

private bool fontExistsOnSystem(HDC dc, wstring faceW) @trusted @nogc nothrow
{
    auto f = CreateFontW(-16, 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET,
        OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_NATURAL_QUALITY_, DEFAULT_PITCH | FF_SWISS,
        faceW.ptr);
    if (f is null)
        return false;
    auto old = SelectObject(dc, f);
    wchar[64] faceBuf = 0;
    GetTextFaceW(dc, cast(int) faceBuf.length, faceBuf.ptr);
    SelectObject(dc, old);
    DeleteObject(f);
    bool match = true;
    foreach (i, wc; faceW)
    {
        if (faceBuf[i] != wc)
        {
            match = false;
            break;
        }
    }
    return match && faceBuf[faceW.length] == 0;
}

private const(char)[] resolveDefaultUiFont() @trusted @nogc nothrow
{
    if (gUserUiFontOverride.length)
        return gUserUiFontOverride;
    if (gDefaultUiFont.length)
        return gDefaultUiFont;
    auto dc = GetDC(null);
    if (dc !is null)
    {
        scope (exit)
            ReleaseDC(null, dc);
        if (fontExistsOnSystem(dc, "Google Sans"w))
        {
            gDefaultUiFont = "Google Sans";
            return gDefaultUiFont;
        }
        if (fontExistsOnSystem(dc, "Segoe UI Variable Text"w))
        {
            gDefaultUiFont = "Segoe UI Variable Text";
            return gDefaultUiFont;
        }
    }
    gDefaultUiFont = "Segoe UI";
    return gDefaultUiFont;
}

private HFONT fontFor(int px, bool bold, const(char)[] family = null) @trusted @nogc nothrow
{
    if (px < 1)
        px = 1;
    if (px > 512)
        px = 512;
    if (gResolvedFontQuality < 0)
        gResolvedFontQuality = resolveWin32FontQuality(gFontSmoothingMode);
    // GDI ClearType applies horizontal-only subpixel smoothing (zero vertical AA), which looks jagged
    // on 18px+ display titles (e.g. Settings headers). Use 2D grayscale AA for large headings.
    int qual = gResolvedFontQuality;
    if (px >= 18 && (gFontSmoothingMode == FontSmoothingMode.osDefault
            || gFontSmoothingMode == FontSmoothingMode.subpixel))
        qual = ANTIALIASED_QUALITY_;
    if (!family.length && px <= 256)
    {
        auto cached = gDefaultFontCache[px][bold ? 1 : 0];
        if (cached !is null)
            return cached;
        auto defName = resolveDefaultUiFont();
        wchar[64] wbuf = 0;
        const wn = utf8ToUtf16(defName, wbuf[0 .. $ - 1]);
        wbuf[wn] = 0;
        auto f = CreateFontW(-px, 0, 0, 0, bold ? FW_SEMIBOLD : FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET,
            OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, qual, DEFAULT_PITCH | FF_SWISS,
            wbuf.ptr);
        gDefaultFontCache[px][bold ? 1 : 0] = f;
        return f;
    }
    auto fam = family.length ? family : resolveDefaultUiFont();
    if (fam.length > 63)
        fam = fam[0 .. 63];
    foreach (i; 0 .. gNamedFontCount)
    {
        ref e = gNamedFontCache[i];
        if (e.px == px && e.bold == bold && e.famLen == fam.length && e.fam[0 .. e.famLen] == fam)
            return e.font;
    }
    wchar[64] wbuf = 0;
    const wn = utf8ToUtf16(fam, wbuf[0 .. $ - 1]);
    wbuf[wn] = 0;
    auto f = CreateFontW(-px, 0, 0, 0, bold ? FW_SEMIBOLD : FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET,
        OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, qual, DEFAULT_PITCH | FF_DONTCARE,
        wbuf.ptr);
    if (gNamedFontCount < gNamedFontCache.length)
    {
        ref e = gNamedFontCache[gNamedFontCount++];
        e.famLen = cast(ubyte) fam.length;
        e.fam[0 .. fam.length] = fam[];
        e.px = px;
        e.bold = bold;
        e.font = f;
    }
    else
    {
        ref e = gNamedFontCache[gNamedFontNextEvict];
        if (e.font !is null)
            DeleteObject(e.font);
        e.famLen = cast(ubyte) fam.length;
        e.fam[0 .. fam.length] = fam[];
        e.px = px;
        e.bold = bold;
        e.font = f;
        gNamedFontNextEvict = (gNamedFontNextEvict + 1) % gNamedFontCache.length;
    }
    return f;
}

/// Decode UTF-8 into a UTF-16 buffer without allocating. Returns units written.
size_t utf8ToUtf16(const(char)[] s, wchar[] outBuf) @trusted @nogc nothrow
{
    size_t o;
    size_t i;
    while (i < s.length && o + 2 < outBuf.length)
    {
        uint c = cast(ubyte) s[i];
        uint cp;
        size_t len = 1;
        if (c < 0x80)
            cp = c;
        else if ((c & 0xE0) == 0xC0 && i + 1 < s.length)
        {
            cp = ((c & 0x1F) << 6) | (s[i + 1] & 0x3F);
            len = 2;
        }
        else if ((c & 0xF0) == 0xE0 && i + 2 < s.length)
        {
            cp = ((c & 0x0F) << 12) | ((s[i + 1] & 0x3F) << 6) | (s[i + 2] & 0x3F);
            len = 3;
        }
        else if ((c & 0xF8) == 0xF0 && i + 3 < s.length)
        {
            cp = ((c & 0x07) << 18) | ((s[i + 1] & 0x3F) << 12) | ((s[i + 2] & 0x3F) << 6) | (s[i + 3] & 0x3F);
            len = 4;
        }
        else
            cp = 0xFFFD;
        i += len;
        if (cp >= 0x10000)
        {
            cp -= 0x10000;
            outBuf[o++] = cast(wchar)(0xD800 + (cp >> 10));
            outBuf[o++] = cast(wchar)(0xDC00 + (cp & 0x3FF));
        }
        else
            outBuf[o++] = cast(wchar) cp;
    }
    return o;
}

private struct GdiMeasureCacheEntry
{
    ulong hash;
    uint len;
    int physPx;
    bool bold;
    ubyte fontLen;
    char[48] fontBuf;
    char[96] textBuf;
    float width = 0;
}

private __gshared GdiMeasureCacheEntry[2048] gMeasureCache;

private ulong fnv1aMeasure(const(char)[] text, int physPx, bool bold, const(char)[] fontFamily) @trusted @nogc nothrow
{
    ulong h = 14695981039346656037UL;
    foreach (c; text)
    {
        h ^= cast(ubyte) c;
        h *= 1099511628211UL;
    }
    h ^= 0xFF;
    h *= 1099511628211UL;
    foreach (c; fontFamily)
    {
        h ^= cast(ubyte) c;
        h *= 1099511628211UL;
    }
    h ^= cast(ulong) physPx * 1315423911UL + (bold ? 0x9E3779B97F4A7C15UL : 0UL);
    return h | 1UL;
}

float gdiTextMeasureWithFont(const(char)[] text, float fontSize, bool bold, const(char)[] fontFamily) @trusted @nogc nothrow
{
    if (!text.length)
        return 0;
    if (gMeasureDc is null)
        return defaultTextMeasure(text, fontSize, bold);
    const s = gMeasureScale > 0 ? gMeasureScale : 1.0f;
    const physPx = max(1, cast(int)(fontSize * s + 0.5f));

    const bool cacheable = text.length <= 96 && fontFamily.length <= 48;
    ulong h = 0;
    size_t slot = 0;
    if (cacheable)
    {
        h = fnv1aMeasure(text, physPx, bold, fontFamily);
        slot = cast(size_t)(h & (gMeasureCache.length - 1));
        auto e = &gMeasureCache[slot];
        if (e.hash == h && e.len == text.length && e.physPx == physPx && e.bold == bold
            && e.fontLen == fontFamily.length
            && e.fontBuf[0 .. e.fontLen] == fontFamily
            && e.textBuf[0 .. e.len] == text)
        {
            return e.width;
        }
    }

    wchar[4096] buf = void;
    const n = utf8ToUtf16(text, buf[]);
    SelectObject(gMeasureDc, fontFor(physPx, bold, fontFamily));
    SIZE sz;
    if (!GetTextExtentPoint32W(gMeasureDc, buf.ptr, cast(int) n, &sz))
        return defaultTextMeasure(text, fontSize, bold);
    // Round up slightly so ClearType subpixel overhang never clips inside a tight container.
    const res = ceil((cast(float) sz.cx) / s) + 1.0f;
    if (cacheable)
    {
        auto e = &gMeasureCache[slot];
        e.hash = h;
        e.len = cast(uint) text.length;
        e.physPx = physPx;
        e.bold = bold;
        e.fontLen = cast(ubyte) fontFamily.length;
        if (fontFamily.length)
            e.fontBuf[0 .. fontFamily.length] = fontFamily[];
        e.textBuf[0 .. text.length] = text[];
        e.width = res;
    }
    return res;
}

float gdiTextMeasure(const(char)[] text, float fontSize, bool bold) @trusted @nogc nothrow
{
    return gdiTextMeasureWithFont(text, fontSize, bold, null);
}

/// Install GDI-backed text measurement for dew layout.
void installGdiTextMeasure() @trusted
{
    if (gMeasureDc is null)
        gMeasureDc = CreateCompatibleDC(null);
    setTextMeasure(&gdiTextMeasure);
    setTextMeasureWithFont(&gdiTextMeasureWithFont);
}

void setGdiMeasureScale(float s) @trusted nothrow
{
    gMeasureScale = s > 0 ? s : 1.0f;
}

// ---------------------------------------------------------------------------
// DIB renderer (fast scanline fills + anti-aliased strokes & icons)
// ---------------------------------------------------------------------------

final class GdiBackend : RenderBackend, ScreenshotBackend
{
    HDC memDc;
    HBITMAP dib;
    HGDIOBJ oldBmp;
    uint* bits;
    uint width, height;
    HDC target;
    ColorRgba clearColor = ColorRgba(0, 0, 0, 255);
    /// Extra overlay rects in physical px (scroll thumbs).
    ThumbRect[] delegate() @trusted overlays;
    ColorRgba overlayColor = ColorRgba(128, 128, 128, 140);
    float overlayScale = 1;

    private struct Clip
    {
        int x0, y0, x1, y1;
        bool hasRoundedRect;
        float rx = 0, ry = 0, rw = 0, rh = 0, rRadius = 0;
    }

    private Clip[64] clips;
    private size_t clipDepth;
    private size_t clipGen;
    private size_t appliedClipGen = size_t.max;
    private HRGN clipRgn;
    private bool gdiPending;
    private int gdiDirtyX0, gdiDirtyY0, gdiDirtyX1, gdiDirtyY1;
    private float rrX = float.nan, rrY, rrW, rrH, rrR;
    private RasterPath path;
    private ResampledImageCache imageCache;

    this() @trusted
    {
        memDc = CreateCompatibleDC(null);
    }

    override void resize(uint w, uint h) @trusted
    {
        if (w == 0)
            w = 1;
        if (h == 0)
            h = 1;
        if (w == width && h == height && dib !is null)
            return;
        if (dib !is null)
        {
            SelectObject(memDc, oldBmp);
            DeleteObject(dib);
            dib = null;
        }
        BITMAPINFO bi;
        bi.bmiHeader.biSize = BITMAPINFOHEADER.sizeof;
        bi.bmiHeader.biWidth = cast(int) w;
        bi.bmiHeader.biHeight = -cast(int) h;
        bi.bmiHeader.biPlanes = 1;
        bi.bmiHeader.biBitCount = 32;
        bi.bmiHeader.biCompression = BI_RGB;
        void* p;
        dib = CreateDIBSection(memDc, &bi, DIB_RGB_COLORS, &p, null, 0);
        bits = cast(uint*) p;
        oldBmp = SelectObject(memDc, dib);
        width = w;
        height = h;
    }

    override void shutdown() @trusted
    {
        if (clipRgn !is null)
        {
            SelectClipRgn(memDc, null);
            DeleteObject(clipRgn);
            clipRgn = null;
        }
        if (dib !is null)
        {
            SelectObject(memDc, oldBmp);
            DeleteObject(dib);
            dib = null;
        }
        if (memDc !is null)
        {
            DeleteDC(memDc);
            memDc = null;
        }
        imageCache.clear();
    }

    override bool captureRgba(out ubyte[] rgba, out uint w, out uint h) @safe
    {
        return captureRgbaTrusted(rgba, w, h);
    }

    private bool captureRgbaTrusted(out ubyte[] rgba, out uint w, out uint h) @trusted
    {
        if (bits is null || width == 0 || height == 0)
            return false;
        w = width;
        h = height;
        const total = cast(size_t) width * height;
        rgba.length = total * 4;
        foreach (i; 0 .. total)
        {
            const px = bits[i];
            rgba[i * 4 + 0] = cast(ubyte)((px >> 16) & 0xFF);
            rgba[i * 4 + 1] = cast(ubyte)((px >> 8) & 0xFF);
            rgba[i * 4 + 2] = cast(ubyte)(px & 0xFF);
            rgba[i * 4 + 3] = 255;
        }
        return true;
    }

    override void present(ref DisplayList list, uint w, uint h) @trusted
    {
        setGdiFontSmoothing(list.renderPolicy.fontSmoothing);
        applyDuiRasterPolicy(list.renderPolicy);
        resize(w, h);
        if (bits is null)
            return;
        clipDepth = 0;
        clips[clipDepth++] = Clip(0, 0, cast(int) width, cast(int) height);
        clipGen++;
        appliedClipGen = 0;
        SelectClipRgn(memDc, null);

        const effClear = list.hasClearColor ? list.clearColor : clearColor;
        auto surf = PixelSurface(cast(ubyte*) bits, width, height, width * 4, true,
            RasterClip(0, 0, cast(int) width, cast(int) height));
        clearSurface(surf, effClear.r, effClear.g, effClear.b, 255);
        SetBkMode(memDc, TRANSPARENT);
        SetTextAlign(memDc, TA_BASELINE | TA_LEFT | TA_NOUPDATECP);
        rrX = float.nan;

        ResampleContext rctx;
        rctx.recentFrameMs = gResampleProfiler.ewmaFrameMs;
        rctx.isScrollingOrAnimating = false;
        rctx.preferCrispEdges = true;

        RasterClip curClip() @safe @nogc nothrow
        {
            const cl = clips[clipDepth - 1];
            return RasterClip(cl.x0, cl.y0, cl.x1, cl.y1,
                cl.hasRoundedRect, cl.rx, cl.ry, cl.rw, cl.rh, cl.rRadius);
        }

        foreach (ref cmd; list.cmds)
        {
            surf.clip = curClip();
            final switch (cmd.op)
            {
            case DrawOp.FillRect:
                flushGdiIfOverlaps(cmd.x, cmd.y, cmd.w, cmd.h);
                if (cmd.hasGradient)
                    fillRoundedRectRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h, 0,
                        cmd.color.r, cmd.color.g, cmd.color.b, cmd.color.a,
                        true, cmd.color2.r, cmd.color2.g, cmd.color2.b, cmd.color2.a, cmd.gradAngleDeg);
                else
                    fillRectRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h,
                        cmd.color.r, cmd.color.g, cmd.color.b, cmd.color.a);
                rrX = float.nan;
                break;
            case DrawOp.FillRoundedRect:
                if (cmd.blurStdDev > 0.0f)
                {
                    const pad = cmd.blurStdDev * 3.0f + 2.0f;
                    flushGdiIfOverlaps(cmd.x - pad, cmd.y - pad, cmd.w + pad * 2.0f, cmd.h + pad * 2.0f);
                    fillBlurredRoundedRectRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h, cmd.param,
                        cmd.blurStdDev, cmd.color.r, cmd.color.g, cmd.color.b, cmd.color.a);
                    rrX = float.nan;
                }
                else if (cmd.isRadial)
                {
                    flushGdiIfOverlaps(cmd.x, cmd.y, cmd.w, cmd.h);
                    fillRadialRectRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h, cmd.param,
                        cmd.radialCenterX, cmd.radialCenterY, cmd.radialRadius, cmd.radialScaleY,
                        cmd.color.r, cmd.color.g, cmd.color.b, cmd.color.a,
                        cmd.color2.r, cmd.color2.g, cmd.color2.b, cmd.color2.a);
                    rrX = float.nan;
                }
                else
                {
                    flushGdiIfOverlaps(cmd.x, cmd.y, cmd.w, cmd.h);
                    fillRoundedRectRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h, cmd.param,
                        cmd.color.r, cmd.color.g, cmd.color.b, cmd.color.a,
                        cmd.hasGradient, cmd.color2.r, cmd.color2.g, cmd.color2.b, cmd.color2.a, cmd.gradAngleDeg);
                    rrX = cmd.x;
                    rrY = cmd.y;
                    rrW = cmd.w;
                    rrH = cmd.h;
                    rrR = cmd.param;
                }
                break;
            case DrawOp.StrokeRect:
                {
                    flushGdiIfOverlaps(cmd.x - 2, cmd.y - 2, cmd.w + 4, cmd.h + 4);
                    float r = cmd.cornerRadius;
                    if (r <= 0 && rrX == rrX && near(rrX, cmd.x) && near(rrY, cmd.y) && near(rrW, cmd.w) && near(rrH, cmd.h))
                        r = rrR;
                    const sw = cmd.param > 0 ? cmd.param : 1;
                    strokeRoundedRectRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h, r, sw,
                        cmd.color.r, cmd.color.g, cmd.color.b, cmd.color.a,
                        cmd.hasGradient, cmd.color2.r, cmd.color2.g, cmd.color2.b, cmd.color2.a, cmd.gradAngleDeg);
                }
                break;
            case DrawOp.FillCircle:
                flushGdiIfOverlaps(cmd.x - cmd.param - 2, cmd.y - cmd.param - 2,
                    cmd.param * 2 + 4, cmd.param * 2 + 4);
                if (cmd.isRadial)
                    fillRadialCircleRaster(surf, cmd.x, cmd.y, cmd.param,
                        cmd.radialCenterX, cmd.radialCenterY, cmd.radialRadius, cmd.radialScaleY,
                        cmd.color.r, cmd.color.g, cmd.color.b, cmd.color.a,
                        cmd.color2.r, cmd.color2.g, cmd.color2.b, cmd.color2.a);
                else
                    fillCircleRaster(surf, cmd.x, cmd.y, cmd.param,
                        cmd.color.r, cmd.color.g, cmd.color.b, cmd.color.a);
                break;
            case DrawOp.StrokeCircle:
                {
                    const rad = cmd.w + (cmd.param > 0 ? cmd.param : 1.5f) + 2;
                    flushGdiIfOverlaps(cmd.x - rad, cmd.y - rad, rad * 2, rad * 2);
                    strokeCircleRaster(surf, cmd.x, cmd.y, cmd.w, cmd.param > 0 ? cmd.param : 1.5f,
                        cmd.color.r, cmd.color.g, cmd.color.b, cmd.color.a);
                }
                break;
            case DrawOp.Line:
                {
                    const lx0 = min(cmd.x, cmd.w);
                    const ly0 = min(cmd.y, cmd.h);
                    const lx1 = max(cmd.x, cmd.w);
                    const ly1 = max(cmd.y, cmd.h);
                    const pad = (cmd.param > 0 ? cmd.param : 1.5f) + 2;
                    flushGdiIfOverlaps(lx0 - pad, ly0 - pad, (lx1 - lx0) + pad * 2, (ly1 - ly0) + pad * 2);
                    strokeLineRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h, cmd.param > 0 ? cmd.param : 1.5f,
                        cmd.color.r, cmd.color.g, cmd.color.b, cmd.color.a, cmd.roundCap);
                }
                break;
            case DrawOp.TextRun:
                drawText(cmd);
                break;
            case DrawOp.ClipPush:
                pushClip(cast(int)(cmd.x), cast(int)(cmd.y), cast(int)(cmd.x + cmd.w + 0.999f),
                    cast(int)(cmd.y + cmd.h + 0.999f),
                    cmd.cornerRadius, cmd.x, cmd.y, cmd.w, cmd.h);
                break;
            case DrawOp.ClipPop:
                popClip();
                break;
            case DrawOp.PathBegin:
                path.begin();
                break;
            case DrawOp.PathMoveTo:
                path.moveTo(cmd.x, cmd.y);
                break;
            case DrawOp.PathLineTo:
                path.lineTo(cmd.x, cmd.y);
                break;
            case DrawOp.PathQuadTo:
                path.quadTo(cmd.c1x, cmd.c1y, cmd.x, cmd.y);
                break;
            case DrawOp.PathCubicTo:
                path.cubicTo(cmd.c1x, cmd.c1y, cmd.c2x, cmd.c2y, cmd.x, cmd.y);
                break;
            case DrawOp.PathClose:
                path.close();
                break;
            case DrawOp.PathFill:
                flushGdi();
                path.fill(surf, cmd.color.r, cmd.color.g, cmd.color.b, cmd.color.a);
                break;
            case DrawOp.PathStroke:
                flushGdi();
                path.stroke(surf, cmd.param > 0 ? cmd.param : 1.5f,
                    cmd.color.r, cmd.color.g, cmd.color.b, cmd.color.a, cmd.roundCap);
                break;
            case DrawOp.ImageBlit:
                flushGdiIfOverlaps(cmd.x, cmd.y, cmd.w, cmd.h);
                blitImageSurface(surf, cmd.x, cmd.y, cmd.w, cmd.h, cmd.srcW, cmd.srcH,
                    cmd.pixels, cmd.alpha, cmd.imageFit, cmd.imageAlignX, cmd.imageAlignY,
                    cmd.imageTileScale, cmd.cornerRadius, &imageCache, rctx);
                break;
            case DrawOp.GlassRegion:
                flushGdiIfOverlaps(cmd.x, cmd.y, cmd.w, cmd.h);
                fillRoundedRectRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h, cmd.cornerRadius,
                    cmd.color.r, cmd.color.g, cmd.color.b, cmd.color.a,
                    false, 0, 0, 0, 0, 0);
                if (cmd.color2.a > 0)
                    strokeRoundedRectRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h, cmd.cornerRadius, 1.0f,
                        cmd.color2.r, cmd.color2.g, cmd.color2.b, cmd.color2.a,
                        false, 0, 0, 0, 0, 0);
                break;
            }
        }
        while (clipDepth > 1)
            popClip();
        if (overlays !is null)
        {
            flushGdi();
            surf.clip = RasterClip(0, 0, cast(int) width, cast(int) height);
            foreach (t; overlays())
                fillRoundedRectRaster(surf, t.x * overlayScale, t.y * overlayScale, t.w * overlayScale,
                    t.h * overlayScale, t.w * overlayScale * 0.5f,
                    overlayColor.r, overlayColor.g, overlayColor.b, overlayColor.a);
        }
        GdiFlush();
        gdiPending = false;
        if (target !is null)
            BitBlt(target, 0, 0, cast(int) width, cast(int) height, memDc, 0, 0, SRCCOPY);
    }

    private static bool near(float a, float b) @safe @nogc pure nothrow
    {
        const d = a - b;
        return d < 0.75f && d > -0.75f;
    }

    private static uint pack(ColorRgba c) @safe @nogc pure nothrow
    {
        return (cast(uint) c.r << 16) | (cast(uint) c.g << 8) | c.b;
    }

    private void flushGdi() @trusted @nogc nothrow
    {
        if (gdiPending)
        {
            GdiFlush();
            gdiPending = false;
        }
    }

    private void flushGdiIfOverlaps(float rx, float ry, float rw, float rh) @trusted @nogc nothrow
    {
        if (!gdiPending)
            return;
        const int x0 = cast(int) rx - 3;
        const int y0 = cast(int) ry - 3;
        const int x1 = cast(int)(rx + rw) + 3;
        const int y1 = cast(int)(ry + rh) + 3;
        if (x1 > gdiDirtyX0 && x0 < gdiDirtyX1 && y1 > gdiDirtyY0 && y0 < gdiDirtyY1)
            flushGdi();
    }

    private void pushClip(int x0, int y0, int x1, int y1,
        float cornerRadius = 0, float rx = 0, float ry = 0, float rw = 0, float rh = 0) @trusted @nogc nothrow
    {
        if (clipDepth >= clips.length)
            return;
        auto p = clips[clipDepth - 1];
        auto next = Clip(max(p.x0, x0), max(p.y0, y0), min(p.x1, x1), min(p.y1, y1),
            p.hasRoundedRect, p.rx, p.ry, p.rw, p.rh, p.rRadius);
        if (cornerRadius > 0.5f && rw > 0 && rh > 0)
        {
            next.hasRoundedRect = true;
            next.rx = rx;
            next.ry = ry;
            next.rw = rw;
            next.rh = rh;
            next.rRadius = cornerRadius;
        }
        clips[clipDepth++] = next;
        clipGen++;
    }

    private void popClip() @trusted @nogc nothrow
    {
        if (clipDepth > 1)
        {
            clipDepth--;
            clipGen++;
        }
    }

    private void syncGdiClip() @trusted @nogc nothrow
    {
        if (appliedClipGen == clipGen)
            return;
        appliedClipGen = clipGen;
        if (clipDepth <= 1)
        {
            SelectClipRgn(memDc, null);
            return;
        }
        const cl = clips[clipDepth - 1];
        if (clipRgn is null)
            clipRgn = CreateRectRgn(cl.x0, cl.y0, cl.x1, cl.y1);
        else
            SetRectRgn(clipRgn, cl.x0, cl.y0, cl.x1, cl.y1);
        SelectClipRgn(memDc, clipRgn);
    }

    private void drawText(ref DrawCmd cmd) @trusted nothrow
    {
        if (!cmd.text.length)
            return;
        const cl = clipDepth > 0 ? clips[clipDepth - 1] : Clip(0, 0, cast(int) width, cast(int) height);
        const bx = cast(int) cmd.x;
        const baseline = cast(int)(cmd.y + 0.5f);
        const approxAscent = max(8, cast(int)(cmd.fontSize * 1.4f + 2));
        const approxDescent = max(4, cast(int)(cmd.fontSize * 0.5f + 2));
        if (clipDepth > 0)
        {
            if (bx >= cl.x1 || baseline + approxDescent < cl.y0 || baseline - approxAscent > cl.y1)
                return;
        }
        syncGdiClip();
        wchar[4096] buf = void;
        const n = utf8ToUtf16(cmd.text, buf[]);
        const int px = cast(int)(cmd.fontSize + 0.5f);
        const int tx = cast(int)(cmd.x + 0.5f);
        const int ty = cast(int)(cmd.y + 0.5f);
        bool drewSmooth = false;
        if (px >= Win32GdiVariableFontSmoothCutoffPx && gFontSmoothingMode != FontSmoothingMode.aliased)
        {
            const fam = cmd.fontFamily.length ? cmd.fontFamily : (gDefaultUiFont.length ? gDefaultUiFont : "Segoe UI");
            drewSmooth = drawWin32SmoothTextW(
                memDc, tx, ty, buf[0 .. n], px, fam, cmd.bold,
                cmd.color.r, cmd.color.g, cmd.color.b,
                gFontSmoothingMode != FontSmoothingMode.grayscale, false,
                cl.x0, cl.y0, cl.x1 - cl.x0, cl.y1 - cl.y0
            );
        }
        if (!drewSmooth)
        {
            SelectObject(memDc, fontFor(px, cmd.bold, cmd.fontFamily));
            SetTextColor(memDc, RGB(cmd.color.r, cmd.color.g, cmd.color.b));
            TextOutW(memDc, tx, ty, buf.ptr, cast(int) n);
        }
        const int tx0 = max(cl.x0, bx - 4);
        const int ty0 = max(cl.y0, baseline - approxAscent);
        const int tx1 = min(cl.x1, bx + cast(int)(cmd.text.length * cmd.fontSize * 2.0f + 16));
        const int ty1 = min(cl.y1, baseline + approxDescent);
        if (!gdiPending)
        {
            gdiDirtyX0 = tx0;
            gdiDirtyY0 = ty0;
            gdiDirtyX1 = tx1;
            gdiDirtyY1 = ty1;
            gdiPending = true;
        }
        else
        {
            if (tx0 < gdiDirtyX0) gdiDirtyX0 = tx0;
            if (ty0 < gdiDirtyY0) gdiDirtyY0 = ty0;
            if (tx1 > gdiDirtyX1) gdiDirtyX1 = tx1;
            if (ty1 > gdiDirtyY1) gdiDirtyY1 = ty1;
        }
    }
}

// ---------------------------------------------------------------------------
// System helpers
// ---------------------------------------------------------------------------

/// True when Windows apps are set to dark mode (Settings > Personalization > Colors).
bool systemPrefersDark() @trusted nothrow
{
    DWORD value = 1;
    DWORD size = DWORD.sizeof;
    enum RRF_RT_REG_DWORD = 0x00000010;
    auto rc = RegGetValueW(HKEY_CURRENT_USER,
        "Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"w.ptr,
        "AppsUseLightTheme"w.ptr, RRF_RT_REG_DWORD, null, &value, &size);
    if (rc != ERROR_SUCCESS)
        return false;
    return value == 0;
}

private void enablePerMonitorDpi() @trusted nothrow
{
    auto user32 = GetModuleHandleW("user32.dll"w.ptr);
    if (user32 is null)
        return;
    auto fn = cast(SetDpiCtxFn) GetProcAddress(user32, "SetProcessDpiAwarenessContext");
    if (fn !is null)
        fn(cast(HANDLE) cast(ptrdiff_t)-4); // DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2
    else
        SetProcessDPIAware();
}

private float dpiScaleFor(HWND hwnd) @trusted nothrow
{
    auto user32 = GetModuleHandleW("user32.dll"w.ptr);
    if (user32 !is null)
    {
        auto fn = cast(GetDpiForWindowFn) GetProcAddress(user32, "GetDpiForWindow");
        if (fn !is null && hwnd !is null)
        {
            const dpi = fn(hwnd);
            if (dpi > 0)
                return dpi / 96.0f;
        }
    }
    auto dc = GetDC(null);
    const dpi = GetDeviceCaps(dc, LOGPIXELSX);
    ReleaseDC(null, dc);
    return dpi > 0 ? dpi / 96.0f : 1.0f;
}

private __gshared DwmSetAttrFn gDwmSetAttr;
private __gshared DwmExtendFrameFn gDwmExtend;
private __gshared bool gDwmResolved;

private void ensureDwm() @trusted nothrow
{
    if (gDwmResolved)
        return;
    gDwmResolved = true;
    auto dwm = LoadLibraryW("dwmapi.dll"w.ptr);
    if (dwm is null)
        return;
    gDwmSetAttr = cast(DwmSetAttrFn) GetProcAddress(dwm, "DwmSetWindowAttribute");
    gDwmExtend = cast(DwmExtendFrameFn) GetProcAddress(dwm, "DwmExtendFrameIntoClientArea");
}

private void setDarkTitleBar(HWND hwnd, bool dark) @trusted nothrow
{
    ensureDwm();
    if (gDwmSetAttr !is null)
    {
        BOOL v = dark ? TRUE : FALSE;
        gDwmSetAttr(hwnd, 20, &v, BOOL.sizeof); // DWMWA_USE_IMMERSIVE_DARK_MODE
    }
}

private void setBackdropColorAttr(HWND hwnd, ColorRgba col) @trusted nothrow
{
    ensureDwm();
    if (gDwmSetAttr !is null && hwnd !is null)
    {
        BOOL dark = relativeLuminance(col) < 0.5f ? TRUE : FALSE;
        gDwmSetAttr(hwnd, 20, &dark, BOOL.sizeof);
        DWORD cap = RGB(col.r, col.g, col.b);
        gDwmSetAttr(hwnd, 35, &cap, DWORD.sizeof); // DWMWA_CAPTION_COLOR
    }
}

private void enableRimlessDwmShadowAndCorners(HWND hwnd) @trusted nothrow
{
    ensureDwm();
    if (gDwmExtend !is null)
    {
        MARGINS_ m = MARGINS_(0, 0, 0, 1);
        gDwmExtend(hwnd, &m);
    }
    if (gDwmSetAttr !is null)
    {
        DWORD roundPref = 2; // DWMWCP_ROUND
        gDwmSetAttr(hwnd, 33, &roundPref, DWORD.sizeof); // DWMWA_WINDOW_CORNER_PREFERENCE
    }
}

private string keyName(WPARAM vk) @safe pure nothrow
{
    switch (vk)
    {
    case VK_TAB:
        return "Tab";
    case VK_RETURN:
        return "Enter";
    case VK_BACK:
        return "Backspace";
    case VK_ESCAPE:
        return "Escape";
    case VK_DELETE:
        return "Delete";
    case VK_LEFT:
        return "ArrowLeft";
    case VK_RIGHT:
        return "ArrowRight";
    case VK_UP:
        return "ArrowUp";
    case VK_DOWN:
        return "ArrowDown";
    case VK_HOME:
        return "Home";
    case VK_END:
        return "End";
    case VK_PRIOR:
        return "PageUp";
    case VK_NEXT:
        return "PageDown";
    case VK_F5:
        return "F5";
    case VK_F12:
        return "F12";
    case 0xBC: // VK_OEM_COMMA
        return ",";
    case VK_BROWSER_BACK_:
        return "BrowserBack";
    case VK_BROWSER_FORWARD_:
        return "BrowserForward";
    default:
        return null;
    }
}

// ---------------------------------------------------------------------------
// Host
// ---------------------------------------------------------------------------

private __gshared Win32Host[HWND] gWin32Hosts;
private __gshared Win32Host gCreatingHost;
private __gshared bool[string] gRegisteredClasses;

final class Win32Host : UiHost
{
    DuiApp* app;
    HWND hwnd;
    GdiBackend backend;
    VelloRenderBackend velloBackend;
    RenderBackend activeBackend;
    bool usingGpuBackend;
    WindowChromeMode chromeMode = WindowChromeMode.native_;
    float titleBarHeightPx = topBarHeightPx;
    KitState kitState;

    bool useSeamlessTitleBar() const @safe @nogc pure nothrow
    {
        return chromeMode == WindowChromeMode.rimless;
    }
    bool postQuitOnDestroy = true;
    int minLogicalWidth = 720;
    int minLogicalHeight = 480;
    float scale = 1;
    float lastX = -1, lastY = -1;
    bool buttonHeld;
    bool middleHeld;
    wchar pendingHigh;
    HBRUSH bgBrush;
    ColorRgba syncedBg = ColorRgba.rgb(0, 0, 0);
    bool hasPaintedOnce;
    /// Called every ~500 ms on the UI thread (polling panels).
    void delegate() onTick;
    /// Called before keys reach dew (return true to swallow), e.g. Escape closes dialogs.
    bool delegate(KeyEvent) onKeyPre;
    /// Called when Windows switches between light and dark app mode.
    void delegate(bool dark) onSystemTheme;
    bool delegate(uint msg, size_t wp, ptrdiff_t lp) onCustomMessage;
    void delegate(bool stillAnimating) onThemeAnimationState;
    /// Called after Ctrl++ / Ctrl+- / Ctrl+0 changes `app.dew.userZoom`.
    void delegate(float zoom) onZoomChanged;
    /// Optional extra animation predicate (e.g. deep-link highlight pulse) sharing `TIMER_ANIM`.
    bool delegate(float dtMs) onAnimTick;
    /// Optional hook run right after layoutTree (e.g. deep-link scroll-to-anchor); return true to re-layout.
    bool delegate() onPostLayout;
    /// Optional predicate controlling whether resize between `(prevW, prevH)` and `(newW, newH)` requires a tree rebuild.
    bool delegate(float prevW, float prevH, float newW, float newH) @trusted shouldRebuildOnResize;
    /// Called when a second instance activates this main window (with optional `launchPayload`).
    void delegate(string payload) @trusted onActivateFromSecondInstance;
    /// Called after this window has been destroyed.
    void delegate() @trusted onClosed;

    /// >0 while a click/key handler runs (it may open a nested dialog loop);
    /// paints then reuse the last frame instead of rebuilding the tree under it.
    private int dispatchDepth;
    /// True while a blocking DUI confirm/message window is open so the parent can paint the dim overlay.
    private bool nestedDuiDialog;
    private Mutex qLock;
    private void delegate()[] queue;
    private ulong lastFrameTick;
    private bool animTimerActive;
    private uint animTimerMs;
    private bool inSizeMove;
    private bool inZoomScroll;
    private float _lastSyncedZoom = -1.0f;
    private float _lastSyncedScale = -1.0f;
    private Win32FramePacer framePacer;

    this(DuiApp* app) @trusted
    {
        this.app = app;
        qLock = new Mutex();
        backend = new GdiBackend();
    }

    float effectiveScale() const @safe @nogc nothrow
    {
        const z = (app !is null && app.dew.userZoom > 0) ? app.dew.userZoom : 1.0f;
        return scale * z;
    }

    /// Create a native window. Returns false on failure (logged).
    bool create(string title, int logicalW, int logicalH,
        WindowChromeMode mode = WindowChromeMode.native_,
        string className = "DevCentrDevHomeMainWindow",
        HWND ownerHwnd = null,
        bool allowGpu = true) @trusted
    {
        chromeMode = mode;
        enablePerMonitorDpi();
        loadBundledFonts();
        installGdiTextMeasure();
        auto hInst = GetModuleHandleW(null);
        auto classNameW = className.toUTF16z;
        HICON appIcon = loadAppIcon(hInst);
        if (className !in gRegisteredClasses)
        {
            WNDCLASSEXW wc;
            wc.cbSize = WNDCLASSEXW.sizeof;
            wc.style = CS_DBLCLKS;
            wc.lpfnWndProc = &wndProc;
            wc.hInstance = hInst;
            wc.hCursor = LoadCursorW(null, IDC_ARROW);
            wc.hIcon = appIcon;
            wc.hIconSm = appIcon;
            wc.hbrBackground = cast(HBRUSH) GetStockObject(BLACK_BRUSH_);
            wc.lpszClassName = classNameW;
            if (!RegisterClassExW(&wc))
            {
                const err = GetLastError();
                enum DWORD ERROR_CLASS_ALREADY_EXISTS_ = 1410;
                if (err != ERROR_CLASS_ALREADY_EXISTS_)
                {
                    logError("RegisterClassExW failed: error " ~ toStringErr(err));
                    return false;
                }
            }
            gRegisteredClasses[className] = true;
        }
        const sysScale = ownerHwnd !is null ? dpiScaleFor(ownerHwnd) : dpiScaleFor(null);
        const w = cast(int)(logicalW * sysScale);
        const h = cast(int)(logicalH * sysScale);
        RECT wa;
        SystemParametersInfoW(SPI_GETWORKAREA, 0, &wa, 0);
        auto mon = ownerHwnd !is null ? MonitorFromWindow(ownerHwnd, MONITOR_DEFAULTTONEAREST_) : null;
        MONITORINFO_ mi;
        mi.cbSize = MONITORINFO_.sizeof;
        if (mon !is null && GetMonitorInfoW(mon, &mi))
            wa = mi.rcWork;
        const ww = min(w, wa.right - wa.left);
        const wh = min(h, wa.bottom - wa.top);
        int x = wa.left + (wa.right - wa.left - ww) / 2;
        int y = wa.top + (wa.bottom - wa.top - wh) / 2;
        if (ownerHwnd !is null)
        {
            RECT owr;
            if (GetWindowRect(ownerHwnd, &owr))
            {
                x = owr.left + (owr.right - owr.left - ww) / 2;
                y = owr.top + (owr.bottom - owr.top - wh) / 2;
                if (x < wa.left) x = wa.left;
                if (y < wa.top) y = wa.top;
                if (x + ww > wa.right) x = wa.right - ww;
                if (y + wh > wa.bottom) y = wa.bottom - wh;
            }
        }
        gCreatingHost = this;
        scope (exit)
            gCreatingHost = null;
        // Pass null parent so main & settings windows can be switched freely side by side.
        hwnd = CreateWindowExW(0, classNameW, title.toUTF16z, WS_OVERLAPPEDWINDOW,
            x, y, ww, wh, null, null, hInst, null);
        if (hwnd is null)
        {
            logError("CreateWindowExW failed: " ~ errText());
            return false;
        }
        gWin32Hosts[hwnd] = this;
        if (appIcon !is null)
        {
            SendMessageW(hwnd, WM_SETICON_, ICON_BIG_, cast(LPARAM) appIcon);
            SendMessageW(hwnd, WM_SETICON_, ICON_SMALL_, cast(LPARAM) appIcon);
        }
        if (useSeamlessTitleBar())
            applyExtendedTitleBarFrame(cast(void*) hwnd);
        if (app !is null)
            syncNativeWindowFrame(cast(void*) hwnd, app.theme);
        scale = dpiScaleFor(hwnd);
        syncMonitorResolution();
        gMeasureScale = effectiveScale();
        backend.overlayScale = effectiveScale();
        backend.overlays = null;
        activeBackend = backend;
        usingGpuBackend = false;

        string prefRenderer = "auto";
        try
        {
            import std.process : environment;
            prefRenderer = environment.get("VIBRATO_RENDERER", "auto");
        }
        catch (Exception)
        {
        }

        version (Have_vello_d)
        {
            if (allowGpu && prefRenderer != "cpu")
            {
                try
                {
                    RECT rcInit;
                    GetClientRect(hwnd, &rcInit);
                    const uint initW = cast(uint) max(1, rcInit.right - rcInit.left);
                    const uint initH = cast(uint) max(1, rcInit.bottom - rcInit.top);
                    velloBackend = new VelloRenderBackend();
                    velloBackend.attach(hwnd, hInst, initW, initH);
                    if (velloBackend.attached)
                    {
                        activeBackend = velloBackend;
                        usingGpuBackend = true;
                        logInfo("Win32Host using GPU Vello renderer (vello-d).");
                    }
                    else
                    {
                        velloBackend = null;
                        logWarning("GPU Vello renderer unavailable; falling back to fast CPU raster backend.");
                    }
                }
                catch (Throwable e)
                {
                    velloBackend = null;
                    logWarning("GPU Vello initialization failed (" ~ e.msg ~ "); using CPU raster backend.");
                }
            }
        }

        app.dew.backend = activeBackend;
        import dui.engine_defaults : loadAndApplyDuiEngineDefaults;
        loadAndApplyDuiEngineDefaults(*app);
        if (app !is null)
            syncWindowBackground(app.theme.current.colors.windowBackground);
        syncSize();
        framePacer = new Win32FramePacer();
        framePacer.attach(hwnd);
        SetTimer(hwnd, TIMER_TICK, 500, null);
        return true;
    }

    string rendererKind() const @safe @nogc pure nothrow
    {
        return usingGpuBackend ? "gpu-vello" : "cpu-gdi";
    }

    void syncWindowBackground(ColorRgba col) @trusted nothrow
    {
        if (backend !is null)
            backend.clearColor = col;
        if (velloBackend !is null)
        {
            try
                velloBackend.setBackgroundColor(col);
            catch (Exception)
            {
            }
        }
        if (bgBrush !is null && syncedBg.r == col.r && syncedBg.g == col.g && syncedBg.b == col.b && syncedBg.a == col.a)
            return;
        syncedBg = col;
        if (bgBrush !is null)
        {
            DeleteObject(bgBrush);
            bgBrush = null;
        }
        bgBrush = CreateSolidBrush(RGB(col.r, col.g, col.b));
        if (hwnd !is null && app !is null)
            syncNativeWindowFrame(cast(void*) hwnd, app.theme);
        else
            setBackdropColorAttr(hwnd, col);
    }

    void show() @trusted
    {
        ShowWindow(hwnd, SW_SHOWNORMAL);
        SetFocus(hwnd);
        UpdateWindow(hwnd);
        logInfo("Main window shown.");
    }

    /// Restore from minimized/hidden state (preserving maximized), bring to foreground, and pulse glow.
    void restoreAndFocus() @trusted nothrow
    {
        if (hwnd is null || !IsWindow(hwnd))
            return;
        if (IsIconic(hwnd))
            ShowWindow(hwnd, SW_RESTORE);
        else if (!IsWindowVisible(hwnd))
            ShowWindow(hwnd, SW_SHOW);
        if (MonitorFromWindow(hwnd, MONITOR_DEFAULTTONULL_) is null)
        {
            RECT wa;
            if (SystemParametersInfoW(SPI_GETWORKAREA, 0, &wa, 0))
                SetWindowPos(hwnd, null, wa.left + 40, wa.top + 40, 0, 0, SWP_NOSIZE | SWP_NOZORDER);
        }
        BringWindowToTop(hwnd);
        SetForegroundWindow(hwnd);
        if (GetForegroundWindow() != hwnd)
        {
            HWND fg = GetForegroundWindow();
            DWORD fgTid = fg !is null ? GetWindowThreadProcessId(fg, null) : 0;
            DWORD myTid = GetCurrentThreadId();
            bool attached = (fgTid != 0 && fgTid != myTid) && (AttachThreadInput(myTid, fgTid, TRUE) != FALSE);
            scope (exit)
            {
                if (attached)
                    AttachThreadInput(myTid, fgTid, FALSE);
            }
            SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
            SetWindowPos(hwnd, HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
            BringWindowToTop(hwnd);
            SetForegroundWindow(hwnd);
            SetActiveWindow(hwnd);
        }
        ColorRgba accent = ColorRgba(0x2D, 0xD4, 0xBF, 255);
        ColorRgba border = ColorRgba(0x2B, 0x33, 0x45, 255);
        bool hasBorder = false;
        if (app !is null)
        {
            accent = app.theme.current.colors.accent;
            border = app.theme.current.colors.controlBorder;
            hasBorder = true;
        }
        pulseWindowGlow(hwnd, accent, border, hasBorder);
        invalidate();
    }

    /// Standard message loop. Returns the WM_QUIT exit code.
    int run() @trusted
    {
        MSG msg;
        while (GetMessageW(&msg, null, 0, 0) > 0)
        {
            // Collapse a burst of WM_MOUSEMOVE so middle-click autoscroll and
            // hover never queue hundreds of layouts ahead of hit-testing,
            // caption drag, or WM_PAINT.
            if (msg.message == WM_MOUSEMOVE)
            {
                MSG next;
                while (PeekMessageW(&next, msg.hwnd, WM_MOUSEMOVE, WM_MOUSEMOVE, PM_REMOVE))
                    msg = next;
            }
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        return cast(int) msg.wParam;
    }

    // --- UiHost --------------------------------------------------------------

    void message(string title, string body) @trusted
    {
        import dui.window.confirm_window : confirmDialogWasShown, showMessageWindow;

        HWND parent = GetActiveWindow();
        if (parent is null)
            parent = hwnd;
        nestedDuiDialog = true;
        scope (exit)
            nestedDuiDialog = false;
        try
        {
            showMessageWindow(cast(void*) parent, title, body);
            if (confirmDialogWasShown())
            {
                invalidate();
                return;
            }
        }
        catch (Exception)
        {
        }
        MessageBoxW(parent, body.toUTF16z, title.toUTF16z, MB_OK | MB_ICONINFORMATION);
        invalidate();
    }

    bool confirm(string title, string body) @trusted
    {
        import dui.window.confirm_window : confirmDialogWasShown, showConfirmWindow;

        HWND parent = GetActiveWindow();
        if (parent is null)
            parent = hwnd;
        nestedDuiDialog = true;
        scope (exit)
            nestedDuiDialog = false;
        try
        {
            const accepted = showConfirmWindow(cast(void*) parent, title, body);
            if (confirmDialogWasShown())
            {
                invalidate();
                return accepted;
            }
        }
        catch (Exception)
        {
        }
        const r = MessageBoxW(parent, body.toUTF16z, title.toUTF16z, MB_YESNO | MB_ICONQUESTION);
        invalidate();
        return r == IDYES;
    }

    void requestRebuild() @trusted nothrow
    {
        app.requestRebuild();
        invalidate();
    }

    void post(void delegate() dg) @trusted nothrow
    {
        try
        {
            synchronized (qLock)
                queue ~= dg;
        }
        catch (Exception)
            return;
        if (hwnd !is null)
            PostMessageW(hwnd, WM_APP_RUNQUEUE, 0, 0);
    }

    void setClipboard(string text) @trusted
    {
        if (!OpenClipboard(hwnd))
            return;
        scope (exit)
            CloseClipboard();
        EmptyClipboard();
        auto w = toUTF16(text) ~ '\0';
        auto mem = GlobalAlloc(GMEM_MOVEABLE, w.length * wchar.sizeof);
        if (mem is null)
            return;
        auto p = cast(wchar*) GlobalLock(mem);
        p[0 .. w.length] = w[];
        GlobalUnlock(mem);
        SetClipboardData(CF_UNICODETEXT, mem);
    }

    bool captureScreenshotPng(out ubyte[] pngBytes, out ubyte[] rgba, out uint w, out uint h) @trusted
    {
        auto shotBackend = cast(ScreenshotBackend) activeBackend;
        if (shotBackend is null || !shotBackend.captureRgba(rgba, w, h))
        {
            if (backend is null || !backend.captureRgba(rgba, w, h))
                return false;
        }
        pngBytes = encodeRgbaToPng(rgba, w, h);
        return pngBytes.length > 0;
    }

    bool copyScreenshotToClipboard(const(ubyte)[] rgba, uint w, uint h) @trusted
    {
        if (!rgba.length || w == 0 || h == 0 || rgba.length < cast(size_t) w * h * 4)
            return false;
        const size_t pxBytes = cast(size_t) w * h * 4;
        auto mem = GlobalAlloc(GMEM_MOVEABLE, BITMAPINFOHEADER.sizeof + pxBytes);
        if (mem is null)
            return false;
        auto base = cast(ubyte*) GlobalLock(mem);
        if (base is null)
        {
            GlobalFree(mem);
            return false;
        }
        auto hdr = cast(BITMAPINFOHEADER*) base;
        *hdr = BITMAPINFOHEADER.init;
        hdr.biSize = BITMAPINFOHEADER.sizeof;
        hdr.biWidth = cast(int) w;
        hdr.biHeight = cast(int) h; // bottom-up DIB for maximum Windows app compatibility
        hdr.biPlanes = 1;
        hdr.biBitCount = 32;
        hdr.biCompression = BI_RGB;
        hdr.biSizeImage = cast(DWORD) pxBytes;

        auto dst = base + BITMAPINFOHEADER.sizeof;
        foreach (row; 0 .. h)
        {
            const srcY = h - 1 - row;
            foreach (col; 0 .. w)
            {
                const si = (cast(size_t) srcY * w + col) * 4;
                const di = (cast(size_t) row * w + col) * 4;
                dst[di + 0] = rgba[si + 2]; // B
                dst[di + 1] = rgba[si + 1]; // G
                dst[di + 2] = rgba[si + 0]; // R
                dst[di + 3] = rgba[si + 3]; // A
            }
        }
        GlobalUnlock(mem);

        if (!OpenClipboard(hwnd))
        {
            GlobalFree(mem);
            return false;
        }
        scope (exit)
            CloseClipboard();
        EmptyClipboard();
        return SetClipboardData(CF_DIB, mem) !is null;
    }

    string browseFolder(string title, string initialDir) @trusted
    {
        import dui.window.file_dialog : pickFolderDialog;
        auto picked = pickFolderDialog(cast(void*) hwnd, title, initialDir);
        return picked.length ? picked : null;
    }

    void minimizeWindow() @trusted nothrow
    {
        if (hwnd !is null)
            ShowWindow(hwnd, SW_MINIMIZE);
    }

    void toggleMaximizeWindow() @trusted nothrow
    {
        if (hwnd is null)
            return;
        ShowWindow(hwnd, IsZoomed(hwnd) ? SW_RESTORE : SW_MAXIMIZE);
        try
            syncSize();
        catch (Exception)
        {
        }
        invalidate();
    }

    void closeWindow() @trusted nothrow
    {
        if (hwnd !is null)
            PostMessageW(hwnd, WM_CLOSE, 0, 0);
    }

    bool isWindowMaximized() @trusted nothrow
    {
        return hwnd !is null && IsZoomed(hwnd) != 0;
    }

    float uiZoom() @trusted nothrow
    {
        return app !is null ? app.dew.userZoom : 1.0f;
    }

    void setUiZoom(float z) @trusted
    {
        if (app is null)
            return;
        app.dew.setUserZoom(z);
        gMeasureScale = effectiveScale();
        backend.overlayScale = effectiveScale();
        syncSize();
        invalidate();
        if (onZoomChanged !is null)
            onZoomChanged(app.dew.userZoom);
    }

    void toggleInspector() @trusted nothrow
    {
        if (app is null)
            return;
        app.inspectorEnabled = !app.inspectorEnabled;
        invalidate();
    }

    void startAnimTimer() @trusted nothrow
    {
        syncAnimTimer();
    }

    private void syncAnimTimer() @trusted nothrow
    {
        if (hwnd is null || app is null)
            return;
        bool needAny = false;
        bool needVBlank = false;
        try
        {
            needAny = app.hasActiveAnimations();
            static if (__traits(hasMember, DuiApp, "needsVBlankPacer"))
                needVBlank = app.needsVBlankPacer();
            else
                needVBlank = needAny;
        }
        catch (Exception) { }
        if (!needVBlank && onAnimTick !is null)
        {
            try
            {
                if (onAnimTick(0f))
                {
                    needAny = true;
                    needVBlank = true;
                }
            }
            catch (Exception)
            {
            }
        }
        const bool usePacer = framePacer !is null && needVBlank && !inSizeMove;
        if (framePacer !is null)
            framePacer.setActive(usePacer);
        const bool wantTimer = needAny && !usePacer;
        const uint desiredMs = needVBlank ? 16u : 60u;
        if (wantTimer && (!animTimerActive || animTimerMs != desiredMs))
        {
            lastFrameTick = GetTickCount64();
            SetTimer(hwnd, TIMER_ANIM, desiredMs, null);
            animTimerActive = true;
            animTimerMs = desiredMs;
        }
        else if (!wantTimer && animTimerActive)
        {
            KillTimer(hwnd, TIMER_ANIM);
            animTimerActive = false;
            animTimerMs = 0;
        }
    }

    private void cancelPointerCapture() @trusted
    {
        if (!buttonHeld && !middleHeld)
            return;
        buttonHeld = false;
        middleHeld = false;
        if (app !is null)
        {
            PointerEvent ev;
            ev.kind = PointerKind.Mouse;
            ev.phase = PointerPhase.Cancel;
            ev.x = lastX;
            ev.y = lastY;
            dispatchDepth++;
            scope (exit)
                dispatchDepth--;
            app.pointer(ev);
        }
    }

    float viewportWidth() @trusted nothrow
    {
        return app.dew.width;
    }

    float viewportHeight() @trusted nothrow
    {
        return app.dew.height;
    }

    void themeChanged(bool dark) @trusted nothrow
    {
        if (app !is null)
        {
            syncWindowBackground(app.theme.current.colors.windowBackground);
            if (hwnd !is null)
                syncNativeWindowFrame(cast(void*) hwnd, app.theme);
        }
        else if (hwnd !is null)
            setDarkTitleBar(hwnd, dark);
        startAnimTimer();
        invalidate();
    }

    // --- internals ---------------------------------------------------------------

    void invalidate() @trusted nothrow
    {
        if (hwnd !is null)
            InvalidateRect(hwnd, null, FALSE);
    }

    private static string toStringErr(DWORD code) @trusted nothrow
    {
        import std.conv : to;

        try
            return to!string(code);
        catch (Exception)
            return "?";
    }

    private static string errText() @trusted nothrow
    {
        return "error " ~ toStringErr(GetLastError());
    }

    private void syncMonitorResolution() @trusted nothrow
    {
        if (hwnd is null || app is null)
            return;
        auto mon = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST_);
        if (mon is null)
            return;
        MONITORINFO_ mi;
        mi.cbSize = MONITORINFO_.sizeof;
        if (!GetMonitorInfoW(mon, &mi))
            return;
        const int mw = mi.rcMonitor.right - mi.rcMonitor.left;
        const int mh = mi.rcMonitor.bottom - mi.rcMonitor.top;
        if (mw > 0 && mh > 0)
            app.dew.setDisplayResolution(cast(uint) mw, cast(uint) mh);
    }

    private void syncSize() @trusted
    {
        RECT rc;
        GetClientRect(hwnd, &rc);
        const pw = max(1, rc.right - rc.left);
        const ph = max(1, rc.bottom - rc.top);
        const float prevW = app.dew.width;
        const float prevH = app.dew.height;
        gMeasureScale = effectiveScale();
        backend.overlayScale = effectiveScale();
        _lastSyncedZoom = app.dew.userZoom;
        _lastSyncedScale = scale;
        app.dew.syncFromFramebuffer(pw, ph, ScaleFactor.uniform(scale));
        const float newW = app.dew.width;
        const float newH = app.dew.height;
        if (shouldRebuildOnResize is null || shouldRebuildOnResize(prevW, prevH, newW, newH))
            app.requestRebuild();
    }

    private void runQueue() @trusted
    {
        auto prevHost = swapUiHost(this);
        auto prevKit = setActiveKitState(&kitState);
        scope (exit)
        {
            setActiveKitState(prevKit);
            setUiHost(prevHost);
        }
        void delegate()[] items;
        synchronized (qLock)
        {
            items = queue;
            queue = null;
        }
        foreach (dg; items)
        {
            try
                dg();
            catch (Exception e)
                logError("UI task failed: " ~ e.msg);
        }
        if (items.length)
        {
            app.requestRebuild();
            invalidate();
        }
    }

    private void ensureZoomSynced() @trusted
    {
        import std.math : fabs;
        if (app is null || hwnd is null)
            return;
        if (fabs(app.dew.userZoom - _lastSyncedZoom) > 1e-4f || fabs(scale - _lastSyncedScale) > 1e-4f)
        {
            syncSize();
            app.requestRebuild();
        }
    }

    private void layoutForInput() @trusted
    {
        ensureZoomSynced();
        auto prevHost = swapUiHost(this);
        auto prevKit = setActiveKitState(&kitState);
        scope (exit)
        {
            setActiveKitState(prevKit);
            setUiHost(prevHost);
        }
        if (app.needsRebuild)
        {
            syncScrollOffsetsFromStore(app.dew.ui.store);
            gMeasureScale = effectiveScale();
            app.rebuild();
            fixIntrinsicSizes(app.dew.ui.store, app.dew.root);
            layoutTree(app.dew.ui.store, app.dew.root, app.dew.width, app.dew.height);
            if (onPostLayout !is null && onPostLayout())
                layoutTree(app.dew.ui.store, app.dew.root, app.dew.width, app.dew.height);
            if (clampScrollAreas(app.dew.ui.store))
                layoutTree(app.dew.ui.store, app.dew.root, app.dew.width, app.dew.height);
            app.markLayoutValid();
            if (lastX >= 0)
                app.pointer(mouseMove(lastX, lastY));
        }
    }

    private void paint() @trusted
    {
        auto prevHost = swapUiHost(this);
        auto prevKit = setActiveKitState(&kitState);
        scope (exit)
        {
            setActiveKitState(prevKit);
            setUiHost(prevHost);
        }
        import core.time : MonoTime;
        import std.process : environment;
        static int gPerfLogState = -1;
        if (gPerfLogState < 0)
        {
            try
                gPerfLogState = environment.get("VIBRATO_PERF_LOG", "") == "1" ? 1 : 0;
            catch (Exception)
                gPerfLogState = 0;
        }
        const tStart = gPerfLogState == 1 ? MonoTime.currTime : MonoTime.init;
        PAINTSTRUCT ps;
        auto dc = BeginPaint(hwnd, &ps);
        scope (exit)
            EndPaint(hwnd, &ps);
        if (dispatchDepth > 0 && !nestedDuiDialog)
        {
            if (!usingGpuBackend && backend !is null && backend.bits !is null)
                BitBlt(dc, 0, 0, cast(int) backend.width, cast(int) backend.height, backend.memDc, 0, 0, SRCCOPY);
            return;
        }
        try
        {
            layoutForInput();
            const tAfterLayout = gPerfLogState == 1 ? MonoTime.currTime : MonoTime.init;
            const t = GetTickCount64();
            const dt = lastFrameTick ? cast(float)(t - lastFrameTick) : 16f;
            lastFrameTick = t;
            const t0 = MonoTime.currTime;
            syncWindowBackground(app.theme.current.colors.windowBackground);
            backend.overlayColor = app.theme.current.colors.tertiaryLabel;
            backend.overlayScale = effectiveScale();
            if (!usingGpuBackend)
                backend.target = dc;
            app.frame(0);
            hasPaintedOnce = true;
            if (!usingGpuBackend)
                backend.target = null;
            gResampleProfiler.recordFrameMs(cast(float)(MonoTime.currTime - t0).total!"usecs" / 1000.0f);
            syncAnimTimer();
            if (gPerfLogState == 1)
            {
                import std.conv : to;
                const tEnd = MonoTime.currTime;
                const layUs = (tAfterLayout - tStart).total!"usecs";
                const frameUs = (tEnd - tAfterLayout).total!"usecs";
                logInfo("VIBRATO_PERF layout_us=" ~ layUs.to!string ~ " frame_us=" ~ frameUs.to!string);
            }
        }
        catch (Throwable e)
        {
            logError("Paint failed: " ~ e.msg);
        }
    }

    private void onPointer(PointerEvent ev) @trusted
    {
        auto prevHost = swapUiHost(this);
        auto prevKit = setActiveKitState(&kitState);
        scope (exit)
        {
            setActiveKitState(prevKit);
            setUiHost(prevHost);
        }
        layoutForInput();
        lastX = ev.x;
        lastY = ev.y;
        const prevHover = app.hoveredNode;
        const bool wasDraggingScrollbar = app.scrollbars.isDragging();
        const bool wasAutoScrolling = app.scrollbars.isAutoScrolling();
        dispatchDepth++;
        bool handled;
        {
            scope (exit)
                dispatchDepth--;
            handled = app.pointer(ev);
        }
        const bool sbHoverChanged = !handled && ev.phase == PointerPhase.Move
            && app.scrollbars.hoverProximityChanged(ev.x, ev.y);

        if (ev.phase == PointerPhase.Up)
        {
            if (!wasDraggingScrollbar && !wasAutoScrolling)
                app.requestRebuild();
            else if (wasDraggingScrollbar)
                syncScrollOffsetsFromStore(app.dew.ui.store);
            invalidate();
            syncAnimTimer();
        }
        else if (ev.phase == PointerPhase.Down || handled || app.hoveredNode != prevHover || sbHoverChanged)
        {
            invalidate();
            // Let the steady VBlank frame pacer drive autoscroll painting (avoids jagged WM_MOUSEMOVE stalls).
            if (handled && !app.scrollbars.isAutoScrolling() && ev.phase == PointerPhase.Move && hwnd !is null
                && GetTickCount64() - lastFrameTick >= 8)
            {
                UpdateWindow(hwnd);
            }
            syncAnimTimer();
        }
        if (app.scrollbars.isAutoScrolling() != wasAutoScrolling
            || (app.scrollbars.isAutoScrolling() && ev.phase == PointerPhase.Move))
        {
            setCursorForHover();
        }
    }

    private void onKey(KeyEvent ev) @trusted
    {
        auto prevHost = swapUiHost(this);
        auto prevKit = setActiveKitState(&kitState);
        scope (exit)
        {
            setActiveKitState(prevKit);
            setUiHost(prevHost);
        }
        layoutForInput();
        dispatchDepth++;
        scope (exit)
            dispatchDepth--;
        if (ev.phase == KeyPhase.Down && ev.key == "F12")
        {
            toggleInspector();
            return;
        }
        if (onKeyPre !is null && onKeyPre(ev))
        {
            app.requestRebuild();
            invalidate();
            syncAnimTimer();
            return;
        }
        app.key(ev);
        app.requestRebuild();
        invalidate();
        syncAnimTimer();
    }

    private void onTextInput(TextInputEvent ev) @trusted
    {
        auto prevHost = swapUiHost(this);
        auto prevKit = setActiveKitState(&kitState);
        scope (exit)
        {
            setActiveKitState(prevKit);
            setUiHost(prevHost);
        }
        layoutForInput();
        dispatchDepth++;
        scope (exit)
            dispatchDepth--;
        if (app.textInput(ev))
        {
            app.requestRebuild();
            invalidate();
        }
    }

    private void pasteClipboard() @trusted
    {
        auto prevHost = swapUiHost(this);
        auto prevKit = setActiveKitState(&kitState);
        scope (exit)
        {
            setActiveKitState(prevKit);
            setUiHost(prevHost);
        }
        import std.utf : toUTF8;

        if (!IsClipboardFormatAvailable(CF_UNICODETEXT) || !OpenClipboard(hwnd))
            return;
        string text;
        {
            scope (exit)
                CloseClipboard();
            auto h = GetClipboardData(CF_UNICODETEXT);
            if (h is null)
                return;
            auto p = cast(wchar*) GlobalLock(h);
            if (p is null)
                return;
            size_t n;
            while (p[n] != 0)
                n++;
            text = toUTF8(p[0 .. n]);
            GlobalUnlock(h);
        }
        import std.conv : to;

        dispatchDepth++;
        scope (exit)
            dispatchDepth--;
        foreach (dchar c; text)
        {
            if (c == '\r')
                continue;
            if (c == '\n')
            {
                app.key(keyDown("Enter"));
                continue;
            }
            if (c < 32)
                continue;
            app.key(keyDown(to!string(c)));
        }
        app.requestRebuild();
        invalidate();
    }

    private bool setCursorForHover() @trusted
    {
        LPCWSTR cur = IDC_ARROW;
        if (app !is null && lastX >= 0 && lastY >= 0)
        {
            final switch (app.hoveredCursor(lastX, lastY))
            {
            case CursorShape.Default:
                cur = IDC_ARROW;
                break;
            case CursorShape.IBeam:
                cur = IDC_IBEAM;
                break;
            case CursorShape.Pointer:
            case CursorShape.Grab:
            case CursorShape.Grabbing:
                cur = IDC_HAND;
                break;
            case CursorShape.ResizeEW:
                cur = IDC_SIZEWE;
                break;
            case CursorShape.ResizeNS:
            case CursorShape.ScrollNS:
            case CursorShape.ScrollN:
            case CursorShape.ScrollS:
                cur = IDC_SIZENS;
                break;
            case CursorShape.ScrollAll:
                cur = IDC_SIZEALL_;
                break;
            }
        }
        SetCursor(LoadCursorW(null, cur));
        return true;
    }

    private static bool hitTestTitleBarInteractive(ref NodeStore store, NodeId id, float px, float py) @safe
    {
        if (!id.valid || id.index >= store.length)
            return false;
        ref Node n = store[id];
        float lx = px, ly = py;
        n.transform.inversePoint(lx, ly, n.x, n.y, n.w, n.h);
        if (lx < n.x || lx >= n.x + n.w || ly < n.y || ly >= n.y + n.h)
            return false;
        if (n.hitRole == HitTestRole.minimizeButton || n.hitRole == HitTestRole.maximizeButton
            || n.hitRole == HitTestRole.closeButton)
            return false;
        for (auto ch = n.firstChild; ch.valid; ch = store[ch].nextSibling)
        {
            if (hitTestTitleBarInteractive(store, ch, lx, ly))
                return true;
        }
        return n.hitRole == HitTestRole.client
            && (n.focusable || n.onClick !is null || n.kind == NodeKind.Button
                || n.kind == NodeKind.TextField || n.kind == NodeKind.CheckBox);
    }

    private LRESULT seamlessHitTest(LPARAM lp) @trusted
    {
        const int sx = cast(short) LOWORD(lp);
        const int sy = cast(short) HIWORD(lp);
        const eff = effectiveScale();
        bool overControl = false;
        if (app !is null)
        {
            POINT cpt = POINT(sx, sy);
            ScreenToClient(hwnd, &cpt);
            layoutForInput();
            const lx = cpt.x / eff;
            const ly = cpt.y / eff;
            if (ly >= 0f && ly < titleBarHeightPx)
            {
                const role = hitTestWindowRole(app.dew.ui.store, app.dew.root, lx, ly);
                if (role == HitTestRole.client
                    && hitTestTitleBarInteractive(app.dew.ui.store, app.dew.root, lx, ly))
                    overControl = true;
            }
        }
        return hitTestExtendedTitleBar(hwnd, sx, sy, eff, titleBarHeightPx, overControl,
            46f, titleBarHeightPx, 6f);
    }

    package LRESULT handle(UINT msg, WPARAM wp, LPARAM lp) @trusted
    {
        if (onCustomMessage !is null && onCustomMessage(msg, cast(size_t) wp, cast(ptrdiff_t) lp))
            return 0;
        switch (msg)
        {
        case WM_NCCALCSIZE_:
            if (useSeamlessTitleBar())
                return handleExtendedTitleBarNcCalcSize(hwnd, wp, lp);
            break;
        case WM_NCHITTEST_:
            if (useSeamlessTitleBar() && app !is null)
                return seamlessHitTest(lp);
            break;
        case WM_NCLBUTTONDOWN_:
            if (useSeamlessTitleBar() && (wp == HTMINBUTTON_ || wp == HTMAXBUTTON_ || wp == HTCLOSE_))
            {
                POINT pt = POINT(cast(short) LOWORD(lp), cast(short) HIWORD(lp));
                ScreenToClient(hwnd, &pt);
                const eff = effectiveScale();
                onPointer(mouseDown(pt.x / eff, pt.y / eff));
                return 0;
            }
            break;
        case WM_NCLBUTTONUP_:
            if (useSeamlessTitleBar())
            {
                if (wp == HTMINBUTTON_)
                {
                    if (app !is null)
                        app.clearHover();
                    minimizeWindow();
                    return 0;
                }
                if (wp == HTMAXBUTTON_)
                {
                    if (app !is null)
                        app.clearHover();
                    toggleMaximizeWindow();
                    if (app !is null)
                        app.requestRebuild();
                    return 0;
                }
                if (wp == HTCLOSE_)
                {
                    if (app !is null)
                        app.clearHover();
                    closeWindow();
                    return 0;
                }
            }
            break;
        case WM_NCMOUSEMOVE_:
            if (useSeamlessTitleBar())
            {
                if (wp == HTMINBUTTON_ || wp == HTMAXBUTTON_ || wp == HTCLOSE_)
                {
                    TRACKMOUSEEVENT tme;
                    tme.cbSize = TRACKMOUSEEVENT.sizeof;
                    tme.dwFlags = TME_LEAVE | TME_NONCLIENT_;
                    tme.hwndTrack = hwnd;
                    TrackMouseEvent(&tme);
                    POINT pt = POINT(cast(short) LOWORD(lp), cast(short) HIWORD(lp));
                    ScreenToClient(hwnd, &pt);
                    const eff = effectiveScale();
                    onPointer(mouseMove(pt.x / eff, pt.y / eff, false));
                    return 0;
                }
                if (app !is null && (app.hoveredNode.valid || app.pressedNode.valid))
                {
                    app.clearHover();
                    lastX = lastY = -1;
                    invalidate();
                }
            }
            break;
        case WM_NCMOUSELEAVE_:
            if (useSeamlessTitleBar() && app !is null)
            {
                app.clearHover();
                lastX = lastY = -1;
                invalidate();
                return 0;
            }
            break;
        case WM_PAINT:
            if (app !is null && app.theme.animating && backend !is null)
                backend.clearColor = app.theme.current.colors.windowBackground;
            paint();
            if (onThemeAnimationState !is null && app !is null)
                onThemeAnimationState(app.theme.animating);
            return 0;
        case WM_ERASEBKGND:
            if (!hasPaintedOnce && wp != 0)
            {
                RECT rc;
                GetClientRect(hwnd, &rc);
                FillRect(cast(HDC) wp, &rc, bgBrush !is null ? bgBrush : cast(HBRUSH) GetStockObject(BLACK_BRUSH_));
            }
            return 1;
        case WM_SIZE:
            if (app !is null && wp != SIZE_MINIMIZED)
            {
                syncSize();
                if (wp == SIZE_MAXIMIZED || wp == SIZE_RESTORED)
                    app.requestRebuild();
                RedrawWindow(hwnd, null, null, RDW_INVALIDATE_ | RDW_UPDATENOW_ | RDW_NOERASE_);
            }
            return 0;
        case WM_ENTERSIZEMOVE_:
            inSizeMove = true;
            if (framePacer !is null)
                framePacer.setActive(false);
            return 0;
        case WM_EXITSIZEMOVE_:
            inSizeMove = false;
            if (usingGpuBackend && velloBackend !is null)
                velloBackend.trimResizeBuffers();
            syncAnimTimer();
            return 0;
        case WM_DISPLAYCHANGE_:
            syncMonitorResolution();
            syncSize();
            invalidate();
            return 0;
        case WM_DPICHANGED_:
            {
                scale = HIWORD(wp) / 96.0f;
                auto r = cast(RECT*) lp;
                SetWindowPos(hwnd, null, r.left, r.top, r.right - r.left, r.bottom - r.top,
                    SWP_NOZORDER | SWP_NOACTIVATE);
                syncMonitorResolution();
                syncSize();
                invalidate();
            }
            return 0;
        case WM_MOUSEMOVE:
            {
                if (!buttonHeld)
                {
                    TRACKMOUSEEVENT tme;
                    tme.cbSize = TRACKMOUSEEVENT.sizeof;
                    tme.dwFlags = TME_LEAVE;
                    tme.hwndTrack = hwnd;
                    TrackMouseEvent(&tme);
                }
                const eff = effectiveScale();
                const x = cast(short) LOWORD(lp) / eff;
                const y = cast(short) HIWORD(lp) / eff;
                const btn = (middleHeld && !buttonHeld) ? PointerButton.Middle : PointerButton.Left;
                onPointer(mouseMove(x, y, buttonHeld || middleHeld, btn));
            }
            return 0;
        case WM_MOUSELEAVE:
            if (app !is null)
                app.clearHover();
            lastX = lastY = -1;
            invalidate();
            return 0;
        case WM_LBUTTONDOWN:
        case WM_LBUTTONDBLCLK:
            SetCapture(hwnd);
            buttonHeld = true;
            {
                const eff = effectiveScale();
                onPointer(mouseDown(cast(short) LOWORD(lp) / eff, cast(short) HIWORD(lp) / eff));
            }
            return 0;
        case WM_LBUTTONUP:
            // Clear the held flag before ReleaseCapture. Windows sends
            // WM_CAPTURECHANGED synchronously from ReleaseCapture; if the
            // flag is still set, that handler cancels the press and Dew
            // never sees the Up that fires the click.
            buttonHeld = false;
            if (!middleHeld)
                ReleaseCapture();
            {
                const eff = effectiveScale();
                onPointer(mouseUp(cast(short) LOWORD(lp) / eff, cast(short) HIWORD(lp) / eff));
            }
            return 0;
        case WM_MBUTTONDOWN_:
            SetCapture(hwnd);
            middleHeld = true;
            {
                const eff = effectiveScale();
                onPointer(mouseDown(cast(short) LOWORD(lp) / eff, cast(short) HIWORD(lp) / eff, PointerButton.Middle));
            }
            return 0;
        case WM_MBUTTONUP_:
            // Same capture-release order as left-button up: cancelPointerCapture
            // must not run between ReleaseCapture and the matching mouse Up.
            middleHeld = false;
            if (!buttonHeld)
                ReleaseCapture();
            {
                const eff = effectiveScale();
                onPointer(mouseUp(cast(short) LOWORD(lp) / eff, cast(short) HIWORD(lp) / eff, PointerButton.Middle));
            }
            return 0;
        case WM_RBUTTONDOWN_:
            if (app !is null && app.scrollbars.isAutoScrolling())
            {
                const eff = effectiveScale();
                onPointer(mouseDown(cast(short) LOWORD(lp) / eff, cast(short) HIWORD(lp) / eff, PointerButton.Right));
                return 0;
            }
            break;
        case WM_CAPTURECHANGED_:
            if (cast(HWND) lp != hwnd)
                cancelPointerCapture();
            break;
        case WM_KILLFOCUS_:
            cancelPointerCapture();
            if (app !is null && app.scrollbars.isAutoScrolling())
            {
                app.scrollbars.cancelAutoScroll();
                invalidate();
                syncAnimTimer();
            }
            break;
        case WM_XBUTTONDOWN_:
            return TRUE;
        case WM_XBUTTONUP_:
            {
                const eff = effectiveScale();
                const x = cast(short) LOWORD(lp) / eff;
                const y = cast(short) HIWORD(lp) / eff;
                const xb = HIWORD(wp);
                if (xb == 1)
                {
                    dispatchDepth++;
                    scope (exit)
                        dispatchDepth--;
                    if (app.pointer(mouseBack(x, y)))
                    {
                        app.requestRebuild();
                        invalidate();
                    }
                    return TRUE;
                }
                if (xb == 2)
                {
                    dispatchDepth++;
                    scope (exit)
                        dispatchDepth--;
                    if (app.pointer(mouseForward(x, y)))
                    {
                        app.requestRebuild();
                        invalidate();
                    }
                    return TRUE;
                }
            }
            break;
        case WM_APPCOMMAND_:
            {
                const cmd = cast(int)((HIWORD(lp)) & ~0xF000);
                if (cmd == APPCOMMAND_BROWSER_BACKWARD_ || cmd == APPCOMMAND_BROWSER_FORWARD_)
                {
                    dispatchDepth++;
                    scope (exit)
                        dispatchDepth--;
                    auto ev = cmd == APPCOMMAND_BROWSER_BACKWARD_ ? mouseBack(0, 0) : mouseForward(0, 0);
                    if (app.pointer(ev))
                    {
                        app.requestRebuild();
                        invalidate();
                        return TRUE;
                    }
                }
            }
            break;
        case WM_MOUSEWHEEL:
            {
                const ctrl = (GetKeyState(VK_CONTROL) & 0x8000) != 0;
                const shift = (GetKeyState(VK_SHIFT) & 0x8000) != 0;
                const alt = (GetKeyState(VK_MENU) & 0x8000) != 0;
                const delta = cast(short) HIWORD(wp);
                POINT pt = POINT(cast(short) LOWORD(lp), cast(short) HIWORD(lp));
                ScreenToClient(hwnd, &pt);
                const eff = effectiveScale();
                layoutForInput();
                auto prevHost = swapUiHost(this);
                auto prevKit = setActiveKitState(&kitState);
                scope (exit)
                {
                    setActiveKitState(prevKit);
                    setUiHost(prevHost);
                }
                auto we = wheelEvent(pt.x / eff, pt.y / eff, 0, delta / 120.0f, ctrl, shift, alt);
                if (app.wheel(we))
                {
                    invalidate();
                    syncAnimTimer();
                }
            }
            return 0;
        case WM_SETCURSOR:
            if (LOWORD(lp) == HTCLIENT_)
            {
                POINT pt;
                if (GetCursorPos(&pt) && ScreenToClient(hwnd, &pt))
                {
                    const eff = effectiveScale();
                    lastX = pt.x / eff;
                    lastY = pt.y / eff;
                }
                return setCursorForHover() ? 1 : 0;
            }
            break;
        case WM_KEYDOWN:
        case WM_SYSKEYDOWN:
            {
                const ctrl = (GetKeyState(VK_CONTROL) & 0x8000) != 0;
                const shift = (GetKeyState(VK_SHIFT) & 0x8000) != 0;
                const alt = (GetKeyState(VK_MENU) & 0x8000) != 0;
                if (ctrl && !alt)
                {
                    if (wp == VK_OEM_PLUS_ || wp == VK_ADD)
                    {
                        setUiZoom(uiZoom() + DewZoomStep);
                        return 0;
                    }
                    if (wp == VK_OEM_MINUS_ || wp == VK_SUBTRACT)
                    {
                        setUiZoom(uiZoom() - DewZoomStep);
                        return 0;
                    }
                    if (wp == '0' || wp == VK_NUMPAD0)
                    {
                        setUiZoom(1.0f);
                        return 0;
                    }
                    if (shift && wp == 'I')
                    {
                        toggleInspector();
                        return 0;
                    }
                }
                auto name = keyName(wp);
                if (name is null && (ctrl || alt) && wp >= 'A' && wp <= 'Z')
                {
                    static immutable string[26] letters = [
                        "A","B","C","D","E","F","G","H","I","J","K","L","M",
                        "N","O","P","Q","R","S","T","U","V","W","X","Y","Z"
                    ];
                    name = letters[wp - 'A'];
                }
                if (name !is null)
                {
                    KeyEvent ev;
                    ev.key = name;
                    ev.phase = (lp & (1 << 30)) ? KeyPhase.Repeat : KeyPhase.Down;
                    ev.shift = shift;
                    ev.ctrl = ctrl;
                    ev.alt = alt;
                    onKey(ev);
                    return 0;
                }
            }
            break;
        case WM_CHAR:
            {
                const ctrl = (GetKeyState(VK_CONTROL) & 0x8000) != 0;
                if (ctrl)
                    return 0;
                const wc = cast(wchar) wp;
                if (wc >= 0xD800 && wc < 0xDC00)
                {
                    pendingHigh = wc;
                    return 0;
                }
                dchar c = wc;
                if (wc >= 0xDC00 && wc < 0xE000 && pendingHigh)
                {
                    c = 0x10000 + ((pendingHigh - 0xD800) << 10) + (wc - 0xDC00);
                    pendingHigh = 0;
                }
                if (c < 32 || c == 127)
                    return 0;
                import std.conv : to;

                onTextInput(textInput(to!string(c)));
            }
            return 0;
        case WM_APP_FRAME_TICK:
            {
                scope (exit)
                    if (framePacer !is null)
                        framePacer.acknowledgeTick();
                if (app !is null)
                {
                    const bool moreApp = app.tickAnimations();
                    const bool moreExtra = onAnimTick !is null && onAnimTick(16f);
                    if (app.theme.animating)
                    {
                        app.dew.windowBackground = app.theme.current.colors.windowBackground;
                        if (backend !is null)
                            backend.clearColor = app.theme.current.colors.windowBackground;
                    }
                    if (moreApp || moreExtra || app.needsRebuild)
                    {
                        // Queue WM_PAINT instead of painting inside the tick.
                        // RDW_UPDATENOW kept the UI thread in layout/Vello while
                        // caption hit-testing and queued clicks waited, which
                        // made a rimless window feel immovable during autoscroll.
                        invalidate();
                    }
                    else
                    {
                        syncAnimTimer();
                    }
                    if (onThemeAnimationState !is null)
                        onThemeAnimationState(app.theme.animating);
                }
            }
            return 0;
        case WM_TIMER:
            if (wp == TIMER_ANIM)
            {
                const bool moreApp = app.tickAnimations();
                const bool moreExtra = onAnimTick !is null && onAnimTick(cast(float)(animTimerMs ? animTimerMs : 16u));
                if (moreApp || moreExtra || app.needsRebuild)
                    invalidate();
                if (!app.hasActiveAnimations() && !moreExtra)
                    syncAnimTimer();
            }
            else if (wp == TIMER_TICK)
            {
                ensureZoomSynced();
                if (onTick !is null)
                {
                    try
                        onTick();
                    catch (Exception e)
                        logWarning("Tick failed: " ~ e.msg);
                }
            }
            return 0;
        case WM_APP_RUNQUEUE:
            runQueue();
            return 0;
        case WM_APP_ACTIVATE:
            restoreAndFocus();
            if (onActivateFromSecondInstance !is null)
                onActivateFromSecondInstance(null);
            return 0;
        case WM_COPYDATA_:
            {
                auto cds = cast(const(COPYDATASTRUCT_)*) lp;
                if (cds !is null && cds.dwData == COPYDATA_VIBRATO_LAUNCH && cds.cbData > 0 && cds.lpData !is null)
                {
                    auto payload = (cast(const(char)*) cds.lpData)[0 .. cds.cbData].idup;
                    restoreAndFocus();
                    if (onActivateFromSecondInstance !is null)
                        onActivateFromSecondInstance(payload);
                    return TRUE;
                }
            }
            break;
        case WM_SETTINGCHANGE:
            if (gFontSmoothingMode == FontSmoothingMode.osDefault)
            {
                setGdiFontSmoothing(FontSmoothingMode.osDefault);
                invalidate();
            }
            if (lp != 0)
            {
                auto s = cast(const(wchar)*) lp;
                size_t n;
                while (s[n] != 0 && n < 64)
                    n++;
                if (s[0 .. n] == "ImmersiveColorSet"w && onSystemTheme !is null)
                    onSystemTheme(systemPrefersDark());
            }
            break;
        case WM_GETMINMAXINFO:
            {
                auto mmi = cast(MINMAXINFO*) lp;
                mmi.ptMinTrackSize.x = cast(int)(minLogicalWidth * scale);
                mmi.ptMinTrackSize.y = cast(int)(minLogicalHeight * scale);
            }
            return 0;
        case WM_CLOSE:
            DestroyWindow(hwnd);
            return 0;
        case WM_DESTROY:
            if (framePacer !is null)
            {
                framePacer.stop();
                framePacer = null;
            }
            KillTimer(hwnd, TIMER_TICK);
            KillTimer(hwnd, TIMER_ANIM);
            animTimerActive = false;
            if (velloBackend !is null)
            {
                velloBackend.shutdown();
                velloBackend = null;
            }
            if (backend !is null)
                backend.shutdown();
            if (bgBrush !is null)
            {
                DeleteObject(bgBrush);
                bgBrush = null;
            }
            auto deadHwnd = hwnd;
            if (deadHwnd !is null)
                gWin32Hosts.remove(deadHwnd);
            hwnd = null;
            if (onClosed !is null)
            {
                try
                    onClosed();
                catch (Exception e)
                    logWarning("onClosed failed: " ~ e.msg);
            }
            if (postQuitOnDestroy)
                PostQuitMessage(0);
            return 0;
        default:
            break;
        }
        return DefWindowProcW(hwnd, msg, wp, lp);
    }
}

private enum float DewZoomStep = 0.1f;

private extern (Windows) LRESULT wndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) nothrow
{
    try
    {
        Win32Host host;
        if (auto p = hwnd in gWin32Hosts)
            host = *p;
        else if (gCreatingHost !is null)
        {
            host = gCreatingHost;
            if (host.hwnd is null)
                host.hwnd = hwnd;
        }
        if (host !is null)
            return host.handle(msg, wp, lp);
    }
    catch (Throwable e)
    {
        try
            logError("Window procedure error: " ~ e.msg);
        catch (Exception)
        {
        }
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

unittest
{
    assert(pulseGlowEnvelope(0f) == 0f);
    assert(pulseGlowEnvelope(1f) == 0f);
    float peak = 0f;
    foreach (i; 1 .. 100)
    {
        const float v = pulseGlowEnvelope(i / 100f);
        assert(v >= 0f && v <= 1f);
        if (v > peak) peak = v;
    }
    assert(peak > 0.85f);

    auto name = "Local\\DevHomeUnitTest_" ~ __TIMESTAMP__;
    auto g1 = acquireDevHomeSingleInstance(null, name, null);
    assert(!g1.alreadyRunning && g1.handle !is null);
    auto g2 = acquireDevHomeSingleInstance(null, name, null);
    assert(g2.alreadyRunning && g2.handle is null);
    g1.release();
    auto g3 = acquireDevHomeSingleInstance(null, name, null);
    assert(!g3.alreadyRunning && g3.handle !is null);
    g3.release();
}
