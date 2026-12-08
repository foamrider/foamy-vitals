.import "History.js" as History

// Pure GPU model: ordering, bar selection, warnings and per-GPU history.
function rank(gpu) {
  return gpu.type === "integrated" ? 0 : gpu.type === "discrete" ? 1 : 2
}

function validId(id) {
  return typeof id === "string" && /^[0-9a-f]{4}:[0-9a-f]{2}:[0-9a-f]{2}\.[0-7]$/.test(id)
}

function order(gpus) {
  var list = Array.isArray(gpus) ? gpus : []
  return list.filter(function(gpu) {
    return gpu && validId(gpu.id)
  }).sort(function(a, b) {
    var delta = rank(a) - rank(b)
    if (delta !== 0) return delta
    return a.id < b.id ? -1 : a.id > b.id ? 1 : 0
  })
}

// Any real reading (even 0 %) beats an asleep GPU, which beats no reading.
function reading(gpu) {
  if (gpu.asleep) return -0.5
  return typeof gpu.busy === "number" && isFinite(gpu.busy) ? gpu.busy : -1
}

function barGpu(ordered, pinned) {
  var list = Array.isArray(ordered) ? ordered : []
  var best = null
  var score = -2
  for (var i = 0; i < list.length; i++) {
    if (pinned !== "" && list[i].id === pinned) return list[i]
    var value = reading(list[i])
    if (value > score) {
      best = list[i]
      score = value
    }
  }
  return best
}

function pinnedMissing(ordered, pinned) {
  if (pinned === "") return false
  var list = Array.isArray(ordered) ? ordered : []
  return !list.some(function(gpu) { return gpu.id === pinned })
}

function vram(gpu) {
  var used = gpu ? gpu.vramUsed : null
  var total = gpu ? gpu.vramTotal : null
  if (typeof used !== "number" || typeof total !== "number" || !isFinite(used) || !isFinite(total) || total <= 0) return NaN
  return 100 * used / total
}

function summarize(gpu, thermal, thresholds) {
  var none = {busyWarning: false, vramWarning: false, hot: false, warning: false}
  if (!gpu || gpu.asleep) return none
  var busy = typeof gpu.busy === "number" && isFinite(gpu.busy) && gpu.busy >= thresholds.gpu
  var memory = vram(gpu) >= thresholds.vram
  var hot = !!(thermal && thermal.hot)
  return {busyWarning: busy, vramWarning: memory, hot: hot, warning: busy || memory || hot}
}

function appendHistory(history, ordered, time) {
  var next = {}
  var present = {}
  var list = Array.isArray(ordered) ? ordered : []
  list.forEach(function(gpu) {
    present[gpu.id] = true
    var points = history && history[gpu.id] ? history[gpu.id] : []
    next[gpu.id] = History.append(points, time, gpu.asleep ? 0 : gpu.busy)
  })
  Object.keys(history || {}).forEach(function(id) {
    if (present[id]) return
    // A vanished GPU is missing telemetry: record a gap, never zero.
    var points = History.append(history[id], time, NaN)
    var seen = points.some(function(point) { return point.value !== null })
    if (seen) next[id] = points
  })
  return next
}

function colorSlot(ordered, history, id) {
  var slots = (Array.isArray(ordered) ? ordered : []).map(function(gpu) { return gpu.id })
  var absent = Object.keys(history || {}).filter(function(key) { return slots.indexOf(key) < 0 }).sort()
  return slots.concat(absent).indexOf(id)
}

// Legend name: the model without vendor words, or the address when unnamed.
function shortName(gpu) {
  var name = gpu && typeof gpu.name === "string" ? gpu.name.trim() : ""
  if (name === "") {
    var vendor = {amd: "AMD", intel: "Intel", nvidia: "NVIDIA"}[gpu ? gpu.vendor : ""] || ""
    return (vendor + " " + String(gpu && gpu.id || "").slice(5)).trim()
  }
  var words = name.split(/\s+/)
  var drop = {AMD: 1, ATI: 1, Radeon: 1, NVIDIA: 1, GeForce: 1, Intel: 1, Arc: 1, Graphics: 1}
  var i = 0
  while (i < words.length && drop[words[i]] === 1) i++
  return i === words.length ? name : words.slice(i).join(" ")
}

function baseName(gpu, short) {
  var name = gpu && typeof gpu.name === "string" ? gpu.name.trim() : ""
  return short || name === "" ? shortName(gpu) : name
}

// Row or legend name. Identical cards get their PCI slot appended, so two of
// the same model can be told apart.
function displayName(gpu, ordered, short) {
  var name = baseName(gpu, short)
  var twin = (Array.isArray(ordered) ? ordered : []).some(function(other) {
    return other.id !== gpu.id && baseName(other, short) === name
  })
  return twin ? name + " · " + String(gpu.id || "").slice(5) : name
}

if (typeof module !== "undefined") module.exports = {order: order, barGpu: barGpu, pinnedMissing: pinnedMissing, vram: vram, summarize: summarize, appendHistory: appendHistory, colorSlot: colorSlot, shortName: shortName, displayName: displayName}
