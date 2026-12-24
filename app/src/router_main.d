/// Separate-process DevCentr Ecosystem App Router (`DevRouter.exe`).
///
/// Renders a UAC-style dimmed monitor overlay using Win32 layered window + GDI+
/// (zero WebView2 overhead, sub-40 ms launch). Shows a backgroundless centered top bar
/// (`Show on primary screen` checkbox + `S / M / L` icon size selector), the title
/// `Choose an app to route your request to.`, and a center-aligned flex-wrap strip of
/// installed DevCentr ecosystem apps that accept the current entity type.
module router_main;

import modules.router.router_config;
import std.algorithm.comparison : max, min;
import std.conv : to;
import std.string : startsWith, strip, toLower;

version (Windows)
{
    import core.sys.windows.windef;
    import core.sys.windows.winbase : GetLastError, GetModuleHandleW;
    import core.sys.windows.winuser;
    import core.sys.windows.wingdi;
    import std.utf : toUTF16z;

    // ----------------------------------------------------------------- GDI+ C ABI
    alias GpStatus = int;
    alias GpGraphics = void;
    alias GpBrush = void;
    alias GpSolidFill = void;
    alias GpPen = void;
    alias GpPath = void;
    alias GpFontFamily = void;
    alias GpFont = void;
    alias GpStringFormat = void;
    alias GpBitmap = void;
    alias GpImage = void;
    alias ARGB = uint;

    struct GdiplusStartupInput
    {
        uint GdiplusVersion = 1;
        void* DebugEventCallback = null;
        BOOL SuppressBackgroundThread = FALSE;
        BOOL SuppressExternalCodecs = FALSE;
    }

    struct RectF
    {
        float X, Y, Width, Height;
    }

    struct PointF
    {
        float X, Y;
    }

    extern (Windows) @nogc nothrow
    {
        GpStatus GdiplusStartup(ULONG_PTR* token, const GdiplusStartupInput* input, void* output);
        void GdiplusShutdown(ULONG_PTR token);

        GpStatus GdipCreateFromHDC(HDC hdc, GpGraphics** graphics);
        GpStatus GdipDeleteGraphics(GpGraphics* graphics);
        GpStatus GdipSetSmoothingMode(GpGraphics* graphics, int smoothingMode);
        GpStatus GdipSetTextRenderingHint(GpGraphics* graphics, int mode);
        GpStatus GdipGraphicsClear(GpGraphics* graphics, ARGB color);
        GpStatus GdipSetInterpolationMode(GpGraphics* graphics, int mode);

        GpStatus GdipCreateSolidFill(ARGB color, GpSolidFill** brush);
        GpStatus GdipDeleteBrush(GpBrush* brush);
        GpStatus GdipFillRectangle(GpGraphics* graphics, GpBrush* brush, float x, float y, float width, float height);
        GpStatus GdipFillPath(GpGraphics* graphics, GpBrush* brush, GpPath* path);

        GpStatus GdipCreatePen1(ARGB color, float width, int unit, GpPen** pen);
        GpStatus GdipDeletePen(GpPen* pen);
        GpStatus GdipDrawPath(GpGraphics* graphics, GpPen* pen, GpPath* path);
        GpStatus GdipDrawLine(GpGraphics* graphics, GpPen* pen, float x1, float y1, float x2, float y2);

        GpStatus GdipCreatePath(int brushMode, GpPath** path);
        GpStatus GdipDeletePath(GpPath* path);
        GpStatus GdipAddPathArc(GpPath* path, float x, float y, float width, float height, float startAngle, float sweepAngle);
        GpStatus GdipClosePathFigure(GpPath* path);

        GpStatus GdipCreateFontFamilyFromName(const(wchar)* name, void* fontCollection, GpFontFamily** fontFamily);
        GpStatus GdipDeleteFontFamily(GpFontFamily* fontFamily);
        GpStatus GdipCreateFont(const GpFontFamily* fontFamily, float emSize, int style, int unit, GpFont** font);
        GpStatus GdipDeleteFont(GpFont* font);

        GpStatus GdipCreateStringFormat(int formatAttributes, LANGID language, GpStringFormat** format);
        GpStatus GdipDeleteStringFormat(GpStringFormat* format);
        GpStatus GdipSetStringFormatAlign(GpStringFormat* format, int align_);
        GpStatus GdipSetStringFormatLineAlign(GpStringFormat* format, int align_);
        GpStatus GdipSetStringFormatTrimming(GpStringFormat* format, int trimming);

        GpStatus GdipDrawString(
            GpGraphics* graphics, const(wchar)* str, int length,
            const GpFont* font, const RectF* layoutRect,
            const GpStringFormat* stringFormat, const GpBrush* brush);

        GpStatus GdipCreateBitmapFromHICON(HICON hicon, GpBitmap** bitmap);
        GpStatus GdipCreateBitmapFromScan0(int width, int height, int stride, int format, ubyte* scan0, GpBitmap** bitmap);
        GpStatus GdipGetImageGraphicsContext(GpImage* image, GpGraphics** graphics);
        GpStatus GdipDisposeImage(GpImage* image);
        GpStatus GdipDrawImageRectI(GpGraphics* graphics, GpImage* image, int x, int y, int width, int height);
    }

    private enum int PixelFormat32bppPARGB = 0x000E_200B;

    struct SHFILEINFOW_
    {
        HICON hIcon;
        int iIcon;
        DWORD dwAttributes;
        wchar[260] szDisplayName;
        wchar[80] szTypeName;
    }

    extern (Windows) @nogc nothrow
    {
        size_t SHGetFileInfoW(const(wchar)* pszPath, DWORD dwAttr, SHFILEINFOW_* psfi, uint cbFileInfo, uint uFlags);
        uint PrivateExtractIconsW(const(wchar)* lpszFile, int nIconIndex, int cxIcon, int cyIcon, HICON* phicon, uint* piconid, uint nIcons, uint flags);
    }

    private enum int SmoothingModeAntiAlias = 4;
    private enum int TextRenderingHintAntiAliasGridFit = 4;
    private enum int InterpolationModeHighQualityBicubic = 7;
    private enum int UnitPixel = 2;
    private enum int FontStyleRegular = 0;
    private enum int FontStyleBold = 1;
    private enum int StringAlignmentNear = 0;
    private enum int StringAlignmentCenter = 1;
    private enum int StringTrimmingEllipsisPath = 5;
    private enum int StringTrimmingEllipsisCharacter = 3;
    private enum uint SHGFI_ICON_ = 0x0000_0100;
    private enum uint WS_EX_LAYERED_ = 0x0008_0000;
    private enum uint WS_EX_TOPMOST_ = 0x0000_0008;
    private enum uint WS_EX_TOOLWINDOW_ = 0x0000_0080;
    private enum uint ULW_ALPHA_ = 0x0000_0002;
    private enum byte AC_SRC_OVER_ = 0x00;
    private enum byte AC_SRC_ALPHA_ = 0x01;
    private enum int MONITOR_DEFAULTTOPRIMARY_ = 1;
    private enum int MONITOR_DEFAULTTONEAREST_ = 2;

    private ARGB argb(ubyte a, ubyte r, ubyte g, ubyte b) @nogc pure nothrow
    {
        return (cast(uint) a << 24) | (cast(uint) r << 16) | (cast(uint) g << 8) | cast(uint) b;
    }

    private GpPath* makeRoundRect(float x, float y, float w, float h, float r) @nogc nothrow
    {
        GpPath* path = null;
        GdipCreatePath(0, &path);
        float d = r * 2f;
        if (d > w) d = w;
        if (d > h) d = h;
        GdipAddPathArc(path, x, y, d, d, 180f, 90f);
        GdipAddPathArc(path, x + w - d, y, d, d, 270f, 90f);
        GdipAddPathArc(path, x + w - d, y + h - d, d, d, 0f, 90f);
        GdipAddPathArc(path, x, y + h - d, d, d, 90f, 90f);
        GdipClosePathFigure(path);
        return path;
    }

    private HICON extractAppIcon(string exePath, int targetSize)
    {
        if (!exePath.length)
            return null;
        auto wPath = toUTF16z(exePath);
        HICON hIcon = null;
        uint iconId = 0;
        auto extracted = PrivateExtractIconsW(wPath, 0, targetSize, targetSize, &hIcon, &iconId, 1, 0);
        if (extracted > 0 && hIcon !is null)
            return hIcon;
        SHFILEINFOW_ sfi;
        if (SHGetFileInfoW(wPath, 0, &sfi, cast(uint) sfi.sizeof, SHGFI_ICON_) != 0 && sfi.hIcon !is null)
            return sfi.hIcon;
        return null;
    }

    // Minimal pure-D PNG encoder for --smoke-render verification.
    private uint crc32(const(ubyte)[] data)
    {
        uint crc = 0xFFFF_FFFF;
        foreach (b; data)
        {
            crc ^= b;
            foreach (_; 0 .. 8)
                crc = (crc & 1) ? ((crc >> 1) ^ 0xEDB8_8320) : (crc >> 1);
        }
        return ~crc;
    }

    private uint adler32(const(ubyte)[] data)
    {
        uint a = 1, b = 0;
        foreach (byte_; data)
        {
            a = (a + byte_) % 65521;
            b = (b + a) % 65521;
        }
        return (b << 16) | a;
    }

    private void putBe32(ref ubyte[] dst, uint v)
    {
        dst ~= cast(ubyte)((v >> 24) & 0xFF);
        dst ~= cast(ubyte)((v >> 16) & 0xFF);
        dst ~= cast(ubyte)((v >> 8) & 0xFF);
        dst ~= cast(ubyte)(v & 0xFF);
    }

    private void putChunk(ref ubyte[] png, const(char)[4] tag, const(ubyte)[] data)
    {
        putBe32(png, cast(uint) data.length);
        ubyte[] buf;
        buf.reserve(4 + data.length);
        foreach (c; tag)
            buf ~= cast(ubyte) c;
        buf ~= data;
        png ~= buf;
        putBe32(png, crc32(buf));
    }

    private ubyte[] encodeBgraToPng(int width, int height, const(ubyte)* bgraPixels)
    {
        size_t stride = cast(size_t) width * 4;
        ubyte[] raw;
        raw.length = (stride + 1) * cast(size_t) height;
        foreach (y; 0 .. height)
        {
            size_t rowOff = cast(size_t) y * (stride + 1);
            raw[rowOff] = 0;
            const(ubyte)* src = bgraPixels + cast(size_t) y * stride;
            foreach (x; 0 .. width)
            {
                size_t si = cast(size_t) x * 4;
                ubyte b = src[si];
                ubyte g = src[si + 1];
                ubyte r = src[si + 2];
                ubyte a = src[si + 3];
                // Unpremultiply onto solid dark base for clean preview viewing.
                raw[rowOff + 1 + si] = r;
                raw[rowOff + 1 + si + 1] = g;
                raw[rowOff + 1 + si + 2] = b;
                raw[rowOff + 1 + si + 3] = a == 0 ? 255 : a;
            }
        }
        ubyte[] zlib;
        zlib ~= 0x78;
        zlib ~= 0x01;
        size_t pos = 0;
        while (pos < raw.length)
        {
            size_t chunkLen = min(cast(size_t) 65535, raw.length - pos);
            bool isFinal = (pos + chunkLen == raw.length);
            zlib ~= isFinal ? cast(ubyte) 1 : cast(ubyte) 0;
            ushort l = cast(ushort) chunkLen;
            ushort nl = cast(ushort)(~l);
            zlib ~= cast(ubyte)(l & 0xFF);
            zlib ~= cast(ubyte)((l >> 8) & 0xFF);
            zlib ~= cast(ubyte)(nl & 0xFF);
            zlib ~= cast(ubyte)((nl >> 8) & 0xFF);
            zlib ~= raw[pos .. pos + chunkLen];
            pos += chunkLen;
        }
        putBe32(zlib, adler32(raw));

        ubyte[] png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
        ubyte[] ihdr;
        putBe32(ihdr, cast(uint) width);
        putBe32(ihdr, cast(uint) height);
        ihdr ~= 8; ihdr ~= 6; ihdr ~= 0; ihdr ~= 0; ihdr ~= 0;
        putChunk(png, "IHDR", ihdr);
        putChunk(png, "IDAT", zlib);
        putChunk(png, "IEND", []);
        return png;
    }

    // ----------------------------------------------------------------- Router State
    struct HitRect
    {
        int x, y, w, h;
        bool contains(int px, int py) const pure @nogc nothrow
        {
            return px >= x && py >= y && px < x + w && py < y + h;
        }
    }

    struct RouterState
    {
        HWND hwnd;
        string entityType = "project";
        string entityId;
        string sourceApp;
        RouterSettings settings;
        RouterApp[] apps;
        HICON[] icons;
        int winX, winY, winW, winH;
        HitRect checkRect;
        HitRect[3] sizeRects;
        FlexTileRect[] tileRects;
        int hoverTile = -1;
        bool hoverCheck = false;
        int hoverSize = -1;
    }

    private __gshared RouterState gState;
    private __gshared immutable int[3] kIconSizes = [56, 72, 96];
    private __gshared immutable string[3] kSizeLabels = ["S", "M", "L"];

    private void computeLayout(ref RouterState st)
    {
        int iconSz = snapIconSize(st.settings.iconSize);
        int tileW = iconSz + 68;
        int tileH = iconSz + 62;
        int gapX = 22;
        int gapY = 22;

        // Vertical centering estimation
        int maxRowW = max(tileW, cast(int)(st.winW * 0.72));
        int maxPerRow = max(1, (maxRowW + gapX) / (tileW + gapX));
        int rows = st.apps.length ? cast(int)((st.apps.length + maxPerRow - 1) / maxPerRow) : 1;
        int gridH = rows * tileH + max(0, rows - 1) * gapY;

        int topBarH = 34;
        int gapTopToTitle = 28;
        int titleH = 44;
        int entityH = 26;
        int gapEntityToGrid = 36;
        int totalH = topBarH + gapTopToTitle + titleH + entityH + gapEntityToGrid + gridH;
        int topY = max(48, (st.winH - totalH) / 2);

        // Centered backgroundless top bar: checkbox + S/M/L size pills
        int checkW = 205;
        int pillsGap = 18;
        int pillW = 34;
        int pillGap = 6;
        int pillsTotalW = pillW * 3 + pillGap * 2;
        int groupW = checkW + pillsGap + pillsTotalW;
        int groupX = (st.winW - groupW) / 2;

        st.checkRect = HitRect(groupX, topY, checkW, topBarH);
        int px = groupX + checkW + pillsGap;
        foreach (i; 0 .. 3)
        {
            st.sizeRects[i] = HitRect(px + i * (pillW + pillGap), topY + 2, pillW, topBarH - 4);
        }

        int gridStartY = topY + topBarH + gapTopToTitle + titleH + entityH + gapEntityToGrid;
        st.tileRects = computeFlexWrapLayout(st.apps.length, tileW, tileH, gapX, gapY, st.winW, gridStartY, 0.72);
    }

    private void drawOverlayBuffer(ref RouterState st, int width, int height, void* bits)
    {
        GpBitmap* surface = null;
        if (GdipCreateBitmapFromScan0(width, height, width * 4, PixelFormat32bppPARGB, cast(ubyte*) bits, &surface) != 0 || surface is null)
            return;
        scope (exit)
            GdipDisposeImage(surface);

        GpGraphics* g = null;
        GdipGetImageGraphicsContext(surface, &g);
        scope (exit)
            GdipDeleteGraphics(g);

        GdipSetSmoothingMode(g, SmoothingModeAntiAlias);
        GdipSetTextRenderingHint(g, TextRenderingHintAntiAliasGridFit);
        GdipSetInterpolationMode(g, InterpolationModeHighQualityBicubic);

        // Full-monitor UAC-like dimmed backdrop (alpha ~79%)
        GdipGraphicsClear(g, argb(202, 8, 13, 18));

        GpFontFamily* fam = null;
        GdipCreateFontFamilyFromName(toUTF16z("Segoe UI"), null, &fam);
        if (fam is null)
            GdipCreateFontFamilyFromName(toUTF16z("Arial"), null, &fam);
        scope (exit)
            if (fam !is null) GdipDeleteFontFamily(fam);

        GpFont* fTitle = null, fSub = null, fCtrl = null, fTile = null, fTileSub = null, fMono = null;
        GdipCreateFont(fam, 30f, FontStyleBold, UnitPixel, &fTitle);
        GdipCreateFont(fam, 14f, FontStyleRegular, UnitPixel, &fSub);
        GdipCreateFont(fam, 14f, FontStyleRegular, UnitPixel, &fCtrl);
        GdipCreateFont(fam, 14f, FontStyleBold, UnitPixel, &fTile);
        GdipCreateFont(fam, 12f, FontStyleRegular, UnitPixel, &fTileSub);
        GdipCreateFont(fam, 22f, FontStyleBold, UnitPixel, &fMono);
        scope (exit)
        {
            if (fTitle) GdipDeleteFont(fTitle);
            if (fSub) GdipDeleteFont(fSub);
            if (fCtrl) GdipDeleteFont(fCtrl);
            if (fTile) GdipDeleteFont(fTile);
            if (fTileSub) GdipDeleteFont(fTileSub);
            if (fMono) GdipDeleteFont(fMono);
        }

        GpStringFormat* fmtCenter = null, fmtLeft = null, fmtPath = null;
        GdipCreateStringFormat(0, 0, &fmtCenter);
        GdipSetStringFormatAlign(fmtCenter, StringAlignmentCenter);
        GdipSetStringFormatLineAlign(fmtCenter, StringAlignmentCenter);
        GdipSetStringFormatTrimming(fmtCenter, StringTrimmingEllipsisCharacter);

        GdipCreateStringFormat(0, 0, &fmtLeft);
        GdipSetStringFormatAlign(fmtLeft, StringAlignmentNear);
        GdipSetStringFormatLineAlign(fmtLeft, StringAlignmentCenter);

        GdipCreateStringFormat(0, 0, &fmtPath);
        GdipSetStringFormatAlign(fmtPath, StringAlignmentCenter);
        GdipSetStringFormatLineAlign(fmtPath, StringAlignmentCenter);
        GdipSetStringFormatTrimming(fmtPath, StringTrimmingEllipsisPath);
        scope (exit)
        {
            if (fmtCenter) GdipDeleteStringFormat(fmtCenter);
            if (fmtLeft) GdipDeleteStringFormat(fmtLeft);
            if (fmtPath) GdipDeleteStringFormat(fmtPath);
        }

        // ---- Top bar (NO background of its own): centered group of checkbox + S/M/L ----
        auto cb = st.checkRect;
        float boxSz = 18f;
        float boxX = cb.x + 2f;
        float boxY = cb.y + (cb.h - boxSz) / 2f;
        auto cbPath = makeRoundRect(boxX, boxY, boxSz, boxSz, 4f);
        GpSolidFill* cbFill = null;
        GdipCreateSolidFill(
            st.settings.showOnPrimary ? argb(255, 20, 184, 166) : (st.hoverCheck ? argb(90, 255, 255, 255) : argb(40, 255, 255, 255)),
            &cbFill);
        GdipFillPath(g, cbFill, cbPath);
        GdipDeleteBrush(cbFill);
        GpPen* cbPen = null;
        GdipCreatePen1(
            st.settings.showOnPrimary ? argb(255, 45, 212, 191) : argb(190, 203, 213, 225),
            1.5f, UnitPixel, &cbPen);
        GdipDrawPath(g, cbPen, cbPath);
        GdipDeletePen(cbPen);
        GdipDeletePath(cbPath);

        if (st.settings.showOnPrimary)
        {
            GpPen* tick = null;
            GdipCreatePen1(argb(255, 6, 22, 26), 2.2f, UnitPixel, &tick);
            GdipDrawLine(g, tick, boxX + 4f, boxY + 9.2f, boxX + 7.5f, boxY + 12.8f);
            GdipDrawLine(g, tick, boxX + 7.5f, boxY + 12.8f, boxX + 14f, boxY + 5.4f);
            GdipDeletePen(tick);
        }

        GpSolidFill* whiteText = null, mutedText = null, faintText = null, darkText = null;
        GdipCreateSolidFill(argb(255, 241, 245, 249), &whiteText);
        GdipCreateSolidFill(argb(210, 148, 163, 184), &mutedText);
        GdipCreateSolidFill(argb(120, 148, 163, 184), &faintText);
        GdipCreateSolidFill(argb(255, 8, 22, 26), &darkText);
        scope (exit)
        {
            GdipDeleteBrush(whiteText);
            GdipDeleteBrush(mutedText);
            GdipDeleteBrush(faintText);
            GdipDeleteBrush(darkText);
        }

        auto lblRect = RectF(boxX + boxSz + 9f, cb.y, cb.w - boxSz - 10f, cb.h);
        GdipDrawString(g, toUTF16z("Show on primary screen"), -1, fCtrl, &lblRect, fmtLeft, whiteText);

        // Size selector pills (S / M / L)
        foreach (i; 0 .. 3)
        {
            auto sr = st.sizeRects[i];
            bool active = (snapIconSize(st.settings.iconSize) == kIconSizes[i]);
            bool hov = (st.hoverSize == i);
            auto pPath = makeRoundRect(sr.x, sr.y, sr.w, sr.h, 7f);
            GpSolidFill* pf = null;
            GdipCreateSolidFill(
                active ? argb(255, 20, 184, 166) : (hov ? argb(90, 255, 255, 255) : argb(32, 255, 255, 255)),
                &pf);
            GdipFillPath(g, pf, pPath);
            GdipDeleteBrush(pf);
            GpPen* pp = null;
            GdipCreatePen1(
                active ? argb(255, 94, 234, 212) : argb(95, 148, 163, 184),
                1f, UnitPixel, &pp);
            GdipDrawPath(g, pp, pPath);
            GdipDeletePen(pp);
            GdipDeletePath(pPath);
            auto tr = RectF(sr.x, sr.y, sr.w, sr.h);
            GdipDrawString(g, toUTF16z(kSizeLabels[i]), -1, fCtrl, &tr, fmtCenter, active ? darkText : whiteText);
        }

        // ---- Title + Entity line ----
        int titleY = cb.y + cb.h + 28;
        auto titleRect = RectF(40f, titleY, st.winW - 80f, 44f);
        GdipDrawString(g, toUTF16z("Choose an app to route your request to."), -1, fTitle, &titleRect, fmtCenter, whiteText);

        string entLabel = st.entityType.length ? (toLower(st.entityType) == "project" ? "Project" : st.entityType) : "Entity";
        string subLine = st.entityId.length ? (entLabel ~ "  ·  " ~ st.entityId) : entLabel;
        auto subRect = RectF(80f, titleY + 44f, st.winW - 160f, 24f);
        GdipDrawString(g, toUTF16z(subLine), -1, fSub, &subRect, fmtPath, mutedText);

        // ---- Flex-wrap centered app tiles ----
        int iconSz = snapIconSize(st.settings.iconSize);
        foreach (i, app; st.apps)
        {
            auto rc = st.tileRects[i];
            bool hov = (!app.isSource && st.hoverTile == cast(int) i);
            auto cardPath = makeRoundRect(rc.x, rc.y, rc.w, rc.h, 16f);

            GpSolidFill* cf = null;
            GdipCreateSolidFill(
                app.isSource ? argb(42, 24, 34, 46)
                    : (hov ? argb(190, 26, 44, 56) : argb(120, 15, 25, 34)),
                &cf);
            GdipFillPath(g, cf, cardPath);
            GdipDeleteBrush(cf);

            GpPen* cp = null;
            GdipCreatePen1(
                app.isSource ? argb(55, 148, 163, 184)
                    : (hov ? argb(235, 45, 212, 191) : argb(85, 148, 163, 184)),
                hov ? 2f : 1f, UnitPixel, &cp);
            GdipDrawPath(g, cp, cardPath);
            GdipDeletePen(cp);
            GdipDeletePath(cardPath);

            int iconX = rc.x + (rc.w - iconSz) / 2;
            int iconY = rc.y + 18;
            bool drewIcon = false;
            if (i < st.icons.length && st.icons[i] !is null)
            {
                GpBitmap* bmp = null;
                if (GdipCreateBitmapFromHICON(st.icons[i], &bmp) == 0 && bmp !is null)
                {
                    // Draw faintly when source app by placing a translucent dark veil after.
                    GdipDrawImageRectI(g, bmp, iconX, iconY, iconSz, iconSz);
                    GdipDisposeImage(bmp);
                    drewIcon = true;
                }
            }
            if (!drewIcon)
            {
                auto fallbackPath = makeRoundRect(iconX, iconY, iconSz, iconSz, 14f);
                GpSolidFill* ff = null;
                GdipCreateSolidFill(app.isSource ? argb(80, 20, 40, 46) : argb(255, 15, 118, 110), &ff);
                GdipFillPath(g, ff, fallbackPath);
                GdipDeleteBrush(ff);
                GdipDeletePath(fallbackPath);
                string init = app.name.length ? app.name[0 .. 1] : "?";
                auto ir = RectF(iconX, iconY, iconSz, iconSz);
                GdipDrawString(g, toUTF16z(init), -1, fMono, &ir, fmtCenter, app.isSource ? faintText : whiteText);
            }

            if (app.isSource)
            {
                auto veil = makeRoundRect(iconX, iconY, iconSz, iconSz, 12f);
                GpSolidFill* vf = null;
                GdipCreateSolidFill(argb(155, 10, 16, 22), &vf);
                GdipFillPath(g, vf, veil);
                GdipDeleteBrush(vf);
                GdipDeletePath(veil);
            }

            auto nameRect = RectF(rc.x + 8f, iconY + iconSz + 6f, rc.w - 16f, 20f);
            GdipDrawString(g, toUTF16z(app.name), -1, fTile, &nameRect, fmtCenter, app.isSource ? faintText : whiteText);

            if (app.isSource)
            {
                auto tagRect = RectF(rc.x + 8f, iconY + iconSz + 24f, rc.w - 16f, 16f);
                GdipDrawString(g, toUTF16z("Current app"), -1, fTileSub, &tagRect, fmtCenter, faintText);
            }
        }

        // Subtle dismiss hint at bottom
        auto hintRect = RectF(40f, st.winH - 44f, st.winW - 80f, 24f);
        GdipDrawString(g, toUTF16z("Press Esc or click outside to cancel"), -1, fTileSub, &hintRect, fmtCenter, faintText);
    }

    private void paintLayered(ref RouterState st)
    {
        if (st.hwnd is null || st.winW <= 0 || st.winH <= 0)
            return;

        HDC screenDC = GetDC(null);
        scope (exit)
            ReleaseDC(null, screenDC);
        HDC memDC = CreateCompatibleDC(screenDC);
        scope (exit)
            DeleteDC(memDC);

        BITMAPINFO bmi;
        bmi.bmiHeader.biSize = BITMAPINFOHEADER.sizeof;
        bmi.bmiHeader.biWidth = st.winW;
        bmi.bmiHeader.biHeight = -st.winH; // top-down
        bmi.bmiHeader.biPlanes = 1;
        bmi.bmiHeader.biBitCount = 32;
        bmi.bmiHeader.biCompression = BI_RGB;

        void* bits = null;
        HBITMAP dib = CreateDIBSection(screenDC, &bmi, DIB_RGB_COLORS, &bits, null, 0);
        if (dib is null || bits is null)
            return;
        scope (exit)
            DeleteObject(dib);

        HGDIOBJ old = SelectObject(memDC, dib);
        scope (exit)
            SelectObject(memDC, old);

        drawOverlayBuffer(st, st.winW, st.winH, bits);

        POINT dstPos = POINT(st.winX, st.winY);
        SIZE winSize = SIZE(st.winW, st.winH);
        POINT srcPos = POINT(0, 0);
        BLENDFUNCTION blend;
        blend.BlendOp = AC_SRC_OVER_;
        blend.BlendFlags = 0;
        blend.SourceConstantAlpha = 255;
        blend.AlphaFormat = AC_SRC_ALPHA_;
        UpdateLayeredWindow(st.hwnd, screenDC, &dstPos, &winSize, memDC, &srcPos, 0, &blend, ULW_ALPHA_);
    }

    private void pickMonitorRect(bool onPrimary, out int x, out int y, out int w, out int h)
    {
        HMONITOR mon;
        if (onPrimary)
            mon = MonitorFromPoint(POINT(0, 0), MONITOR_DEFAULTTOPRIMARY_);
        else
        {
            POINT pt;
            GetCursorPos(&pt);
            mon = MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST_);
        }
        MONITORINFO mi;
        mi.cbSize = MONITORINFO.sizeof;
        if (GetMonitorInfoW(mon, &mi))
        {
            x = mi.rcMonitor.left;
            y = mi.rcMonitor.top;
            w = mi.rcMonitor.right - mi.rcMonitor.left;
            h = mi.rcMonitor.bottom - mi.rcMonitor.top;
            return;
        }
        x = 0;
        y = 0;
        w = GetSystemMetrics(SM_CXSCREEN);
        h = GetSystemMetrics(SM_CYSCREEN);
    }

    private void repositionToTargetMonitor(ref RouterState st)
    {
        pickMonitorRect(st.settings.showOnPrimary, st.winX, st.winY, st.winW, st.winH);
        computeLayout(st);
        if (st.hwnd !is null)
            SetWindowPos(st.hwnd, HWND_TOPMOST, st.winX, st.winY, st.winW, st.winH, SWP_SHOWWINDOW);
    }

    private void reloadIcons(ref RouterState st)
    {
        foreach (ic; st.icons)
            if (ic !is null)
                DestroyIcon(ic);
        st.icons.length = st.apps.length;
        int sz = snapIconSize(st.settings.iconSize);
        foreach (i, app; st.apps)
            st.icons[i] = extractAppIcon(app.exePath, sz);
    }

    private void launchSelectedApp(const RouterApp app, string entityId)
    {
        import std.process : Config, spawnProcess;

        auto argv = buildLaunchCommand(app, entityId);
        if (!argv.length)
            return;
        try
            spawnProcess(argv, null, Config.detached);
        catch (Exception)
        {
        }
    }

    extern (Windows) nothrow LRESULT routerWndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp)
    {
        try
        {
            switch (msg)
            {
            case WM_KEYDOWN:
                if (wp == VK_ESCAPE)
                {
                    PostQuitMessage(0);
                    return 0;
                }
                break;

            case WM_MOUSEMOVE:
                {
                    int mx = cast(short)(lp & 0xFFFF);
                    int my = cast(short)((lp >> 16) & 0xFFFF);
                    int prevTile = gState.hoverTile;
                    bool prevCheck = gState.hoverCheck;
                    int prevSize = gState.hoverSize;

                    gState.hoverCheck = gState.checkRect.contains(mx, my);
                    gState.hoverSize = -1;
                    foreach (i; 0 .. 3)
                        if (gState.sizeRects[i].contains(mx, my))
                            gState.hoverSize = i;

                    gState.hoverTile = -1;
                    foreach (i, rc; gState.tileRects)
                    {
                        if (!gState.apps[i].isSource && mx >= rc.x && my >= rc.y && mx < rc.x + rc.w && my < rc.y + rc.h)
                        {
                            gState.hoverTile = cast(int) i;
                            break;
                        }
                    }

                    bool clickable = gState.hoverCheck || gState.hoverSize >= 0 || gState.hoverTile >= 0;
                    SetCursor(LoadCursorW(null, clickable ? IDC_HAND : IDC_ARROW));
                    if (prevTile != gState.hoverTile || prevCheck != gState.hoverCheck || prevSize != gState.hoverSize)
                        paintLayered(gState);
                    return 0;
                }

            case WM_LBUTTONUP:
                {
                    int mx = cast(short)(lp & 0xFFFF);
                    int my = cast(short)((lp >> 16) & 0xFFFF);

                    if (gState.checkRect.contains(mx, my))
                    {
                        gState.settings.showOnPrimary = !gState.settings.showOnPrimary;
                        saveRouterSettings(gState.settings);
                        repositionToTargetMonitor(gState);
                        paintLayered(gState);
                        return 0;
                    }
                    foreach (i; 0 .. 3)
                    {
                        if (gState.sizeRects[i].contains(mx, my))
                        {
                            gState.settings.iconSize = kIconSizes[i];
                            saveRouterSettings(gState.settings);
                            reloadIcons(gState);
                            computeLayout(gState);
                            paintLayered(gState);
                            return 0;
                        }
                    }
                    foreach (i, rc; gState.tileRects)
                    {
                        if (mx >= rc.x && my >= rc.y && mx < rc.x + rc.w && my < rc.y + rc.h)
                        {
                            if (!gState.apps[i].isSource)
                            {
                                launchSelectedApp(gState.apps[i], gState.entityId);
                                PostQuitMessage(0);
                            }
                            return 0;
                        }
                    }
                    // Click on dimmed backdrop dismisses the overlay.
                    PostQuitMessage(0);
                    return 0;
                }

            case WM_DESTROY:
                PostQuitMessage(0);
                return 0;

            default:
                break;
            }
        }
        catch (Throwable)
        {
        }
        return DefWindowProcW(hwnd, msg, wp, lp);
    }

    int runRouterWindows(string entityType, string entityId, string sourceApp, string smokeRenderPath)
    {
        ULONG_PTR gpToken = 0;
        GdiplusStartupInput input;
        if (GdiplusStartup(&gpToken, &input, null) != 0)
            return 1;
        scope (exit)
            GdiplusShutdown(gpToken);

        gState.entityType = entityType;
        gState.entityId = entityId;
        gState.sourceApp = sourceApp;
        gState.settings = loadRouterSettings();
        gState.apps = discoverRouterApps(entityType, sourceApp);
        reloadIcons(gState);
        scope (exit)
            foreach (ic; gState.icons)
                if (ic !is null) DestroyIcon(ic);

        if (smokeRenderPath.length)
        {
            import std.file : write;

            gState.winX = 0;
            gState.winY = 0;
            gState.winW = 1440;
            gState.winH = 820;
            computeLayout(gState);
            if (gState.apps.length > 1)
                gState.hoverTile = 0;
            HDC screenDC = GetDC(null);
            scope (exit) ReleaseDC(null, screenDC);
            HDC memDC = CreateCompatibleDC(screenDC);
            scope (exit) DeleteDC(memDC);
            BITMAPINFO bmi;
            bmi.bmiHeader.biSize = BITMAPINFOHEADER.sizeof;
            bmi.bmiHeader.biWidth = gState.winW;
            bmi.bmiHeader.biHeight = -gState.winH;
            bmi.bmiHeader.biPlanes = 1;
            bmi.bmiHeader.biBitCount = 32;
            bmi.bmiHeader.biCompression = BI_RGB;
            void* bits = null;
            HBITMAP dib = CreateDIBSection(screenDC, &bmi, DIB_RGB_COLORS, &bits, null, 0);
            if (dib is null || bits is null)
                return 2;
            scope (exit) DeleteObject(dib);
            HGDIOBJ old = SelectObject(memDC, dib);
            scope (exit) SelectObject(memDC, old);
            drawOverlayBuffer(gState, gState.winW, gState.winH, bits);
            auto png = encodeBgraToPng(gState.winW, gState.winH, cast(const(ubyte)*) bits);
            write(smokeRenderPath, png);
            return 0;
        }

        auto clsName = toUTF16z("DevCentrAppRouterWindow");
        WNDCLASSEXW wc;
        wc.cbSize = WNDCLASSEXW.sizeof;
        wc.lpfnWndProc = &routerWndProc;
        wc.hInstance = GetModuleHandleW(null);
        wc.hCursor = LoadCursorW(null, IDC_ARROW);
        wc.lpszClassName = clsName;
        RegisterClassExW(&wc);

        pickMonitorRect(gState.settings.showOnPrimary, gState.winX, gState.winY, gState.winW, gState.winH);
        computeLayout(gState);

        gState.hwnd = CreateWindowExW(
            WS_EX_LAYERED_ | WS_EX_TOPMOST_ | WS_EX_TOOLWINDOW_,
            clsName,
            toUTF16z("DevCentr App Router"),
            WS_POPUP | WS_VISIBLE,
            gState.winX, gState.winY, gState.winW, gState.winH,
            null, null, GetModuleHandleW(null), null);
        if (gState.hwnd is null)
            return 1;

        ShowWindow(gState.hwnd, SW_SHOW);
        SetForegroundWindow(gState.hwnd);
        paintLayered(gState);

        MSG msg;
        while (GetMessageW(&msg, null, 0, 0) > 0)
        {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        return 0;
    }
}

int main(string[] args)
{
    string entityType = "project";
    string entityId = "";
    string sourceApp = "";
    string smokeRender = "";
    for (size_t i = 1; i < args.length; i++)
    {
        auto a = args[i];
        if (a == "--entity" && i + 1 < args.length)
            entityType = args[++i];
        else if (a.startsWith("--entity="))
            entityType = a[9 .. $];
        else if (a == "--id" && i + 1 < args.length)
            entityId = args[++i];
        else if (a.startsWith("--id="))
            entityId = a[5 .. $];
        else if (a == "--source" && i + 1 < args.length)
            sourceApp = args[++i];
        else if (a.startsWith("--source="))
            sourceApp = a[9 .. $];
        else if (a == "--smoke-render" && i + 1 < args.length)
            smokeRender = args[++i];
        else if (a.startsWith("--smoke-render="))
            smokeRender = a[15 .. $];
    }

    version (Windows)
        return runRouterWindows(entityType, entityId, sourceApp, smokeRender);
    else
        return 0;
}
