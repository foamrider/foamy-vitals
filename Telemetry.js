.import "Gpus.js" as Gpus

// The shape printed by the native stats helper. Null is a missing measurement;
// strings and booleans must never be converted to a numeric reading.
function record(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value)
}

function count(value) {
  return Number.isSafeInteger(value) && value >= 0
}

function optionalCount(value) {
  return value === null || count(value)
}

function optionalTemperature(value) {
  return value === null || Number.isFinite(value)
}

function usage(value) {
  return value === null || (Number.isFinite(value) && value >= 0 && value <= 100)
}

function thermal(sensor) {
  return record(sensor) && Number.isFinite(sensor.temperature)
    && optionalTemperature(sensor.critical)
    && typeof sensor.label === "string"
}

function driverMatches(vendor, driver) {
  switch (vendor) {
  case "amd": return driver === "amdgpu" || driver === "radeon"
  case "intel": return driver === "i915" || driver === "xe"
  case "nvidia": return driver === "nvidia" || driver === "nouveau"
  default: return false
  }
}

function gpuMemory(used, total) {
  return (used === null && total === null)
    || (count(used) && count(total) && used <= total)
}

function gpu(row) {
  return record(row) && Gpus.validId(row.id)
    && driverMatches(row.vendor, row.driver)
    && (row.name === null || typeof row.name === "string")
    && (row.type === null || row.type === "integrated" || row.type === "discrete")
    && typeof row.asleep === "boolean" && usage(row.busy)
    && gpuMemory(row.vramUsed, row.vramTotal)
    && optionalCount(row.memoryPrivate)
    && optionalCount(row.frequencyMHz)
    && Array.isArray(row.thermals) && row.thermals.every(thermal)
    && typeof row.error === "string"
}

function gpuList(rows) {
  if (!Array.isArray(rows)) return false
  // PCI addresses key the history and the pinned selection.
  var seen = new Set()
  return rows.every(function(row) {
    if (!gpu(row) || seen.has(row.id)) return false
    seen.add(row.id)
    return true
  })
}

function rankings(rows, memory, limit) {
  return Array.isArray(rows) && rows.length <= limit && rows.every(function(row) {
    return record(row) && typeof row.name === "string" && row.name.length > 0 && typeof row.where === "string"
      && (memory ? count(row.rssKb) : Number.isFinite(row.pct) && row.pct >= 0)
  })
}

// Kernel byte counters may exceed the exact-integer range of a JS number.
function counter(value) {
  return Number.isInteger(value) && value >= 0 && value <= 2 ** 64
}

function network(row) {
  return row === null || (record(row) && typeof row.interface === "string" && row.interface.length > 0
    && counter(row.rxBytes) && counter(row.txBytes))
}

function valid(sample) {
  if (!record(sample) || (sample.mode !== "full" && sample.mode !== "bar")) return false
  var limit = sample.mode === "full" ? 5 : 0
  return count(sample.sampleTimeMs) && usage(sample.cpu)
    && Array.isArray(sample.cores) && sample.cores.length <= 65536 && sample.cores.every(usage)
    && count(sample.memUsedKb) && count(sample.memTotalKb) && sample.memUsedKb <= sample.memTotalKb
    && optionalTemperature(sample.cpuTemp)
    && optionalTemperature(sample.cpuTempCrit)
    && gpuList(sample.gpus)
    && rankings(sample.processes, false, limit) && rankings(sample.memoryProcesses, true, limit)
    && network(sample.network)
}
