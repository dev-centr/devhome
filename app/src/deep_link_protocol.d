/// Registers the devcentr:// (and vibrato:// alias) URL protocol for the current
/// user so other apps, such as the standalone Pathman GUI's "Manage in DevCentr"
/// button, can deep-link into DevCentr. DevCentr already parses
/// devcentr://helpers[/<helper-id>] from its command line and forwards it to a
/// running instance; this only makes Windows deliver the URI as "%1".
///
/// Writes HKCU\Software\Classes only, never HKLM, and only when the recorded
/// command differs from this executable, so portable copies do not fight.
module deep_link_protocol;

version (Windows):

import core.sys.windows.windows;
import std.utf : toUTF16z, toUTF8;

private bool writeRegSz(string subkey, string valueName, string data) @trusted
{
    HKEY key;
    if (RegCreateKeyExW(HKEY_CURRENT_USER, toUTF16z(subkey), 0, null, 0, KEY_SET_VALUE, null, &key, null) != ERROR_SUCCESS)
        return false;
    scope (exit) RegCloseKey(key);
    auto w = toUTF16z(data);
    size_t n = 0;
    while (w[n] != 0) n++;
    auto bytes = cast(const(BYTE)*) w;
    return RegSetValueExW(key, valueName.length ? toUTF16z(valueName) : null, 0, REG_SZ,
        bytes, cast(DWORD)((n + 1) * wchar.sizeof)) == ERROR_SUCCESS;
}

private string readRegSz(string subkey) @trusted
{
    wchar[1024] buf;
    DWORD size = buf.sizeof;
    DWORD type;
    if (RegGetValueW(HKEY_CURRENT_USER, toUTF16z(subkey), null, RRF_RT_REG_SZ, &type, buf.ptr, &size) != ERROR_SUCCESS)
        return "";
    size_t n = size / wchar.sizeof;
    if (n > 0 && buf[n - 1] == 0) n--;
    return toUTF8(buf[0 .. n]);
}

private void registerScheme(string scheme, string exePath) @trusted
{
    const command = "\"" ~ exePath ~ "\" \"%1\"";
    auto cmdKey = "Software\\Classes\\" ~ scheme ~ "\\shell\\open\\command";
    if (readRegSz(cmdKey) == command)
        return;
    writeRegSz("Software\\Classes\\" ~ scheme, "", "URL:DevCentr Protocol");
    writeRegSz("Software\\Classes\\" ~ scheme, "URL Protocol", "");
    writeRegSz(cmdKey, "", command);
}

/// Ensure devcentr:// and vibrato:// open this DevCentr executable. Best-effort.
void ensureDeepLinkProtocolRegistered() @trusted nothrow
{
    try
    {
        import std.file : thisExePath;
        auto exe = thisExePath();
        if (!exe.length) return;
        registerScheme("devcentr", exe);
        registerScheme("vibrato", exe);
    }
    catch (Throwable) {}
}
