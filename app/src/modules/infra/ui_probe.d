/// Multi-transport Protobuf UI test probe for DevCentr Vibrato (`protorpc.probe.v1`).
module modules.infra.ui_probe;

import core.sync.condition : Condition;
import core.sync.mutex : Mutex;
import core.time : seconds;
import dew.inspect : auditLayout, LayoutIssue;
import dui;
import protorpc;
public import protorpc.probe : uiRemoteControlEnabled, uiTestProbeEnabled;
import protorpc.probe;
import std.conv : to;
import std.string : strip, toLower;
import ui.context : uiHost;

/// Bindable probe adapter for `DevCenterApp` with compile-time `@probeAnchor` contract checks.
struct VibratoProbeBridge
{
    @probeAnchor("nav.home") static immutable string anchorNavHome = "nav.home";
    @probeAnchor("nav.browse") static immutable string anchorNavBrowse = "nav.browse";
    @probeAnchor("nav.infra") static immutable string anchorNavInfra = "nav.infra";
    @probeAnchor("nav.tools") static immutable string anchorNavTools = "nav.tools";
    @probeAnchor("nav.tasks") static immutable string anchorNavTasks = "nav.tasks";
    @probeAnchor("nav.helpers") static immutable string anchorNavHelpers = "nav.helpers";
    @probeAnchor("nav.rules") static immutable string anchorNavRules = "nav.rules";
    @probeAnchor("nav.fonts") static immutable string anchorNavFonts = "nav.fonts";
    @probeAnchor("nav.storage") static immutable string anchorNavStorage = "nav.storage";
    @probeAnchor("settings.window") static immutable string anchorSettingsWindow = "settings.window";

    DuiApp* app;
    string appTitle = "DevCentr Home";
    string appVersion = "";
    string delegate() @safe getThemeMode;
    void delegate(bool dark) @trusted setDarkMode;
    bool delegate(string target) @trusted onNavigate;
    void delegate() @trusted renderFrame;
    bool marshalToUiThread;
    ulong frameSeq;

    private bool runOnUiThread(void delegate() @trusted fn) @trusted
    {
        if (!marshalToUiThread)
        {
            fn();
            return true;
        }
        auto host = uiHost();
        if (host is null)
        {
            fn();
            return true;
        }
        auto mtx = new Mutex();
        auto cond = new Condition(mtx);
        bool done;
        host.post(() @trusted {
            try
                fn();
            catch (Throwable)
            {
            }
            synchronized (mtx)
            {
                done = true;
                cond.notifyAll();
            }
        });
        synchronized (mtx)
        {
            if (!done)
                cond.wait(5.seconds);
            return done;
        }
    }

    private static UiNodeSnapshot snapshotNode(ref NodeStore store, NodeId id, NodeId focused) @safe
    {
        UiNodeSnapshot outNode;
        if (!id.valid || id.index >= store.length)
            return outNode;

        ref Node n = store[id];
        outNode.id = id.index;
        outNode.kind = to!string(n.kind);
        outNode.anchorId = n.anchorId.length ? n.anchorId.idup : (n.focusKey.length ? n.focusKey.idup : "");
        outNode.text = n.text.length ? n.text.idup : "";
        outNode.rect = UiRect(n.x, n.y, n.w, n.h);
        outNode.visible = (n.w > 0 && n.h > 0);
        outNode.focused = (id == focused);
        outNode.checked = n.checked;

        for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
            outNode.children ~= snapshotNode(store, c, focused);
        return outNode;
    }

    private static UiLayoutIssueMsg[] snapshotIssues(const(LayoutIssue)[] issues) @safe
    {
        UiLayoutIssueMsg[] res;
        res.reserve(issues.length);
        foreach (ref iss; issues)
        {
            UiLayoutIssueMsg m;
            m.kind = to!string(iss.kind);
            m.nodeId = iss.node.index;
            m.nodeKind = to!string(iss.nodeKind);
            m.text = iss.text;
            m.rect = UiRect(iss.x, iss.y, iss.w, iss.h);
            m.overflowPx = iss.overflowPx;
            m.detail = iss.detail;
            res ~= m;
        }
        return res;
    }

