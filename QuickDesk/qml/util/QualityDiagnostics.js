// Read-only interpretation of a received timing sample. FPS alone is not a
// health signal: dirty-rectangle capture can be idle on a still desktop.
function isMeasurement(value) {
    return typeof value === "number" && isFinite(value) && value >= 0;
}

function diagnose(stats, nowMs, staleAfterMs) {
    var result = { state: "waiting", stage: "", durationMs: null };
    if (!stats || !isMeasurement(stats.statsReceivedAtMs) || stats.statsReceivedAtMs === 0)
        return result;

    var staleAfter = isMeasurement(staleAfterMs) ? staleAfterMs : 5000;
    if (!isMeasurement(nowMs) || nowMs < stats.statsReceivedAtMs
            || nowMs - stats.statsReceivedAtMs > staleAfter) {
        result.state = "stale";
        return result;
    }

    var stages = ["captureMs", "encodeMs", "networkDelayMs", "decodeMs", "paintMs"];
    var complete = true;
    for (var i = 0; i < stages.length; ++i) {
        var key = stages[i];
        var value = stats[key];
        if (!isMeasurement(value)) {
            complete = false;
        } else if (value > 0 && (result.durationMs === null || value > result.durationMs)) {
            result.stage = key;
            result.durationMs = value;
        }
    }

    if (result.durationMs === null) {
        // Some older cores supply activity counters but no stage timings.
        // Initialized/defaulted zeroes must never become a "good" diagnosis.
        result.state = "unavailable";
    } else {
        result.state = complete ? "measured" : "partial";
    }
    return result;
}
