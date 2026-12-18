/// Shared KDL 2 parsing and AST lookup helpers for DevCentr Vibrato.
module modules.infra.kdl_util;

public import kdl;

import std.conv : to;
import std.file : exists, readText;
import std.string : strip, toLower;

/// Strip optional UTF-8 BOM and parse KDL text.
KdlDocument parseKdlText(string text, KdlVersion ver = KdlVersion.auto_)
{
    if (text.length >= 3 && text[0] == 0xEF && text[1] == 0xBB && text[2] == 0xBF)
        text = text[3 .. $];
    else if (text.length >= 1 && text[0] == '\uFEFF')
        text = text[1 .. $];
    return parseKdl(text, ver);
}

/// Read and parse a KDL file, throwing on I/O or parse errors.
KdlDocument parseKdlFile(string path, KdlVersion ver = KdlVersion.auto_)
{
    return parseKdlText(readText(path), ver);
}

/// Read and parse a KDL file without throwing; returns false if missing or invalid.
bool tryParseKdlFile(string path, out KdlDocument doc, KdlVersion ver = KdlVersion.auto_)
{
    if (!exists(path))
        return false;
    try
    {
        doc = parseKdlFile(path, ver);
        return true;
    }
    catch (Exception)
    {
        return false;
    }
}

/// Convert a scalar KdlValue to its string representation.
string kdlValueStr(const KdlValue v)
{
    final switch (v.kind)
    {
    case KdlValueKind.null_:
        return "";
    case KdlValueKind.bool_:
        return v.asBool ? "true" : "false";
    case KdlValueKind.int_:
        return v.spelling.length ? v.spelling : to!string(v.asInt);
    case KdlValueKind.float_:
        return v.toString();
    case KdlValueKind.string_:
        return v.asString;
    }
}

/// Return pointer to the first direct child node with `name`, or null.
const(KdlNode)* kdlChild(const KdlNode* parent, string name)
{
    if (parent is null)
        return null;
    return parent.child(name);
}

/// Return true when `parent` has a direct child named `name`.
bool kdlHasChild(const KdlNode* parent, string name)
{
    return kdlChild(parent, name) !is null;
}

/// Read the first argument of direct child `name` as a string (falling back to property `name`).
string kdlStr(const KdlNode* parent, string name, string defaultVal = "")
{
    if (parent is null)
        return defaultVal;
    auto c = parent.child(name);
    if (c !is null && c.arguments.length > 0)
        return kdlValueStr(c.arguments[0]);
    auto p = parent.property(name);
    if (p !is null)
        return kdlValueStr(p.value);
    return defaultVal;
}

/// Collect string values across all direct children named `name` (args and single-arg child items).
string[] kdlStrList(const KdlNode* parent, string name)
{
    string[] result;
    if (parent is null)
        return result;
    foreach (ref c; parent.children)
    {
        if (c.name != name)
            continue;
        foreach (ref arg; c.arguments)
            result ~= kdlValueStr(arg);
        foreach (ref gc; c.children)
            if (gc.arguments.length > 0)
                result ~= kdlValueStr(gc.arguments[0]);
    }
    return result;
}

/// Read the first argument of direct child `name` as an integer.
int kdlInt(const KdlNode* parent, string name, int defaultVal = 0)
{
    if (parent is null)
        return defaultVal;
    auto c = parent.child(name);
    if (c is null || c.arguments.length == 0)
        return defaultVal;
    auto arg = c.arguments[0];
    if (arg.kind == KdlValueKind.int_ || arg.kind == KdlValueKind.float_)
        return cast(int) arg.asInt;
    if (arg.kind == KdlValueKind.string_)
    {
        try
            return to!int(arg.asString.strip());
        catch (Exception)
            return defaultVal;
    }
    return defaultVal;
}

/// Read the first argument of direct child `name` as a boolean.
bool kdlBool(const KdlNode* parent, string name, bool defaultVal = false)
{
    if (parent is null)
        return defaultVal;
    auto c = parent.child(name);
    if (c is null || c.arguments.length == 0)
        return defaultVal;
    auto arg = c.arguments[0];
    if (arg.kind == KdlValueKind.bool_)
        return arg.asBool;
    if (arg.kind == KdlValueKind.int_)
        return arg.asInt != 0;
    if (arg.kind == KdlValueKind.string_)
    {
        auto s = arg.asString.strip().toLower();
        if (s == "true" || s == "1")
            return true;
        if (s == "false" || s == "0")
            return false;
    }
    return defaultVal;
}
