module modules.infra.logging;

import std.file : mkdirRecurse;
import std.logger : FileLogger, LogLevel, sharedLog, globalLogLevel, info, warning, error;
import std.path : buildPath;

// __gshared: background workers (cache sync, probes) log too; plain module
// variables are thread-local in D and would silently drop their messages.
private __gshared bool _initialized;
private __gshared string _logPath;

void initDevCenterLogging(string dataRoot)
{
    if (_initialized)
        return;
    auto logsDir = buildPath(dataRoot, "logs");
    mkdirRecurse(logsDir);
    _logPath = buildPath(logsDir, "dev-center.log");
    sharedLog = new shared FileLogger(_logPath);
    globalLogLevel = LogLevel.trace;
    _initialized = true;
    info("DevCentr Home logging initialized: ", _logPath);
}

string currentLogPath() nothrow @trusted
{
    return _logPath;
}

void logInfo(string message) nothrow @trusted
{
    if (!_initialized)
        return;
    try
        info(message);
    catch (Exception)
    {
    }
}

void logWarning(string message) nothrow @trusted
{
    if (!_initialized)
        return;
    try
        warning(message);
    catch (Exception)
    {
    }
}

void logError(string message) nothrow @trusted
{
    if (!_initialized)
        return;
    try
        error(message);
    catch (Exception)
    {
    }
}