    private static NodeId findAnchor(ref NodeStore store, NodeId root, string target) @safe
    {
        if (!target.length || !root.valid || root.index >= store.length)
            return NodeId.init;

        NodeId walkExact(NodeId id) @safe
        {
            if (!id.valid || id.index >= store.length)
                return NodeId.init;
            ref Node n = store[id];
            if (n.anchorId == target)
                return id;
            for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
            {
                auto found = walkExact(c);
                if (found.valid)
                    return found;
            }
            return NodeId.init;
        }

        auto exact = walkExact(root);
        if (exact.valid)
            return exact;

        NodeId walkFocusKey(NodeId id) @safe
        {
            if (!id.valid || id.index >= store.length)
                return NodeId.init;
            ref Node n = store[id];
            if (n.focusKey == target)
                return id;
            for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
            {
                auto found = walkFocusKey(c);
                if (found.valid)
                    return found;
            }
            return NodeId.init;
        }

        return walkFocusKey(root);
    }

    private static KeyEvent decodeKey(const UiCommand cmd) @safe pure nothrow
    {
        KeyEvent ev;
        ev.key = cmd.text;
        ev.phase = KeyPhase.Down;
        ev.shift = (cmd.modifiers & 1u) != 0;
        ev.ctrl = (cmd.modifiers & 2u) != 0;
        ev.alt = (cmd.modifiers & 4u) != 0;
        ev.meta = (cmd.modifiers & 8u) != 0;
        return ev;
    }

    UiSnapshot probeSnapshot() @safe
    {
        UiSnapshot snap;
        if (app is null)
            return snap;

        runOnUiThread(() @trusted {
            snap.appTitle = appTitle;
            snap.appVersion = appVersion;
            snap.themeMode = getThemeMode !is null
                ? getThemeMode()
                : (app.theme.mode == ThemeMode.dark ? "dark" : "light");
            snap.viewportW = app.dew.width;
            snap.viewportH = app.dew.height;
            snap.contentScale = app.dew.effectiveScale.x;
            snap.frameSeq = frameSeq;
            snap.root = snapshotNode(app.dew.ui.store, app.dew.root, app.dew.focused);
            auto issues = auditLayout(app.dew.ui.store, app.dew.root, app.dew.list);
            app.lastAuditIssues = issues;
            snap.issues = snapshotIssues(issues);
        });
        return snap;
    }

    private void stepFrame() @trusted
    {
        if (renderFrame !is null)
            renderFrame();
        else if (app !is null)
            app.frame(0);
    }

