/// Minimal PNG decoder for embedded Stack Advisor preview images.
/// Supports 8-bit greyscale, RGB, palette, greyscale+alpha and RGBA, non-interlaced.
module modules.toolchain_advisor.png_decode;

import std.zlib : uncompress;

struct DecodedImage
{
    ubyte[] rgba;
    uint width;
    uint height;
}

private uint be32(const(ubyte)[] b, size_t i) @safe pure nothrow
{
    return (cast(uint) b[i] << 24) | (cast(uint) b[i + 1] << 16) | (cast(uint) b[i + 2] << 8) | b[i + 3];
}

private ubyte paeth(int a, int b, int c) @safe pure nothrow
{
    const p = a + b - c;
    const pa = p > a ? p - a : a - p;
    const pb = p > b ? p - b : b - p;
    const pc = p > c ? p - c : c - p;
    if (pa <= pb && pa <= pc)
        return cast(ubyte) a;
    if (pb <= pc)
        return cast(ubyte) b;
    return cast(ubyte) c;
}

/// Decode a PNG into RGBA8. Returns false on unsupported or malformed input.
bool decodePng(const(ubyte)[] png, out DecodedImage img) @trusted
{
    static immutable ubyte[8] sig = [0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A];
    if (png.length < 8 || png[0 .. 8] != sig[])
        return false;
    uint w, h;
    ubyte depth, ctype, interlace;
    const(ubyte)[] palette;
    const(ubyte)[] trns;
    ubyte[] idat;
    size_t pos = 8;
    while (pos + 8 <= png.length)
    {
        const len = be32(png, pos);
        if (pos + 12 + len > png.length)
            return false;
        const type = cast(char[]) png[pos + 4 .. pos + 8];
        auto data = png[pos + 8 .. pos + 8 + len];
        if (type == "IHDR")
        {
            if (len < 13)
                return false;
            w = be32(data, 0);
            h = be32(data, 4);
            depth = data[8];
            ctype = data[9];
            interlace = data[12];
        }
        else if (type == "PLTE")
            palette = data;
        else if (type == "tRNS")
            trns = data;
        else if (type == "IDAT")
            idat ~= data;
        else if (type == "IEND")
            break;
        pos += 12 + len;
    }
    if (w == 0 || h == 0 || depth != 8 || interlace != 0 || idat.length == 0)
        return false;
    int channels;
    switch (ctype)
    {
    case 0: channels = 1; break;
    case 2: channels = 3; break;
    case 3: channels = 1; break;
    case 4: channels = 2; break;
    case 6: channels = 4; break;
    default: return false;
    }
    ubyte[] raw;
    try
        raw = cast(ubyte[]) uncompress(idat);
    catch (Exception)
        return false;
    const stride = cast(size_t) w * channels;
    if (raw.length < cast(size_t) h * (stride + 1))
        return false;
    auto px = new ubyte[cast(size_t) h * stride];
    foreach (y; 0 .. h)
    {
        const srcOff = cast(size_t) y * (stride + 1);
        const filter = raw[srcOff];
        const dstOff = cast(size_t) y * stride;
        foreach (x; 0 .. stride)
        {
            const int v = raw[srcOff + 1 + x];
            const int a = x >= channels ? px[dstOff + x - channels] : 0;
            const int b = y > 0 ? px[dstOff - stride + x] : 0;
            const int c = (y > 0 && x >= channels) ? px[dstOff - stride + x - channels] : 0;
            int r;
            switch (filter)
            {
            case 0: r = v; break;
            case 1: r = v + a; break;
            case 2: r = v + b; break;
            case 3: r = v + (a + b) / 2; break;
            case 4: r = v + paeth(a, b, c); break;
            default: return false;
            }
            px[dstOff + x] = cast(ubyte)(r & 0xFF);
        }
    }
    img.width = w;
    img.height = h;
    img.rgba = new ubyte[cast(size_t) w * h * 4];
    foreach (i; 0 .. cast(size_t) w * h)
    {
        ubyte r, g, b, a = 255;
        const s = i * channels;
        switch (ctype)
        {
        case 0: r = g = b = px[s]; break;
        case 2: r = px[s]; g = px[s + 1]; b = px[s + 2]; break;
        case 3:
            const idx = px[s];
            if (cast(size_t) idx * 3 + 2 < palette.length)
            {
                r = palette[idx * 3];
                g = palette[idx * 3 + 1];
                b = palette[idx * 3 + 2];
            }
            if (idx < trns.length)
                a = trns[idx];
            break;
        case 4: r = g = b = px[s]; a = px[s + 1]; break;
        case 6: r = px[s]; g = px[s + 1]; b = px[s + 2]; a = px[s + 3]; break;
        default: break;
        }
        img.rgba[i * 4] = r;
        img.rgba[i * 4 + 1] = g;
        img.rgba[i * 4 + 2] = b;
        img.rgba[i * 4 + 3] = a;
    }
    return true;
}
