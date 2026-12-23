/// Scripting & Raster Resampling Performance Lab (Julia + D-lang + dew:resample).
module modules.scripting.lab;

import core.time : MonoTime;
import std.algorithm : max;
import std.conv : to;
import std.format : format;
import std.string : strip;
import dew;
import dew.resample;
import dui;
import dui.display.placeholder;
import script_runtime;
import ui.context;
import ui.kit;

private enum string defaultJuliaSample =
    "# Julia script executed non-blockingly via script-runtime-d:julia\n"
    ~ "nums = [1, 2, 3, 4, 5, 6]\n"
    ~ "println(\"Sum=\", sum(nums), \" Mean=\", sum(nums) / length(nums))\n"
    ~ "println(\"Lanczos3 kernel window=3 support verified\")";

private enum string defaultDScriptSample = q{
import std.stdio;
import std.algorithm : sum;

void main()
{
    auto vals = [10, 20, 30, 40];
    writeln("D script total=", vals.sum);
}
}.strip;

struct EngineProbeStatus
{
    bool available;
    string binaryPath;
}

class ScriptingLabPanel
{
    ScriptHostRegistry registry;
    size_t engineIndex = 0; // 0 = Julia, 1 = D script
    State!string code = State!string(defaultJuliaSample);
    bool probing;
    bool probed;
    EngineProbeStatus[ScriptLanguage] probes;

    bool running;
    string runOutput = "Ready. Pick Julia or D Script and click Run Script.";
    string runMeta;

    bool calibrating;
    bool calibrated;
    string kdlPreview;
    ResampleAlgo selectedAlgo = ResampleAlgo.lanczos3;

    this()
    {
        registry = new ScriptHostRegistry();
        registry.register(new JuliaScriptEngine());
        registry.register(new DScriptEngine());
        probeRuntimesAsync();
        kdlPreview = gResampleProfiler.exportKdl();
    }

    void probeRuntimesAsync() @trusted
    {
        if (probing)
            return;
        probing = true;
        EngineProbeStatus[ScriptLanguage] found;
        auto reg = registry;
        runAsync("script-runtime-probe", () {
            foreach (lang; [ScriptLanguage.julia, ScriptLanguage.dscript])
            {
                auto eng = reg.get(lang);
                if (eng !is null)
                {
                    const avail = eng.isAvailable();
                    found[lang] = EngineProbeStatus(avail, avail ? eng.executablePath() : "");
                }
            }
        }, (string _) {
            probes = found;
            probing = false;
            probed = true;
            uiRebuild();
        });
    }

    void switchEngine(size_t idx) @trusted
    {
        if (idx == engineIndex)
            return;
        engineIndex = idx;
        if (idx == 0 && (code.value.strip == defaultDScriptSample || !code.value.strip.length))
            code = defaultJuliaSample;
        else if (idx == 1 && (code.value.strip == defaultJuliaSample || !code.value.strip.length))
            code = defaultDScriptSample;
        uiRebuild();
    }

    void executeAsync() @trusted
    {
        if (running)
            return;
        running = true;
        runOutput = "Running on background thread…";
        runMeta = "";
        uiRebuild();

        const lang = engineIndex == 0 ? ScriptLanguage.julia : ScriptLanguage.dscript;
        const langLabel = engineIndex == 0 ? "julia" : "dscript";
        const src = code.value;
        auto reg = registry;
        ScriptResult res;
        runAsync("script-runtime-exec", () {
            ScriptRequest req;
            req.language = lang;
            req.code = src;
            req.timeoutMs = 15_000;
            res = reg.execute(req);
        }, (string err) {
            running = false;
            if (err.length)
            {
                runOutput = "Host error: " ~ err;
                runMeta = "Failed";
            }
            else
            {
                string combined = res.stdoutText;
                if (res.stderrText.length)
                {
                    if (combined.length)
                        combined ~= "\n--- stderr ---\n";
                    combined ~= res.stderrText;
                }
                if (res.errorMessage.length)
                {
                    if (combined.length)
                        combined ~= "\n";
                    combined ~= res.errorMessage;
                }
                runOutput = combined.length ? combined : "(no output)";
                runMeta = format("%s · exit %d · %.1f ms%s", langLabel, res.exitCode,
                    res.elapsedMs, res.cacheHit ? " (cached)" : "");
            }
            uiRebuild();
        });
    }

    void calibrateResampleAsync() @trusted
    {
        if (calibrating)
            return;
        calibrating = true;
        uiRebuild();
        string kdl;
        runAsync("dew-resample-calibrate", () {
            gResampleProfiler.calibrate();
            kdl = gResampleProfiler.exportKdl();
        }, (string _) {
            kdlPreview = kdl;
            calibrating = false;
            calibrated = true;
            uiRebuild();
        });
    }