    UiCommandResult probeDispatch(const UiCommand cmd) @safe
    {
        UiCommandResult res;
        if (app is null)
            return UiCommandResult(false, "No DuiApp attached", frameSeq);

        const completed = runOnUiThread(() @trusted {
            final switch (cmd.kind)
            {
            case UiCommandKind.clickAnchor:
                auto id = findAnchor(app.dew.ui.store, app.dew.root, cmd.anchorId);
                if (!id.valid)
                {
                    res = UiCommandResult(false, "Anchor not found: " ~ cmd.anchorId, frameSeq);
                    return;
                }
                const n = app.dew.ui.store[id];
                const cx = n.x + n.w * 0.5f;
                const cy = n.y + n.h * 0.5f;
                app.pointer(mouseDown(cx, cy));
                app.pointer(mouseUp(cx, cy));
                stepFrame();
                frameSeq++;
                res = UiCommandResult(true, "clicked " ~ cmd.anchorId, frameSeq);
                return;

            case UiCommandKind.clickPoint:
                app.pointer(mouseDown(cmd.x, cmd.y));
                app.pointer(mouseUp(cmd.x, cmd.y));
                stepFrame();
                frameSeq++;
                res = UiCommandResult(true, "clicked point", frameSeq);
                return;

            case UiCommandKind.typeText:
                if (cmd.anchorId.length)
                {
                    auto id = findAnchor(app.dew.ui.store, app.dew.root, cmd.anchorId);
                    if (!id.valid)
                    {
                        res = UiCommandResult(false, "Anchor not found: " ~ cmd.anchorId, frameSeq);
                        return;
                    }
                    const n = app.dew.ui.store[id];
                    const cx = n.x + n.w * 0.5f;
                    const cy = n.y + n.h * 0.5f;
                    app.pointer(mouseDown(cx, cy));
                    app.pointer(mouseUp(cx, cy));
                    app.dew.focus(id);
                }
                app.textInput(textInput(cmd.text));
                stepFrame();
                frameSeq++;
                res = UiCommandResult(true, "typed text", frameSeq);
                return;

            case UiCommandKind.pressKey:
                app.key(decodeKey(cmd));
                stepFrame();
                frameSeq++;
                res = UiCommandResult(true, "pressed key " ~ cmd.text, frameSeq);
                return;

            case UiCommandKind.navigate:
                if (onNavigate is null)
                {
                    res = UiCommandResult(false, "No navigate handler bound", frameSeq);
                    return;
                }
                const ok = onNavigate(cmd.text);
                if (ok)
                {
                    stepFrame();
                    frameSeq++;
                }
                res = UiCommandResult(ok, ok ? ("navigated to " ~ cmd.text) : ("unknown page: " ~ cmd.text), frameSeq);
                return;

            case UiCommandKind.setTheme:
                const mode = cmd.text.toLower.strip;
                if (mode != "dark" && mode != "light")
                {
                    res = UiCommandResult(false, "Unknown theme mode: " ~ cmd.text, frameSeq);
                    return;
                }
                if (setDarkMode !is null)
                    setDarkMode(mode == "dark");
                else
                {
                    app.theme.reset(mode == "dark" ? ThemeMode.dark : ThemeMode.light);
                    app.requestRebuild();
                }
                stepFrame();
                frameSeq++;
                res = UiCommandResult(true, "theme set to " ~ mode, frameSeq);
                return;

            case UiCommandKind.setViewport:
                if (cmd.x <= 0 || cmd.y <= 0)
                {
                    res = UiCommandResult(false, "Viewport dimensions must be positive", frameSeq);
                    return;
                }
                app.resize(cmd.x, cmd.y);
                stepFrame();
                frameSeq++;
                res = UiCommandResult(true, "viewport resized", frameSeq);
                return;

            case UiCommandKind.setInspector:
                const v = cmd.text.toLower.strip;
                app.inspectorEnabled = (v == "on" || v == "true" || v == "1");
                stepFrame();
                frameSeq++;
                res = UiCommandResult(true, app.inspectorEnabled ? "inspector enabled" : "inspector disabled", frameSeq);
                return;

            case UiCommandKind.requestFrame:
                stepFrame();
                frameSeq++;
                res = UiCommandResult(true, "frame rendered", frameSeq);
                return;

            case UiCommandKind.unspecified:
                res = UiCommandResult(false, "Unspecified UiCommandKind", frameSeq);
                return;
            }
        });

        if (!completed)
            return UiCommandResult(false, "Timed out waiting for UI thread", frameSeq);
        return res;
    }

    UiProbeService makeService() @safe
    {
        return new UiProbeService(appTitle, appVersion, &probeSnapshot, &probeDispatch);
    }

    mixin AssertTestableUi!VibratoProbeBridge;
}

/// Manages a live `UiProbeService` listener on `mem://`, OS local IPC, or TCP/gRPC.
class VibratoProbeHost
{
    private RpcDispatcher dispatcher;
    private string memName;
    private string activeEndpoint;
    private bool started;

