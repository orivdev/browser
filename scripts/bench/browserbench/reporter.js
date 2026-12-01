// Cross-browser benchmark reporter. Injected into each suite's index.html.
// Starts the suite once per server-issued token and POSTs the result back.
(() => {
    const params = new URLSearchParams(location.search);
    const token = params.get("harnessToken");
    if (!token || window.top !== window)
        return;
    // Claim synchronously, before the suite's own scripts load. A restored or
    // duplicate tab is sent to a blank page so it adds no background work.
    const claimRequest = new XMLHttpRequest();
    claimRequest.open("GET", `/harness/claim?token=${encodeURIComponent(token)}`, false);
    try { claimRequest.send(); } catch (_) {}
    if (claimRequest.status !== 200) {
        window.stop();
        location.replace("about:blank");
        return;
    }
    const startDelayMs = 8000; // let browser startup work settle
    let hiddenEvents = 0;
    let detectedFrameRate = null;
    document.addEventListener("visibilitychange", () => { if (document.hidden) hiddenEvents++; });

    function env() {
        return {
            userAgent: navigator.userAgent,
            innerWidth, innerHeight, outerWidth, outerHeight, screenX, screenY, devicePixelRatio,
            screen: [screen.width, screen.height],
            hiddenEvents,
            visibility: document.visibilityState,
        };
    }
    function post(path, body) {
        return fetch(path, {method: "POST", headers: {"Content-Type": "application/json"},
            body: JSON.stringify({token, ...body, env: env()})});
    }
    const fail = (message) => post("/harness/result", {ok: false, error: String(message)});
    window.addEventListener("error", (e) => post("/harness/log", {message: String(e.message || e.error)}));

    const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
    async function waitFor(predicate, timeoutMs, intervalMs = 1000) {
        const end = Date.now() + timeoutMs;
        while (Date.now() < end) {
            try { const v = predicate(); if (v) return v; } catch (_) {}
            await sleep(intervalMs);
        }
        throw new Error("timed out");
    }

    async function speedometer() {
        const button = await waitFor(() => document.querySelector(".start-tests-button"), 60000, 200);
        await sleep(startDelayMs);
        post("/harness/log", {message: "started"});
        button.click();
        await waitFor(() => benchmarkClient._hasResults, 1800000);
        const m = benchmarkClient.metrics;
        if (!m || !m.Score)
            return fail("Speedometer produced no valid score");
        const suites = {};
        for (const metric of Object.values(m))
            if (!metric.parent && metric.children && metric.children.length && !metric.name.startsWith("Iteration-"))
                suites[metric.name] = metric.mean;
        post("/harness/result", {ok: true, score: m.Score.mean, delta: m.Score.delta ?? null,
            values: m.Score.values, suites, displayed: document.getElementById("result-number").textContent});
    }

    async function jetstream() {
        let detail = null;
        addEventListener("JetStreamDone", (e) => { detail = e.detail; });
        await waitFor(() => window.JetStream && JetStream.isReady, 600000, 500);
        await sleep(startDelayMs);
        post("/harness/log", {message: "started"});
        JetStream.start();
        await waitFor(() => detail || (window.JetStream && JetStream.isDone), 3600000);
        const simple = JetStream.resultsObject("simple");
        const scores = {}, failed = [];
        for (const [name, entry] of Object.entries(simple)) {
            if (entry === "FAILED") failed.push(name);
            else scores[name] = entry.Score;
        }
        const values = Object.values(scores);
        const geomean = Math.exp(values.reduce((a, v) => a + Math.log(v), 0) / values.length);
        post("/harness/result", {ok: globalThis.allIsGood !== false && !failed.length, score: geomean,
            displayed: document.querySelector("#result-summary .score")?.textContent ?? null,
            benchmarks: scores, failed,
            error: failed.length || globalThis.allIsGood === false ? `JetStream failures: ${failed.join(", ")}` : undefined});
    }

    async function motionmark() {
        const button = await waitFor(() => { const b = document.getElementById("start-button"); return b && !b.disabled && b; }, 120000, 500);
        // Pin the canvas configuration so window width does not change the workload.
        benchmarkController.determineCanvasSize = () => document.body.classList.add("medium");
        // MotionMark's own frame-rate detection is kept. Primary sessions fix the
        // display at 60 Hz instead (docs/benchmarking.md, "Frame rate").
        detectedFrameRate = benchmarkController.benchmarkDefaultParameters["frame-rate"];
        await sleep(startDelayMs);
        post("/harness/log", {message: "started", detectedFrameRate});
        button.click();
        await waitFor(() => document.body.classList.contains("showing-results") && benchmarkRunnerClient.results, 3600000);
        const d = benchmarkRunnerClient.results;
        const tests = {};
        try {
            for (const suite of Object.values(d.results[0].testsResults))
                for (const [name, t] of Object.entries(suite))
                    tests[name] = t.score;
        } catch (e) { tests.error = String(e); }
        post("/harness/result", {ok: true, score: d.score, lower: d.scoreLowerBound, upper: d.scoreUpperBound,
            fps: d._targetFrameRate, detectedFrameRate,
            frameRateLabel: document.getElementById("frame-rate-label")?.textContent ?? null, configuration: (document.body.className.match(/small|medium|large/) || [null])[0],
            tests, displayed: document.querySelector("#results .score")?.textContent ?? null});
    }

    // Suites are served from "/<Repo>-<commit>/...".
    const suite = location.pathname.split("/")[1].split("-")[0].toLowerCase();
    const run = {speedometer, jetstream, motionmark}[suite];
    if (!run)
        return;
    window.addEventListener("load", async () => {
        try { await run(); } catch (e) { fail(e && e.stack || e); }
    });
})();