    Widget build() @trusted
    {
        const w = contentWidth() - 48f;
        const activeLang = engineIndex == 0 ? ScriptLanguage.julia : ScriptLanguage.dscript;
        auto activeProbe = probes.get(activeLang, EngineProbeStatus.init);
        const installHint = activeLang == ScriptLanguage.julia
            ? "Install Julia (`winget install Julialang.Julia`) and ensure `julia` is on PATH."
            : "Install LDC (`ldc2`) or DMD and ensure it is on PATH.";

        Widget statusCard = AsyncStatusSlot(
            "Composable Scripting Runtimes (script-runtime-d)",
            probed,
            Row(
                Badge(activeProbe.available ? "Ready" : "Not installed",
                    activeProbe.available ? BadgeVariant.accent : BadgeVariant.outline),
                activeProbe.binaryPath.length
                    ? Muted(activeProbe.binaryPath, max(160f, w - 260f))
                    : Muted(installHint, max(160f, w - 260f)),
                Spacer(),
                Btn("Re-probe", () @trusted { probeRuntimesAsync(); uiRebuild(); }, ButtonVariant.secondary, probing)
            ),
            "Probing local Julia and LDC/D scripting toolchains…"
        );

        auto scriptCard = Card(
            Label("Execute Julia or D Script", LabelStyle.headline),
            Chips(["Julia (script-runtime-d:julia)", "D-lang (script-runtime-d:dscript)"],
                engineIndex, (size_t i) @trusted { switchEngine(i); }),
            MultiField(&code, 180f, "Write script source…"),
            WideRow(
                PrimaryBtn(running ? "Running…" : "Run Script", () @trusted { executeAsync(); }, running),
                Btn("Reset Sample", () @trusted {
                    code = engineIndex == 0 ? defaultJuliaSample : defaultDScriptSample;
                    uiRebuild();
                }),
                Spacer(),
                runMeta.length ? Badge(runMeta, BadgeVariant.secondary) : Spacer().width(0)
            ),
            CodeBlock(runOutput, 24)
        );

        static immutable ResampleAlgo[8] algos = [
            ResampleAlgo.nearest, ResampleAlgo.boxArea, ResampleAlgo.bilinear, ResampleAlgo.hermite,
            ResampleAlgo.mitchellNetravali, ResampleAlgo.catmullRom, ResampleAlgo.lanczos2, ResampleAlgo.lanczos3,
        ];
        static immutable string[8] algoNames = [
            "Nearest", "Box Area", "Bilinear", "Hermite",
            "Mitchell", "Catmull-Rom", "Lanczos2", "Lanczos3",
        ];
        size_t selAlgoIdx = 7;
        foreach (i, a; algos)
            if (a == selectedAlgo)
                selAlgoIdx = i;

        const profIdx = cast(size_t) selectedAlgo < gResampleProfiler.profiles.length ? cast(size_t) selectedAlgo : 0;
        const formula = gResampleProfiler.profiles[profIdx];
        const est4kMs = formula.estimateMs(1920, 1080, 960, 540);
        auto resampleCard = Card(
            WideRow(
                Label("Raster Resampling Profiler (dew:resample)", LabelStyle.headline),
                Spacer(),
                Badge((calibrated || gResampleProfiler.calibrated) ? "Calibrated" : "Analytical baseline",
                    (calibrated || gResampleProfiler.calibrated) ? BadgeVariant.accent : BadgeVariant.outline),
                PrimaryBtn(calibrating ? "Benchmarking…" : "Calibrate Machine Profile",
                    () @trusted { calibrateResampleAsync(); }, calibrating)
            ),
            Muted("8 downsamplers & 7 upsamplers with stored throughput formulae and adaptive hardware/size thresholds.", w),
            Chips(cast(const(char)[][]) algoNames, selAlgoIdx, (size_t i) @trusted {
                if (i < algos.length)
                    selectedAlgo = algos[i];
                uiRebuild();
            }),
            Para(format("Formula [%s]: overhead=%.3f ms | ns/op=%.2f | radius=%.1fx%.1f | quality=%.0f | 1080p->540p=%.2f ms | %s",
                formula.name, formula.baseOverheadMs, formula.nsPerOp, formula.radiusX, formula.radiusY,
                formula.qualityScore, est4kMs,
                (calibrated || gResampleProfiler.calibrated) ? "Calibrated on this host" : "Analytical baseline"),
                LabelStyle.body, w),
            Label("Exported Adaptive Performance Profile (KDL)", LabelStyle.caption),
            CodeBlock(kdlPreview.length ? kdlPreview : gResampleProfiler.exportKdl(), 18)
        );

        return Col(
            PageHeader("Scripting & Raster Resampling Lab",
                "Composable script-runtime-d layers (Julia & cached D scripts) alongside adaptive dew:resample performance profiling."),
            statusCard,
            scriptCard,
            resampleCard
        ).spacing(12);
    }
}