    static if (uiRemoteControlEnabled)
    {
        import protorpc.grpc : GrpcTcpServer;

        private TcpRpcServer tcpServer;
        private GrpcTcpServer grpcServer;
        version (Windows)
            private PipeServer pipeServer;
        version (Posix)
            private UnixServer unixServer;
    }

    this(UiProbeService service) @safe
    {
        dispatcher = new RpcDispatcher();
        service.bind(dispatcher);
    }

    string start(string rawUri) @trusted
    {
        stop();
        const uri = parseEndpointUri(rawUri);
        if (!uri.valid)
            throw new Exception("Invalid DevCentr Home probe URI: " ~ rawUri);

        if (uri.kind == TransportKind.mem)
        {
            memName = uri.target;
            registerMemEndpoint(memName, dispatcher);
            activeEndpoint = "mem://" ~ memName;
            started = true;
            return activeEndpoint;
        }

        static if (!uiRemoteControlEnabled)
        {
            throw new Exception("Remote/IPC probe transport disabled by DewNoRemote/ProtorpcNoNetwork: " ~ rawUri);
        }
        else
        {
            final switch (uri.kind)
            {
            case TransportKind.mem:
                assert(false);

            case TransportKind.namedPipe:
                version (Windows)
                {
                    pipeServer = new PipeServer(uri.target, dispatcher);
                    pipeServer.startBackground();
                    activeEndpoint = "pipe://" ~ uri.target;
                    started = true;
                    return activeEndpoint;
                }
                else
                    throw new Exception("pipe:// is only supported on Windows");

            case TransportKind.unixSocket:
                version (Posix)
                {
                    unixServer = new UnixServer(uri.target, dispatcher);
                    unixServer.startBackground();
                    activeEndpoint = "unix://" ~ uri.target;
                    started = true;
                    return activeEndpoint;
                }
                else
                    throw new Exception("unix:// is only supported on POSIX systems");

            case TransportKind.tcp:
                tcpServer = new TcpRpcServer(uri.target, uri.port, dispatcher);
                tcpServer.startBackground();
                activeEndpoint = "tcp://" ~ uri.target ~ ":" ~ to!string(tcpServer.boundPort);
                started = true;
                return activeEndpoint;

            case TransportKind.grpc:
                grpcServer = new GrpcTcpServer(uri.target, uri.port, dispatcher);
                grpcServer.startBackground();
                activeEndpoint = "grpc://" ~ uri.target ~ ":" ~ to!string(grpcServer.boundPort);
                started = true;
                return activeEndpoint;

            case TransportKind.auto_:
                version (Windows)
                {
                    pipeServer = new PipeServer(uri.target, dispatcher);
                    pipeServer.startBackground();
                    activeEndpoint = "pipe://" ~ uri.target;
                }
                else version (Posix)
                {
                    unixServer = new UnixServer(uri.target, dispatcher);
                    unixServer.startBackground();
                    activeEndpoint = "unix://" ~ uri.target;
                }
                else
                {
                    memName = uri.target;
                    registerMemEndpoint(memName, dispatcher);
                    activeEndpoint = "mem://" ~ memName;
                }
                started = true;
                return activeEndpoint;
            }
        }
    }

    string boundEndpoint() const @safe pure nothrow
    {
        return activeEndpoint;
    }

    void stop() @trusted
    {
        if (!started)
            return;
        if (memName.length)
        {
            unregisterMemEndpoint(memName);
            memName = "";
        }
        static if (uiRemoteControlEnabled)
        {
            if (tcpServer !is null)
            {
                tcpServer.stop();
                tcpServer = null;
            }
            if (grpcServer !is null)
            {
                grpcServer.stop();
                grpcServer = null;
            }
            version (Windows)
            {
                if (pipeServer !is null)
                {
                    pipeServer.stop();
                    pipeServer = null;
                }
            }
            version (Posix)
            {
                if (unixServer !is null)
                {
                    unixServer.stop();
                    unixServer = null;
                }
            }
        }
        activeEndpoint = "";
        started = false;
    }
}
