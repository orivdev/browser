// Reports the page environment and load timing once, so the harness can check that
// every browser shows the same viewport. Loaded by the blank page and every fixture.
(() => {
    const token = new URLSearchParams(location.search).get("harnessToken");
    if (!token || window.top !== window)
        return;
    const send = () => {
        const nav = performance.getEntriesByType("navigation")[0];
        const fcp = performance.getEntriesByName("first-contentful-paint")[0];
        fetch("/harness/env", {method: "POST", headers: {"Content-Type": "application/json"},
            body: JSON.stringify({token, page: location.pathname, search: location.search, userAgent: navigator.userAgent,
                innerWidth, innerHeight, outerWidth, outerHeight, screenX, screenY, devicePixelRatio,
                visibility: document.visibilityState, focused: document.hasFocus(),
                fcpMs: fcp ? fcp.startTime : null,
                domContentLoadedMs: nav ? nav.domContentLoadedEventEnd : null,
                loadMs: nav ? nav.loadEventEnd : null})}).catch(() => {});
    };
    if (document.readyState === "complete") setTimeout(send, 1000);
    else addEventListener("load", () => setTimeout(send, 1000));
    // Report again after the harness resizes the window, so calibration sees the final size.
    let resizeTimer = null;
    addEventListener("resize", () => { clearTimeout(resizeTimer); resizeTimer = setTimeout(send, 500); });
})();
