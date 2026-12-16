// Layout is calculated in logical pixels. Stored slots always retain their
// original indices, even in views that compact holes or show only one page.
var presets = [[1,1], [2,1], [2,2], [3,2], [3,3], [4,3], [4,4]]

function clamp(value, low, high, fallback) {
    return Number.isFinite(value) ? Math.max(low, Math.min(high, value)) : fallback
}

function settings(data, legacySize) {
    var old = presets.find(p => p[0] * p[1] === legacySize)
    var d = data || {}
    return {
        mode: ["auto", "free", "fixed"].includes(d.mode) ? d.mode : (!data && old ? "fixed" : "auto"),
        cols: Math.round(clamp(d.cols, 1, 6, old ? old[0] : 2)),
        rows: Math.round(clamp(d.rows, 1, 6, old ? old[1] : 2)),
        size: Math.round(clamp(d.size, 180, 960, 320)),
        locked: d.locked === true,
        strip: ["right", "bottom", "none"].includes(d.strip) ? d.strip : "right",
        ratio: clamp(d.ratio, 0.16, 0.46, 0.25),
        pinned: typeof d.pinned === "string" ? d.pinned : ""
    }
}

function ordered(slots, fixed) {
    var ids = []
    for (var i = 0; i < slots.length; ++i)
        if (slots[i] || fixed) ids.push(i)
    while (ids.length && !slots[ids[ids.length - 1]]) ids.pop()
    return ids
}

// Score the visible, uncropped images, not the area of the cards. No device
// is resorted. With equal area prefer a more even last row.
function fit(w, h, aspects, header) {
    var fallback = Math.max(1, Math.min(aspects.length, Math.floor((w + 8) / 192)))
    var best = {score: -1, cols: fallback, rows: Math.max(1, Math.ceil(aspects.length / fallback))}
    for (var c = 1; c <= Math.max(1, aspects.length); ++c) {
        var r = Math.max(1, Math.ceil(aspects.length / c))
        var width = Math.max(1, (w + 8) / c - 16)
        var height = Math.max(1, (h + 8) / r - 8 - header)
        if ((width < 176 && c > 1) || (height < 86 && r > 1)) continue
        var score = 0
        for (var i = 0; i < aspects.length; ++i) {
            var ratio = clamp(aspects[i], 0.15, 8, 16/9)
            var cells = Math.min(c, aspects.length - Math.floor(i/c)*c)
            var edge = Math.min((w + 8) / cells - 16, height * ratio)
            score += edge * edge / ratio
        }
        if (score > best.score || (score === best.score && r*c < best.cols*best.rows))
            best = {cols: c, rows: r, score: score}
    }
    return best
}

function capacity(w, h, count, header) {
    var columns = Math.max(1, Math.floor((w + 8) / 192))
    var rows = Math.max(1, Math.floor((h + 8) / (94 + header)))
    // Account for the footer only when it will actually be needed.
    if (count > Math.min(36, columns * rows)) rows = Math.max(1, Math.floor((h - 40 + 8) / (94 + header)))
    return Math.min(36, rows * columns)
}

function compute(w, h, prefs, slots, order, aspects, offset, count, compact, header) {
    var indices = []
    for (var i = offset; i < offset + count; ++i) {
        var idx = order[i] === undefined ? i : order[i]
        if (!compact || slots[idx]) indices.push(idx)
    }
    if (!indices.length && count) indices.push(offset)
    var ratios = indices.map(idx => aspects[slots[idx]] || 16/9)
    var cols = prefs.cols, rows = prefs.rows
    if (prefs.mode === "free") {
        cols = Math.max(1, Math.floor((w + 8) / (prefs.size + 8)))
        rows = Math.max(1, Math.ceil(indices.length / cols))
    } else if (compact || prefs.mode === "auto") {
        var best = fit(w, h, ratios, header)
        cols = best.cols
        rows = best.rows
    }
    var stepX = (w + 8) / cols
    var stepY = (h + 8) / rows
    if (prefs.mode === "free") {
        stepX = Math.min(prefs.size + 8, w + 8)
        ratios.sort((a,b) => a - b)
        var typical = ratios[Math.floor(ratios.length / 2)] || 16/9
        stepY = Math.max(100 + header, Math.min(h + 8, (stepX - 16) / typical + header + 8))
    }
    var tail = indices.length % cols
    var lastStep = compact && tail && prefs.mode !== "free" ? (w + 8) / tail : stepX
    return {indices: indices, cols: cols, rows: rows, stepX: stepX, stepY: stepY, lastStep: lastStep}
}

function columnStep(layout, index) {
    return index >= (layout.rows - 1) * layout.cols ? layout.lastStep : layout.stepX
}

function intersecting(layout, slots, x1, y1, x2, y2) {
    var output = []
    var top = Math.min(y1, y2), bottom = Math.max(y1, y2)
    var left = Math.min(x1, x2), right = Math.max(x1, x2)
    for (var i = 0; i < layout.indices.length; ++i) {
        var step = columnStep(layout, i)
        var x = i % layout.cols * step
        var y = Math.floor(i / layout.cols) * layout.stepY
        var id = slots[layout.indices[i]]
        if (id && x < right && x + step - 8 > left && y < bottom && y + layout.stepY - 8 > top)
            output.push(id)
    }
    return output
}
