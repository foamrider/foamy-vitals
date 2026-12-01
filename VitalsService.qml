pragma Singleton
import QtQuick
import Quickshell.Io
import "History.js" as History
import "Filesystems.js" as Filesystems
import "Gpus.js" as Gpus
import "kit/FoamyNative.js" as FoamyNative

// Telemetry for every Vitals bar instance (4.5 draws one bar per monitor).
// A plugin qmldir singleton is one object per shell, so the stats helper
// (bin/<arch>/foamy-vitals-helper), df and the history run once however many
// monitors there are. The leader Panel drives
// sample(); everything else only reads.
//
//   stats        the latest sample (bar and popup readings)
//   detail       the latest full sample: process rankings for the popup. Bar
//                samples never touch it, so lists stay put while hidden
//   history      two minutes of CPU, RAM, network and per-GPU readings
//                (gpus: { PCI address: points })
QtObject {
  id: service

  readonly property string memberScope: "foamy.vitals"
  readonly property string pluginDir: FoamyNative.localPath(Qt.resolvedUrl("."))
  // No helper for this CPU (exit 126/127): say so once and stop sampling.
  property bool helperUnavailable: false

  property var stats: ({})
  property var detail: ({
      processes: [],
      memoryProcesses: []
    })
  property var history: ({
      cpu: [],
      memory: [],
      gpus: {},
      up: [],
      down: []
    })
  property var networkSnapshot: null
  property real sampledAt: 0
  property real networkUp: NaN
  property real networkDown: NaN
  property string telemetryError: ""
  property bool fullSample: false
  // A full sample asked for while a bar sample was running (a popup opened
  // mid-sample); onExited starts it, so the rankings don't wait for a tick.
  property bool pendingFull: false
  property int samples: 0

  property string hostname: "Vitals"
  property string chassis: ""
  property var loadAverages: []
  property int uptimeMinutes: -1
  property var disks: []
  property string diskStatus: "Reading disk capacity"
  property string lastDiagnostic: ""
  // Nothing is read or run until the leader asks for the first sample (the
  // preview harness feeds mock values instead).
  property bool started: false
  property bool statsPending: false
  property bool chassisPending: false
  property bool diskPending: false

  function reading(source, key) {
    var v = source ? source[key] : null
    if (v === null || v === undefined)
      return NaN
    var n = Number(v)
    return isFinite(n) ? n : NaN
  }

  // full: popup readings too (a popup is open); otherwise the bar-only sample.
  function start() {
    if (started)
      return
    started = true
    if (!chassisProcess.running) {
      chassisPending = true
      chassisProcess.running = true
    }
  }

  function sample(full) {
    start()
    if (helperUnavailable)
      return
    if (statsProcess.running) {
      if (full && !fullSample)
        pendingFull = true
      return
    }
    pendingFull = false
    fullSample = !!full
    statsPending = true
    statsProcess.command = ["timeout", "--kill-after=1s", "5s"].concat(FoamyNative.command(pluginDir, "foamy-vitals-helper", full ? ["stats"] : ["stats", "--bar"]))
    statsProcess.running = true
    if (full) {
      uptimeFile.reload()
      loadFile.reload()
    }
  }

  function refreshDisks() {
    start()
    if (diskProcess.running)
      return
    diskPending = true
    diskProcess.running = true
  }

  function recordSample(parsed) {
    var time = Number(parsed.sampleTimeMs)
    // Cached samples can serve several callers; only append each sample once.
    if (!isFinite(time) || time <= sampledAt)
      return
    var net = History.networkRate(networkSnapshot, parsed.network, time)
    networkSnapshot = net.snapshot
    networkUp = net.up
    networkDown = net.down
    sampledAt = time
    var total = reading(parsed, "memTotalKb")
    history = {
      cpu: History.append(history.cpu, time, reading(parsed, "cpu")),
      memory: History.append(history.memory, time, total > 0 ? 100 * reading(parsed, "memUsedKb") / total : NaN),
      gpus: Gpus.appendHistory(history.gpus, Gpus.order(parsed.gpus), time),
      up: History.append(net.changed ? [] : history.up, time, net.up),
      down: History.append(net.changed ? [] : history.down, time, net.down)
    }
  }

  function fail(message) {
    stats = ({})
    // Rankings from an earlier sample must not pass for current activity.
    detail = {
      processes: [],
      memoryProcesses: []
    }
    telemetryError = message
    networkSnapshot = null
    networkUp = NaN
    networkDown = NaN
    // Missing samples break history instead of presenting the last reading as current.
    var at = sampledAt + (fullSample ? 2000 : 5000)
    history = {
      cpu: History.append(history.cpu, at, NaN),
      memory: History.append(history.memory, at, NaN),
      gpus: Gpus.appendHistory(history.gpus, [], at),
      up: History.append(history.up, at, NaN),
      down: History.append(history.down, at, NaN)
    }
    console.warn("foamy.vitals: " + message)
  }

  function parse(raw) {
    var parsed = null
    try {
      parsed = JSON.parse(raw)
    } catch (error) {
      parsed = null
    }
    if (!parsed || Array.isArray(parsed) || typeof parsed !== "object" || typeof parsed.sampleTimeMs !== "number" || !isFinite(parsed.sampleTimeMs) || !Array.isArray(parsed.cores) || !Array.isArray(parsed.processes) || !Array.isArray(parsed.memoryProcesses)) {
      fail("Telemetry unavailable. Retrying…")
      return
    }
    stats = parsed
    telemetryError = ""
    samples++
    if (parsed.mode !== "bar")
      detail = {
        processes: parsed.processes,
        memoryProcesses: parsed.memoryProcesses
      }
    else
    // Bar samples carry no rankings: drop the last ones once, so a popup
    // opened later never shows minutes-old activity as current.
    if (detail.processes.length || detail.memoryProcesses.length)
      detail = {
        processes: [],
        memoryProcesses: []
      }
    recordSample(parsed)
  }

  function finishStats(code, status, output) {
    if (!statsPending)
      return
    statsPending = false
    if (status === 0 && FoamyNative.unavailable(code)) {
      helperUnavailable = true
      fail("This plugin's helper isn't available for this CPU.")
    } else if (code !== 0 || status !== 0)
      fail("Telemetry unavailable. Retrying…")
    else
      parse(output)
    if (pendingFull)
      sample(true)
  }

  function finishChassis(code, status, output) {
    if (!chassisPending)
      return
    chassisPending = false
    if (code === 0 && status === 0) {
      chassis = output.trim()
      return
    }
    chassis = ""
    console.warn("foamy.vitals: chassis query failed", code)
  }

  function finishDisks(code, status, output) {
    if (!diskPending)
      return
    diskPending = false
    disks = status === 0 && (code === 0 || code === 1 || code === 3) ? Filesystems.parse(output) : []
    if (status === 0 && code === 3) {
      diskStatus = "Disk list truncated"
      return
    }
    if (status === 0 && code === 0) {
      diskStatus = disks.length ? "" : "No mounted local disks"
      return
    }
    console.warn("foamy.vitals: disk capacity query failed", code)
    diskStatus = disks.length ? "Some disks couldn't be read" : "Disk capacity unavailable"
  }

  property Process statsProcess: Process {
    stdout: StdioCollector {
      id: statsOutput
      waitForEnd: true
    }
    // Helper diagnostics (Intel scan budget, nvidia-smi errors) go to the
    // shell log once per distinct message instead of disappearing.
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var message = text.trim()
        if (message !== "" && message !== service.lastDiagnostic)
          console.warn("foamy.vitals: " + message)
        service.lastDiagnostic = message
      }
    }
    onExited: function (code, status) {
      service.finishStats(code, status, statsOutput.text)
    }
    onRunningChanged: if (!running)
      service.finishStats(-1, 1, "")
  }

  property FileView hostnameFile: FileView {
    path: service.started ? "/proc/sys/kernel/hostname" : ""
    onLoaded: service.hostname = text().trim() || "Vitals"
  }
  property FileView uptimeFile: FileView {
    path: service.started ? "/proc/uptime" : ""
    onLoaded: {
      var field = text().split(" ")[0]
      var seconds = field.trim() === "" ? NaN : Number(field)
      // -1 shows "--": NaN in an int property would become 0 ("0h 0m").
      service.uptimeMinutes = isFinite(seconds) && seconds >= 0 ? Math.floor(seconds / 60) : -1
    }
    // A failed reload must not leave the last uptime on screen as current.
    onLoadFailed: service.uptimeMinutes = -1
  }
  property FileView loadFile: FileView {
    path: service.started ? "/proc/loadavg" : ""
    onLoaded: {
      var fields = text().trim().split(/\s+/).slice(0, 3)
      var values = fields.map(function (field) {
        return field === "" ? NaN : Number(field)
      })
      // An empty list shows "--"; empty or unparsable text would otherwise
      // show as "0.00" or "NaN".
      service.loadAverages = values.length === 3 && values.every(function (value) {
        return isFinite(value) && value >= 0
      }) ? values : []
    }
    onLoadFailed: service.loadAverages = []
  }

  // Chassis detection is stable for the session; ask once per shell.
  property Process chassisProcess: Process {
    command: ["timeout", "--kill-after=1s", "3s", "hostnamectl", "chassis"]
    stdout: StdioCollector {
      id: chassisOutput
      waitForEnd: true
    }
    onExited: function (code, status) {
      service.finishChassis(code, status, chassisOutput.text)
    }
    onRunningChanged: if (!running)
      service.finishChassis(-1, 1, "")
  }

  // Capacity changes slowly: refreshed when a popup opens and every minute
  // while one stays open, never on the telemetry poll. GNU df exits 1 when
  // any mount fails (a dead FUSE mount: ENOTCONN, EIO) but still prints the
  // others; keep those and say the list is partial.
  property Process diskProcess: Process {
    // Close the pipeline on shell exit too, even if QML teardown cannot run.
    command: ["setpriv", "--pdeathsig", "TERM", "bash", service.pluginDir + "/disk-capacity.sh"]
    stdout: StdioCollector {
      id: diskOutput
      waitForEnd: true
    }
    onExited: function (code, status) {
      service.finishDisks(code, status, diskOutput.text)
    }
    onRunningChanged: if (!running)
      service.finishDisks(-1, 1, "")
  }
}
