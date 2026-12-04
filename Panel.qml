import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Eq.js" as Eq

// Headphone EQ: a parametric EQ for PipeWire, as presets to switch, compare and
// edit. Everything audible goes through backend/peqctl.py, which owns the state
// and the audio graph; presets.py reads the presets and does the file work.
//
// Presets are grouped by headphones, and kept equally loud within a group;
// one that drifts is marked.
//
// Layout: the active preset and bypass switch, the presets one per row, then
// the curve. Pointing at a row, or moving the keyboard cursor onto it,
// previews its curve; a click or Enter switches. Editing swaps the list for
// the same graph with draggable points. Every colour is the theme's.
Panel {
  id: root
  moduleName: "stephen101.eq"
  ipcTarget: "stephen101.eq"
  manageIpc: false

  property var anchorItem: null
  property var hostWidget: null
  readonly property var barIdentity: hostWidget || root

  readonly property string pluginDir: decodeURIComponent(String(Qt.resolvedUrl(".")).replace(/^file:\/\//, "")).replace(/\/$/, "")
  readonly property string backend: pluginDir + "/backend/peqctl.py"
  readonly property string statePath: (Quickshell.env("XDG_CONFIG_HOME") || Quickshell.env("HOME") + "/.config") + "/omarchy/eq-presets/state.json"

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ---- Data -------------------------------------------------------------

  property var eq: null
  property bool busy: false
  readonly property bool ready: !!eq && eq.ok === true
  readonly property bool eqOn: ready && eq.enabled
  readonly property var presets: ready ? eq.presets : []
  readonly property var userPresets: presets.filter(function(p) { return p.user && p.headphones === headphones })
  // The headphones whose presets are listed.
  readonly property string headphones: ready ? eq.current : ""
  readonly property int offCount: userPresets.filter(function(p) { return p.off !== 0 || p.gap }).length

  readonly property string activeName: ready ? eq.preset : ""
  readonly property string heroTitle: !ready ? "" : titleOf(presetNamed(activeName))
  // "Headphones: Preset": whose preset it is, then its name.
  function titleOf(p) {
    return !p ? strings.t("title.custom") : p.user ? strings.t("title.preset").arg(p.headphones).arg(p.label) : p.label
  }

  function presetNamed(name) {
    for (var i = 0; i < presets.length; i++) if (presets[i].name === name) return presets[i]
    return null
  }

  // Reads wait while something is being applied or typed, then catch up.
  property bool stale: false
  readonly property bool holdReads: busy || renaming !== "" || naming !== ""
  onHoldReadsChanged: if (!holdReads && stale) refresh()
  function refresh() {
    if (holdReads || readProc.running) { stale = true; return }
    stale = false
    readProc.running = true
  }

  // Backend commands run one at a time. A newer one replaces a waiting one of
  // the same kind, so dragging a point never builds up a backlog.
  property var queue: []
  property string notice: ""
  function send(kind, command) {
    queue = queue.filter(function(q) { return q.kind !== kind }).concat([{ kind: kind, command: command }])
    next()
  }
  function next() {
    if (actionProc.running) return
    if (!queue.length) { busy = false; refresh(); return }
    busy = true
    actionProc.command = queue[0].command
    queue = queue.slice(1)
    actionProc.running = true
  }
  function peq(kind, args) { send(kind, ["python3", "-I", root.backend].concat(args)) }
  property int fileJobs: 0           // each its own kind: none replaces another
  function files(args) { send("files" + (++fileJobs), ["python3", "-I", root.pluginDir + "/presets.py", root.backend].concat(args)) }

  // Optimistic: the panel changes on the click; a fresh read settles it.
  function apply(name) {
    var p = presetNamed(name)
    if (!p || !ready) return
    notice = ""
    if (p.name !== activeName && presetNamed(activeName)) lastName = activeName
    eq = Object.assign({}, eq, { preset: p.name, curve: p.curve, preamp: p.preamp })
    peq("apply", ["preset", "apply", p.name])
  }

  // The preset before this one, to flip back to for an A/B comparison.
  property string lastName: ""
  function flip() { if (lastName !== activeName) apply(lastName) }

  function setEnabled(on) {
    if (!ready) return
    eq = Object.assign({}, eq, { enabled: on })
    peq("enable", [on ? "enable" : "disable"])
  }

  // A new preset opens with its name ready to type over, then in the editor.
  property string created: ""
  property string fresh: ""         // the new preset being named
  property string editNext: ""      // open in the editor after a read
  property string landOn: ""        // put the keyboard cursor here after a read
  function newPreset() { if (ready && !busy) { notice = ""; files(["new", strings.t("new.name")]) } }
  function importPreset() { if (ready && !busy) { notice = ""; naming = "import" } }
  function paste() { if (!busy) { notice = ""; files(["import", strings.t("import.name")]) } }
  function duplicate(name) {
    var p = presetNamed(name)
    if (p && p.user && !busy) { notice = ""; files(["copy", name]) }
  }
  function matchLevels() { if (ready && !busy && offCount > 0) { notice = ""; files(["match"]) } }

  function selectHeadphones(name) {
    if (!ready || name === headphones) return
    notice = ""; cursor = -1; hoverName = ""; lastName = ""; removing = false
    eq = Object.assign({}, eq, { current: name })
    send("select", ["python3", "-I", root.pluginDir + "/presets.py", root.backend, "hp-select", name])
  }
  function stepHeadphones(dx) {
    if (!ready) return
    var at = eq.headphones.indexOf(headphones) + dx
    if (at >= 0 && at < eq.headphones.length) selectHeadphones(eq.headphones[at])
  }
  // Asked first, and a double-click on the bin isn't an answer.
  property bool removing: false
  onRemovingChanged: armedAt = Date.now()
  function removeHeadphones() {
    if (busy || Date.now() - armedAt < 600) return
    removing = false; notice = ""; cursor = -1; hoverName = ""; lastName = ""
    files(["hp-remove", headphones])
    focusKeys()
  }
  // A name that was taken comes back to be changed, not retyped.
  property var retry: null
  property string typed: ""
  property string naming: ""        // "hp-add", "hp-rename" or "import" while typing
  onNamingChanged: {
    query = ""; pick = -1; autoeqError = ""
    if ((naming === "hp-add" || naming === "import") && !autoeq && !autoeqProc.running) autoeqProc.running = true
  }

  // AutoEQ's presets, found by what's typed: one for each model when adding
  // headphones, and everyone's when importing.
  property var autoeq: null
  property string autoeqError: ""
  property string query: ""
  property int pick: -1             // the one Enter takes
  readonly property int suggestions: 5
  readonly property var found: naming === "hp-add" || naming === "import" ? findAutoeq(query) : []
  readonly property bool searching: naming === "import" || found.length > 0
  onFoundChanged: pick = naming === "import" ? Math.max(0, found.findIndex(function(e) { return !added(e) })) : -1
  function plain(s) { return s.toLowerCase().replace(/[\s\-_.,'’()\/]+/g, "") }
  function findAutoeq(text) {
    var words = text.split(/\s+/).map(plain).filter(function(w) { return w !== "" })
    var whole = words.join("")
    if (!autoeq || whole.length < 2) return []
    function apart(e) { return e.plain.indexOf(whole) < 0 ? 1 : 0 }     // "HD 8" is HD 800 before HD 681
    return autoeq.filter(function(e) { return (naming === "import" || e.count > 0) && words.every(function(w) { return e.plain.indexOf(w) >= 0 }) })
      .sort(function(a, b) { return apart(a) - apart(b) || a.plain.length - b.plain.length || a.at - b.at }).slice(0, 40)
  }
  function readAutoeq(list) {
    var first = {}
    return list.map(function(e, i) {
      var entry = { name: e[0], path: e[1], source: e[2], plain: plain(e[0]), at: i, count: 0 }
      if (!first[e[0]]) first[e[0]] = entry
      first[e[0]].count++           // on the recommended one, which comes first
      return entry
    })
  }
  // The preset it became, if these headphones have it.
  function added(entry) {
    for (var i = 0; i < userPresets.length; i++) if (userPresets[i].autoeq === entry.path) return userPresets[i]
    return null
  }
  // The headphones it's for, if they're here already: "Celestee" for "Focal Celestee".
  function ownerOf(entry) {
    return eq.headphones.find(function(h) {
      return eq.models[h] ? eq.models[h] === entry.name : plain(h).length > 2 && entry.plain.endsWith(plain(h))
    }) || ""
  }
  function takeAutoeq(entry) {
    var action = naming === "import" ? "aeq-import" : "aeq-add"
    var owner = action === "aeq-add" ? ownerOf(entry) : "", have = action === "aeq-import" ? added(entry) : null
    retry = action === "aeq-add" ? { naming: "hp-add", text: entry.name } : null
    naming = ""; typed = ""; notice = ""
    if (owner) {                    // show what else there is for them
      retry = null
      selectHeadphones(owner)
      typed = entry.name
      naming = "import"
      return
    }
    if (have) apply(have.name)
    else files([action, entry.name, entry.path, entry.source])
    focusKeys()
  }
  Process {
    id: autoeqProc
    command: ["python3", "-I", root.pluginDir + "/presets.py", root.backend, "aeq-list"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var r = null
        try { r = JSON.parse(text) } catch (e) { return }
        if (r.ok) root.autoeq = root.readAutoeq(r.autoeq)
        else root.autoeqError = root.errorText(r)
      }
    }
  }
  function endNaming(text) {
    var action = naming, to = String(text || "").trim()
    naming = ""
    typed = ""
    if (action !== "import" && to && to !== (action === "hp-rename" ? headphones : "")) { retry = { naming: action, text: to }; files([action, to]) }
    focusKeys()
  }

  // Why a preset is marked, in words.
  function offText(p) {
    var lines = []
    if (p.off) lines.push(strings.t(p.off > 0 ? "off.louder" : "off.quieter").arg(Commons.I18n.formatNumber(Math.abs(p.off), 1)).arg(p.headphones))
    if (p.gap) lines.push(strings.t("off.gap"))
    return lines.join("\n")
  }

  // Say so when a change takes long enough to wonder about.
  property bool slow: false
  onBusyChanged: if (!busy) { slow = false; rebuilding = false }
  Timer { interval: 500; running: root.busy; onTriggered: root.slow = true }

  function errorText(r) {
    var known = ["no-backend", "status", "name-taken", "missing", "action", "groups", "clipboard", "offline"]
    var text = strings.t("error." + (known.indexOf(r.error) >= 0 ? r.error : "unknown"))
    return text.indexOf("%1") >= 0 ? text.arg(r.detail || "") : text
  }

  Process {
    id: readProc
    command: ["python3", "-I", root.pluginDir + "/presets.py", root.backend]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        // Overtaken by a change made meanwhile: read again after it.
        if (root.holdReads) { root.stale = true; return }
        try { root.eq = JSON.parse(text) } catch (e) { root.eq = { ok: false, error: "unknown" } }
        root.settle()
      }
    }
    onRunningChanged: if (!running && root.stale && !root.holdReads) root.refresh()
  }

  Process {
    id: actionProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var r = null
        try { r = JSON.parse(text) } catch (e) { return }
        if (r.ok === false) {
          root.notice = root.errorText(r)
          if (r.error === "name-taken" && root.retry && root.opened) {
            root.typed = root.retry.text
            root.editNext = root.landOn = ""
            root.fresh = root.retry.fresh || ""
            if (root.retry.naming) root.naming = root.retry.naming
            else root.renaming = root.retry.old
          }
        }
        root.retry = null
        if (r.deleted) root.deleted = r.deleted
        if (r.created) { root.created = r.created; root.naming = "" }
        if (r.selected) { root.apply(r.apply); root.lastName = "" }
        else if (r.ok === true && r.apply) root.peq("apply", ["preset", "apply", r.apply])
        if (r.compare) root.lastName = r.compare
      }
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        try { root.notice = root.errorText({ error: "action", detail: JSON.parse(text).error }) } catch (e) {}
      }
    }
    onRunningChanged: if (!running) Qt.callLater(root.next)
  }

  // The full editor, or anything else, changing the EQ shows up here.
  FileView {
    path: root.statePath
    watchChanges: true
    printErrors: false
    onFileChanged: { reload(); root.refresh() }
  }

  Component.onCompleted: refresh()

  function settle() {
    if (landOn) {
      for (var i = 0; i < userPresets.length; i++) if (userPresets[i].name === landOn) cursor = i
      landOn = ""
    }
    if (resume) { resume = false; resumeEdit() }
    if (created && opened && presetNamed(created)) {
      var name = created
      created = ""
      startRename(name)
      fresh = name
    } else if (editNext && presetNamed(editNext)) {
      var next = editNext
      editNext = ""
      startEdit(next)
    }
  }

  // ---- Renaming ---------------------------------------------------------

  property string renaming: ""
  function startRename(name) {
    var p = presetNamed(name)
    if (!p || !p.user || busy) return
    notice = ""
    typed = ""
    fresh = ""
    renaming = name
  }
  function endRename(text, cancelled) {
    var old = renaming, isNew = fresh === old
    var to = cancelled ? "" : String(text || "").trim().replace(/\s+/g, " ")
    fresh = ""
    typed = ""
    stale = true
    if (isNew && cancelled) files(["discard", old])
    else {
      var was = presetNamed(old)
      landOn = old
      if (isNew) editNext = old
      if (to && (!was || to !== was.label)) { retry = { old: old, text: to, fresh: isNew ? old : "" }; files(["rename", old, to]) }
    }
    renaming = ""
    focusKeys()
  }
  function focusKeys() { Qt.callLater(function() { if (panel.loadedContent) panel.loadedContent.forceActiveFocus() }) }

  // ---- Editing ----------------------------------------------------------
  //
  // Changes are heard as they're made, at the same loudness as the other
  // presets for these headphones, and kept only on Save. The draft survives the
  // panel closing, so a stray click outside loses nothing; the bar icon says so.

  property var draft: null          // { name, bands, preamp, headphones, dirty }
  readonly property bool unsaved: editing && draft.dirty
  property bool resume: false       // the panel reopened on a draft
  property int band: 0
  property bool deleteArmed: false
  readonly property bool editing: draft !== null
  readonly property var selectedBand: editing && band < draft.bands.length && !draft.bands[band].spare ? draft.bands[band] : null
  readonly property int filterCount: editing ? draft.bands.filter(function(b) { return !b.spare }).length : 0
  readonly property var draftCurve: editing ? Eq.curve(draft.bands, 97) : []
  // The level that keeps a curve as loud as the other presets, short of clipping.
  readonly property real draftRoom: editing ? -Math.max(0, Math.max.apply(null, draftCurve)) : 0
  function matched(bands, hp, otherwise) {
    var level = eq.levels[hp]
    if (level === null || level === undefined) return otherwise
    var c = Eq.curve(bands, 97)
    return Math.round(Math.max(-30, Math.min(level - Eq.loudness(c), -Math.max(0, Math.max.apply(null, c)))) * 100) / 100
  }
  readonly property bool tooLoud: editing && ready && eq.levels[draft.headphones] !== null
    && eq.levels[draft.headphones] - Eq.loudness(draftCurve) > draftRoom + 0.1
  // The graph grows to hold the curve, but never under a point being dragged.
  property bool dragging: false
  property real editRange: 12
  onDraggingChanged: fitEdit()
  onDraftChanged: fitEdit()
  function fitEdit() {
    if (!draft || dragging) return
    var top = peakOf([Eq.curve(draft.bands, 97)])
    draft.bands.forEach(function(b) { if (Eq.usesGain(b)) top = Math.max(top, Math.abs(b.gain)) })
    editRange = Math.max(12, Math.ceil((top + 1) / 3) * 3)
  }
  // A notch dips without limit, so dips only count down to 12 dB.
  function peakOf(curves) {
    var top = 0
    curves.forEach(function(c) { for (var i = 0; c && i < c.length; i++) top = Math.max(top, c[i], Math.min(12, -c[i])) })
    return top
  }

  function startEdit(name) {
    var p = presetNamed(name)
    if (!p || !p.user || busy) return
    if (p.name !== activeName) apply(p.name)
    hoverName = ""; cursor = -1; notice = ""; deleteArmed = false
    var bands = Eq.opened(p.bands), best = -1
    for (var i = 0; i < bands.length; i++)
      if (!bands[i].spare && (best < 0 || Math.abs(bands[i].gain) > Math.abs(bands[best].gain))) best = i
    band = Math.max(0, best)
    draft = { name: p.name, label: p.label, user: true, bands: bands, preamp: p.preamp, headphones: p.headphones, dirty: false }
  }
  function setBand(changes) {
    if (!selectedBand) return
    var b = Object.assign({}, selectedBand, changes)
    b.frequency = Math.round(Math.max(20, Math.min(20000, b.frequency)))
    b.gain = Math.round(Math.max(-24, Math.min(20, b.gain)) * 10) / 10
    b.q = Math.round(Math.max(0.1, Math.min(10, b.q)) * 100) / 100
    var bands = draft.bands.slice()
    bands[band] = b
    deleteArmed = false
    peq("band" + band, bandCommand(band, b))
    setDraft({ bands: bands })
  }
  // Another type, or on and off: these can need a different slot.
  function changeBand(changes) {
    if (!selectedBand) return
    var b = Object.assign({}, selectedBand, changes), kind = Eq.slotOf(selectedBand)
    if (Eq.slotOf(b) === kind) { setBand(changes); return }
    var bands = draft.bands.slice()
    bands[band] = Eq.spare(kind)
    putBand(bands, b, band)
  }
  function addBand(frequency, gain) {
    if (!editing) return
    putBand(draft.bands, { enabled: true, type: "bell", frequency: Math.round(frequency), gain: Math.round(gain * 10) / 10, q: 1 }, -1)
  }
  function putBand(bands, b, left) {
    var r = Eq.place(bands, b)
    if (!r) return
    deleteArmed = false
    if (r.rebuilt) sendBands(r.bands)
    else {
      if (left >= 0) peq("band" + left, bandCommand(left, r.bands[left]))
      peq("band" + r.index, bandCommand(r.index, r.bands[r.index]))
    }
    band = r.index
    setDraft({ bands: r.bands })
  }
  function removeBand() {
    if (!selectedBand) return
    var bands = draft.bands.slice(), at = selectedBand.frequency, next = band
    bands[band] = Eq.spare(Eq.slotOf(selectedBand))
    deleteArmed = false
    peq("band" + band, bandCommand(band, bands[band]))
    var near = Infinity
    bands.forEach(function(b, i) {
      var d = Math.abs(Math.log(b.frequency / at))
      if (!b.spare && d < near) { near = d; next = i }
    })
    band = next
    setDraft({ bands: bands })
  }
  // All of them at once, for a change of slots: the audio graph is rebuilt.
  property bool rebuilding: false
  function sendBands(bands) {
    queue = queue.filter(function(q) { return q.kind.indexOf("band") !== 0 })
    rebuilding = true
    peq("bands", ["set-bands", JSON.stringify(bands)])
  }
  function bandCommand(i, b) {
    return ["set-band", String(i + 1), String(b.enabled), b.type, String(b.frequency), String(b.gain), String(b.q)]
  }
  function setDraft(changes) {
    var d = Object.assign({}, draft, changes, { dirty: true })
    d.preamp = matched(d.bands, d.headphones, d.preamp)
    if (d.preamp !== draft.preamp) peq("preamp", ["set-preamp", String(d.preamp)])
    draft = d
  }
  // Back on a draft: if something else was played meanwhile, play it again.
  function resumeEdit() {
    var saved = editing ? presetNamed(draft.name) : null
    if (editing && !saved) { draft = null; return }
    if (!editing || activeName === "Custom") return
    sendBands(draft.bands)
    peq("preamp", ["set-preamp", String(draft.preamp)])
  }
  // Along the spectrum with left and right; louder or quieter with up and down.
  function keyBand(dx, dy) {
    if (dy && selectedBand && Eq.usesGain(selectedBand)) setBand({ gain: selectedBand.gain - dy * 0.5 })
    if (!dx) return
    var order = []
    for (var i = 0; i < draft.bands.length; i++) if (!draft.bands[i].spare) order.push(i)
    order.sort(function(a, b) { return draft.bands[a].frequency - draft.bands[b].frequency || a - b })
    if (order.length) band = order[Math.max(0, Math.min(order.length - 1, order.indexOf(band) + dx))]
  }
  function saveEdit() {
    if (!editing) return
    queue = []
    files(["save", draft.name, JSON.stringify({ bands: draft.bands, headphones: draft.headphones })])
    eq = Object.assign({}, eq, { preset: draft.name, curve: draftCurve, preamp: draft.preamp })
    landOn = ""
    draft = null
    focusKeys()
  }
  function discardEdit() {
    var name = draft.name
    queue = []
    draft = null
    apply(name)
    focusKeys()
  }
  // Two deliberate clicks, so a double-click does nothing, and then an Undo.
  property real armedAt: 0
  property string deleted: ""
  Timer { interval: 4000; running: root.deleteArmed; onTriggered: root.deleteArmed = false }
  function deleteEdit() {
    if (!deleteArmed) { deleteArmed = true; armedAt = Date.now(); return }
    if (Date.now() - armedAt < 600) return
    queue = []
    deleteArmed = false
    files(["delete", draft.name])
    draft = null
    focusKeys()
  }
  function undoDelete() { deleted = ""; files(["restore"]) }

  // ---- Preview and cursor -----------------------------------------------

  property string hoverName: ""
  property int cursor: -1
  readonly property string cursorName: cursor >= 0 && cursor < userPresets.length ? userPresets[cursor].name : ""
  readonly property string previewName: hoverName || cursorName
  readonly property var preview: previewName && previewName !== activeName ? presetNamed(previewName) : null

  function moveCursor(dx, dy) {
    if (editing) { keyBand(dx, dy); return }
    if (dx) { stepHeadphones(dx); return }
    if (!userPresets.length) return
    hoverName = ""
    if (cursor < 0) {
      var at = 0
      for (var i = 0; i < userPresets.length; i++) if (userPresets[i].name === activeName) at = i
      cursor = at
      return
    }
    cursor = Math.max(0, Math.min(userPresets.length - 1, cursor + dy))
  }

  // ---- Lifecycle --------------------------------------------------------

  function open() { show() }
  function openFromHotkey() { show() }
  function show() {
    hoverName = ""
    cursor = -1
    renaming = ""
    naming = ""
    removing = false
    notice = ""
    deleteArmed = false
    deleted = ""
    typed = ""
    fresh = ""
    resume = unsaved
    root.controller.show()
    refresh()
  }
  function close() {
    hoverName = ""; renaming = ""; naming = ""
    if (editing && !unsaved) draft = null
    root.controller.hide()
  }
  // Esc leaves an untouched edit for the list, and otherwise closes the panel.
  function back() { if (removing) removing = false; else if (editing && !unsaved) { draft = null; focusKeys() } else close() }
  function toggle() { if (root.opened) close(); else show() }
  function switchPanel(direction) {
    if (root.bar && typeof root.bar.switchPanelFrom === "function")
      return root.bar.switchPanelFrom(root.barIdentity, direction)
    return false
  }

  ShellIpc {
    target: root.ipcTarget
    function open(): void { root.show() }
    function close(): void { root.close() }
    function show(): void { root.show() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): void { root.refresh() }
  }

  // ---- View -------------------------------------------------------------

  readonly property color fg: root.bar ? root.bar.foreground : Commons.Color.foreground
  readonly property color dim: Qt.darker(fg, 1.4)          // PanelHero's dim
  readonly property color accent: Commons.Color.accent
  // The theme's warning colour, lifted towards the text so it reads on a row.
  readonly property color urgentColor: {
    var u = root.bar ? root.bar.urgent : Commons.Color.urgent
    return Qt.rgba((u.r + fg.r) / 2, (u.g + fg.g) / 2, (u.b + fg.b) / 2, 1)
  }
  readonly property string family: root.bar ? root.bar.fontFamily : Style.font.family

  readonly property int gutter: Style.spacing.rowPaddingX
  readonly property int cardGap: Style.spacing.md
  readonly property int panelWidth: Style.space(460)

  // Card fills, as the world clock mixes them.
  function fill(amount) {
    var a = Commons.Color.popups.background, b = fg
    return Qt.rgba(a.r + (b.r - a.r) * amount, a.g + (b.g - a.g) * amount, a.b + (b.b - a.b) * amount, 1)
  }
  readonly property real fillRest: 0.07
  readonly property real fillLift: 0.05
  readonly property real fillPicked: 0.15

  // "−5.0", "+1.2", "0.0": a real minus sign, the language's decimals.
  function db(v) {
    var n = Number(v) || 0
    var s = Commons.I18n.formatNumber(Math.abs(n), 1)
    return n < -0.05 ? "−" + s : n > 0.05 ? "+" + s : s
  }

  // Small curves are drawn as large as their list allows, so they tell apart.
  readonly property real userRange: Math.max(3, peakOf(userPresets.map(function(p) { return p.curve })))
  readonly property real graphRange: Math.max(9, Math.ceil(peakOf(userPresets.map(function(p) { return p.curve }).concat(ready ? [eq.curve] : [])) / 3) * 3)
  // The longest list sets the height, so changing headphones moves nothing.
  readonly property int listRows: {
    var n = {}, top = 1
    presets.forEach(function(p) { if (p.user) top = Math.max(top, n[p.headphones] = (n[p.headphones] || 0) + 1) })
    return top
  }

  // Rows that fit on the screen beside everything else.
  readonly property int rowsFit: Math.max(6, Math.floor(((panel.availableCardHeight || 1000)
    - Style.space(deleted !== "" || notice !== "" ? 415 : 365)) / (Style.space(38) + cardGap)))
  readonly property int userShown: Math.min(listRows, rowsFit)

  readonly property string barTooltip: unsaved ? strings.t("bar.unsaved").arg(titleOf(draft)) : ready ? strings.t(eqOn ? "bar.on" : "bar.off").arg(heroTitle) : ""

  readonly property string meta: {
    if (!ready) return ""
    if (slow && (!editing || rebuilding)) return strings.t("meta.applying")
    if (editing) return strings.t(!eqOn ? "meta.editingOff" : tooLoud ? "meta.editingLoud" : unsaved ? "meta.editingUnsaved" : "meta.editing")
    if (!eq.enabled) return strings.t("meta.off")
    if (!eq.live) return strings.t("meta.offline")
    return strings.t(eq.clipping ? "meta.clipping" : "meta.on").arg(db(eq.preamp)).arg(db(eq.peak))
  }

  component Label: Text {
    textFormat: Text.PlainText
    color: root.fg
    font.family: root.family
    font.pixelSize: Style.font.body
    elide: Text.ElideRight
  }

  // Shortcuts, with each [key] a little brighter. One that's a letter of its
  // label is underlined in place.
  component Shortcuts: Label {
    property string keys: ""
    width: parent ? parent.width : 0
    textFormat: Text.StyledText
    text: keys.replace(/\[([^\]]+)\](?=(\S?))/g, function(all, key, next) {
      var bright = "<font color=\"" + root.fg + "\">" + key + "</font>"
      return next ? "<u>" + bright + "</u>" : bright
    }).replace(/\n/g, "<br>")
    color: root.dim
    font.pixelSize: Style.font.caption
    lineHeight: 1.3
    Accessible.name: keys.replace(/[\[\]]/g, "")
  }

  // A small mark that explains itself on hover.
  component Hint: Text {
    id: hint
    property string tip: ""
    property bool pinned: false      // shown for the keyboard, without the pointer
    textFormat: Text.PlainText
    font.family: root.family
    font.pixelSize: Style.font.icon
    HoverHandler { id: hintHover }
    PanelToolTip { visible: (hintHover.hovered || hint.pinned) && hint.tip !== ""; text: hint.tip; fontFamily: root.family; delay: 150 }
    Accessible.role: Accessible.StaticText
    Accessible.name: tip
  }

  component PresetRow: Rectangle {
    id: card
    required property var preset
    readonly property bool active: preset.name === root.activeName
    readonly property bool hot: cardHover.hovered || root.cursorName === preset.name
    readonly property bool renaming: root.renaming === preset.name

    width: parent ? parent.width : 0
    height: Style.space(38)
    radius: Style.cornerRadius
    // As the world clock picks a city: brightest when chosen, a lift on hover.
    color: root.fill(active ? root.fillPicked : hot ? root.fillRest + root.fillLift : root.fillRest)
    // The keyboard cursor, so it shows on the current preset too.
    border.width: root.cursorName === preset.name ? 1 : 0
    border.color: root.accent

    HoverHandler {
      id: cardHover
      onHoveredChanged: {
        if (hovered) { root.hoverName = card.preset.name; root.cursor = -1 }
        else if (root.hoverName === card.preset.name) root.hoverName = ""
      }
    }
    MouseArea {
      anchors.fill: parent
      enabled: !card.renaming
      cursorShape: Qt.PointingHandCursor
      onClicked: root.apply(card.preset.name)
    }

    readonly property bool off: preset.user && (preset.off !== 0 || preset.gap)

    Label {
      id: nameLabel
      visible: !card.renaming
      anchors.left: parent.left
      anchors.leftMargin: root.gutter
      width: Math.min(implicitWidth, actions.x - root.gutter - Style.spacing.lg - (card.off ? mark.width + Style.spacing.lg : 0))
      anchors.verticalCenter: parent.verticalCenter
      text: card.preset.label
      font.bold: card.active
    }

    Hint {
      id: mark
      visible: card.off && !card.renaming
      anchors.left: nameLabel.right
      anchors.leftMargin: Style.spacing.lg
      anchors.verticalCenter: parent.verticalCenter
      text: "󰀦"
      color: root.urgentColor
      tip: card.off ? root.offText(card.preset) : ""
      pinned: card.off && root.opened && root.cursorName === card.preset.name
    }

    Loader {
      active: card.renaming
      anchors.left: parent.left
      anchors.leftMargin: Style.spacing.xs
      anchors.right: mini.left
      anchors.rightMargin: Style.spacing.lg
      anchors.verticalCenter: parent.verticalCenter
      sourceComponent: TextField {
        foreground: root.fg
        accent: root.accent
        font.family: root.family
        maximumLength: 60
        text: root.typed || card.preset.label
        Accessible.name: strings.t("row.rename")
        Component.onCompleted: Qt.callLater(function() { forceActiveFocus(); selectAll() })
        onAccepted: root.endRename(text)
        Keys.onEscapePressed: root.endRename("", true)
      }
    }

    Row {
      id: actions
      anchors.right: mini.left
      anchors.rightMargin: Style.spacing.lg
      anchors.verticalCenter: parent.verticalCenter
      visible: card.preset.user && !card.renaming
      opacity: card.hot || card.active ? 1 : 0
      PanelActionButton {
        iconText: "󰆏"
        tooltipText: strings.t("row.copy")
        foreground: root.dim
        hoverColor: root.fg
        fontFamily: root.family
        onClicked: root.duplicate(card.preset.name)
      }
      PanelActionButton {
        iconText: "󰗧"
        tooltipText: strings.t("row.rename")
        foreground: root.dim
        hoverColor: root.fg
        fontFamily: root.family
        onClicked: root.startRename(card.preset.name)
      }
      PanelActionButton {
        iconText: "󰏫"
        tooltipText: strings.t("row.edit")
        foreground: root.dim
        hoverColor: root.fg
        fontFamily: root.family
        onClicked: root.startEdit(card.preset.name)
      }
    }

    Curve {
      id: mini
      anchors.right: parent.right
      anchors.rightMargin: root.gutter
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(72)
      height: Style.space(24)
      range: root.userRange
      values: card.preset.curve
      foreground: root.fg
      lineColor: card.active && root.eqOn ? root.accent : card.hot ? root.fg : root.dim
      lineWidth: 1.25
    }

    Accessible.role: Accessible.Button
    Accessible.name: preset.label
  }

  // A list of presets that scrolls once it's longer than its share of the screen,
  // cutting a row in half to show there's more.
  component PresetList: Flickable {
    id: list
    property var rows: []
    property int shown: rows.length
    property int held: rows.length   // rows to keep room for
    readonly property real pitch: Style.space(38) + root.cardGap
    width: parent ? parent.width : 0
    implicitHeight: held > shown ? (shown - 0.5) * pitch : held * pitch - root.cardGap
    height: implicitHeight
    contentHeight: rows.length * pitch - root.cardGap
    interactive: contentHeight > height
    boundsBehavior: Flickable.StopAtBounds
    clip: interactive
    function reveal(i) {
      if (i < 0 || i >= rows.length) return
      contentY = Math.max(0, Math.min(i * pitch, Math.max(contentY, (i + 1) * pitch - root.cardGap - height)))
    }
    Connections {
      target: root
      function onCursorChanged() { list.reveal(root.cursor) }
      function onRenamingChanged() { for (var i = 0; i < list.rows.length; i++) if (list.rows[i].name === root.renaming) list.reveal(i) }
    }
    Column {
      width: list.width
      spacing: root.cardGap
      Repeater {
        model: list.rows
        PresetRow { required property var modelData; preset: modelData }
      }
    }
  }

  component ActionButton: Button {
    // One height, with or without an icon.
    implicitHeight: Style.space(30)
    foreground: root.fg
    fontFamily: root.family
    fontSize: Style.font.bodySmall
    bordered: true
    opacity: enabled ? 1 : 0.5
    Accessible.role: Accessible.Button
    Accessible.name: text
  }

  // A typed value: Enter or leaving the field sets it, the wheel nudges it.
  component ValueField: Column {
    id: value
    property string label: ""
    property real number: 0
    property int decimals: 1
    property real step: 0.1
    property bool signed: false      // "+4.5", as on the graph
    signal changed(real v)
    signal tabbed(int direction)
    readonly property real fieldHeight: field.height
    function take() { field.forceActiveFocus(); field.selectAll() }
    function shown() {
      var s = Math.abs(number).toFixed(decimals)
      return Number(s) === 0 ? s : number < 0 ? "−" + s : signed ? "+" + s : s
    }
    function show() { if (!field.activeFocus) field.text = shown() }
    onNumberChanged: show()
    Component.onCompleted: show()
    spacing: Style.spacing.labelGap
    opacity: enabled ? 1 : 0.4
    Label { text: value.label; color: root.dim; font.pixelSize: Style.font.caption; width: parent.width }
    TextField {
      id: field
      width: parent.width
      foreground: root.fg
      accent: root.accent
      font.family: root.family
      Accessible.name: value.label
      function commit() {
        var v = parseFloat(text.replace(",", ".").replace("\u2212", "-"))
        if (!isNaN(v) && Math.abs(v - value.number) > 1e-6) value.changed(v)
      }
      onAccepted: { commit(); root.focusKeys() }
      Keys.onTabPressed: value.tabbed(1)
      Keys.onBacktabPressed: value.tabbed(-1)
      Keys.onEscapePressed: { text = value.shown(); root.focusKeys() }
      onActiveFocusChanged: if (!activeFocus) { commit(); value.show() }
      WheelHandler { onWheel: function(e) { value.changed(value.number + (e.angleDelta.y > 0 ? 1 : -1) * value.step) } }
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.barIdentity
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(root.panelWidth)
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      implicitHeight: body.implicitHeight
      anchors.fill: parent
      onCloseRequested: root.back()
      onTabRequested: function(direction) {
        if (root.editing) fields.focusFrom(direction > 0 ? 0 : 4, direction)
        else root.switchPanel(direction)
      }
      onMoveRequested: function(dx, dy) { root.moveCursor(dx, dy) }
      // A text field has the keys while it's being typed in.
      blocked: root.renaming !== "" || (Window.activeFocusItem !== null && Window.activeFocusItem !== this)
      onReturnRequested: if (root.editing) root.saveEdit()
      onDeleteRequested: if (root.editing) root.removeBand()
      onActivateRequested: {
        if (root.editing) { if (root.selectedBand) root.changeBand({ enabled: !root.selectedBand.enabled }) }
        else if (root.cursorName) root.apply(root.cursorName)
      }
      onTextKey: function(text, modifiers) {
        var k = text.toLowerCase(), name = root.previewName || root.activeName
        if (k === "o") root.setEnabled(!root.eqOn)
        if (root.editing) {
          if (k === "+" || k === "=") root.addBand(Eq.gap(root.draft.bands), 0)
          else if (k === "t" && root.selectedBand) typeField.open()
          return
        }
        if (k === "r") root.startRename(name)
        else if (k === "e") root.startEdit(name)
        else if (k === "d") root.duplicate(name)
        else if (k === "p") root.flip()
        else if (k === "n") root.newPreset()
        else if (k === "i") root.importPreset()
        else if (k === "m") root.matchLevels()
      }

      Column {
        id: body
        width: parent.width
        spacing: Style.spacing.panelGap

        Label {
          visible: !root.eq
          text: strings.t("loading")
          color: root.dim
        }

        Label {
          visible: !!root.eq && !root.ready
          width: parent.width
          wrapMode: Text.WordWrap
          elide: Text.ElideNone
          color: root.urgentColor
          text: !root.eq || root.ready ? ""
            : root.eq.error === "no-backend" ? strings.t("error.no-backend")
            : root.eq.error === "status" ? strings.t("error.status").arg(root.eq.detail || "")
            : strings.t("error.unknown")
        }

        // PanelHero's geometry and type (display icon, 14px gap, bold
        // title-size name, bold caption meta, trailing switch), drawn here
        // because PanelHero uppercases its meta and "dB" must stay "dB".
        Item {
          visible: root.ready
          width: parent.width
          implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight, heroSwitch.implicitHeight)

          Text {
            id: heroIcon
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: "󰋍"
            color: root.eqOn ? root.accent : root.dim
            font.family: root.family
            font.pixelSize: Style.font.display
          }

          Column {
            id: heroLabels
            anchors.left: heroIcon.right
            anchors.leftMargin: Style.space(14)
            anchors.right: heroSwitch.left
            anchors.rightMargin: Style.space(12)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)
            Label {
              width: parent.width
              text: root.editing ? root.titleOf(root.draft) : root.heroTitle
              color: root.eqOn ? root.accent : root.fg
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideMiddle
            }
            Label {
              width: parent.width
              text: root.meta
              color: root.eqOn && (root.editing ? root.tooLoud : root.eq.clipping) ? root.urgentColor : root.dim
              font.pixelSize: Style.font.caption
              font.bold: true
            }
          }

          // The kit's ToggleSwitch, in the highlight colour when on: themes
          // decide the kit's "on" colour, and most leave it the text colour.
          BorderSurface {
            id: heroSwitch
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            implicitHeight: Math.max(22, Math.round(Style.spacing.controlHeight * 0.55))
            implicitWidth: Math.round(implicitHeight * 1.9)
            radius: Style.cornerRadius > 0 ? height / 2 : 0
            color: root.eqOn ? Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.3) : "transparent"
            borderSpec: Border.flat(root.eqOn || switchMouse.containsMouse ? root.accent : root.dim, 1)
            Rectangle {
              readonly property int inset: Math.round((parent.height - height) / 2)
              width: Math.round(parent.height * 0.64)
              height: width
              radius: Style.cornerRadius > 0 ? height / 2 : 0
              anchors.verticalCenter: parent.verticalCenter
              x: root.eqOn !== parent.LayoutMirroring.enabled ? parent.width - width - inset : inset
              color: root.eqOn ? root.accent : root.dim
              Behavior on x { NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }
            }
            MouseArea {
              id: switchMouse
              anchors.fill: parent
              anchors.margins: -Style.space(6)
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.setEnabled(!root.eqOn)
            }
            Accessible.role: Accessible.CheckBox
            Accessible.checked: root.eqOn
            Accessible.name: strings.t(root.eqOn ? "switch.on" : "switch.off")
          }
        }

        Label {
          visible: root.notice !== ""
          width: parent.width
          wrapMode: Text.WordWrap
          elide: Text.ElideNone
          color: root.urgentColor
          text: root.notice
        }

        Item {
          visible: root.deleted !== "" && !root.editing
          width: parent.width
          implicitHeight: undoButton.implicitHeight
          Label {
            anchors.left: parent.left
            anchors.right: undoButton.left
            anchors.rightMargin: Style.spacing.lg
            anchors.verticalCenter: parent.verticalCenter
            text: strings.t("deleted.note").arg(root.deleted)
          }
          ActionButton {
            id: undoButton
            anchors.right: parent.right
            text: strings.t("deleted.undo")
            onClicked: root.undoDelete()
          }
        }

        Column {
          visible: root.ready && !root.editing
          width: parent.width
          spacing: Style.spacing.lg

          // Which headphones.
          Flow {
            visible: root.naming === "" && !root.removing
            width: parent.width
            spacing: Style.spacing.md
            Repeater {
              model: root.ready ? root.eq.headphones : []
              Button {
                required property string modelData
                text: modelData
                implicitHeight: Style.space(30)
                selected: modelData === root.headphones
                bordered: true
                foreground: root.fg
                fontFamily: root.family
                onClicked: root.selectHeadphones(modelData)
                Accessible.role: Accessible.RadioButton
                Accessible.name: modelData
              }
            }
            Row {
              // Centred on the buttons beside it.
              topPadding: Math.max(0, Math.round((newButton.implicitHeight - addHeadphones.implicitHeight) / 2))
              PanelActionButton {
                id: addHeadphones
                iconText: "󰐕"
                tooltipText: strings.t("hp.add")
                foreground: root.dim
                hoverColor: root.fg
                fontFamily: root.family
                onClicked: root.naming = "hp-add"
              }
              PanelActionButton {
                iconText: "󰗧"
                tooltipText: strings.t("hp.rename")
                foreground: root.dim
                hoverColor: root.fg
                fontFamily: root.family
                onClicked: root.naming = "hp-rename"
              }
              PanelActionButton {
                iconText: "󰩺"
                tooltipText: strings.t("hp.remove")
                foreground: root.dim
                hoverColor: root.urgentColor
                fontFamily: root.family
                onClicked: root.removing = true
              }
            }
          }
          Item {
            visible: root.removing
            width: parent.width
            implicitHeight: removeButtons.implicitHeight
            Label {
              anchors.left: parent.left
              anchors.right: removeButtons.left
              anchors.rightMargin: Style.spacing.lg
              anchors.verticalCenter: parent.verticalCenter
              text: root.userPresets.length === 0 ? strings.t("hp.removeEmpty").arg(root.headphones)
                : strings.tn("hp.removeSure", root.userPresets.length).arg(root.headphones).arg(Commons.I18n.formatNumber(root.userPresets.length))
            }
            Row {
              id: removeButtons
              anchors.right: parent.right
              spacing: Style.spacing.md
              ActionButton { text: strings.t("edit.discard"); onClicked: root.removing = false }
              ActionButton { text: strings.t("hp.removeButton"); foreground: root.urgentColor; onClicked: root.removeHeadphones() }
            }
          }
          Loader {
            active: root.naming !== ""
            visible: active
            width: parent.width
            sourceComponent: TextField {
              implicitHeight: Style.space(30)
              foreground: root.fg
              accent: root.accent
              font.family: root.family
              maximumLength: 40
              placeholderText: strings.t("hp.placeholder")
              text: root.typed || (root.naming === "hp-add" ? "" : root.naming === "import" && root.eq.models[root.headphones] || root.headphones)
              onTextChanged: root.query = text
              Keys.onDownPressed: root.pick = Math.min(root.found.length - 1, root.pick + 1)
              Keys.onUpPressed: root.pick = Math.max(root.naming === "import" ? 0 : -1, root.pick - 1)
              Accessible.name: placeholderText
              Component.onCompleted: Qt.callLater(function() { forceActiveFocus(); selectAll() })
              onAccepted: if (root.found[root.pick]) root.takeAutoeq(root.found[root.pick]); else if (root.naming !== "import") root.endNaming(text)
              Keys.onEscapePressed: root.endNaming("")
            }
          }

          Item {
            width: parent.width
            implicitHeight: Math.max(userList.implicitHeight, root.searching ? root.suggestions * (Style.space(38) + root.cardGap) - root.cardGap : 0)
            // In place of the presets while searching.
            Flickable {
              id: hits
              readonly property real pitch: Style.space(38) + root.cardGap
              visible: root.searching
              width: parent.width
              // Half a row shows there's more.
              readonly property int room: Math.floor((parent.height + root.cardGap) / pitch + 0.01)
              height: (root.found.length > room ? room - 0.5 : room) * pitch - (root.found.length > room ? 0 : root.cardGap)
              contentHeight: root.found.length * pitch - root.cardGap
              interactive: contentHeight > height
              boundsBehavior: Flickable.StopAtBounds
              clip: interactive
              Connections {
                target: root
                function onFoundChanged() { hits.contentY = 0 }
                function onPickChanged() {
                  if (root.pick >= 0) hits.contentY = Math.max(0, Math.min(root.pick * hits.pitch, Math.max(hits.contentY, (root.pick + 1) * hits.pitch - root.cardGap - hits.height)))
                }
              }
              Column {
                width: hits.width
                spacing: root.cardGap
                Repeater {
                  model: root.found
                  Rectangle {
                    id: hit
                    required property var modelData
                    required property int index
                    readonly property bool importing: root.naming === "import"
                    width: parent.width
                    height: Style.space(38)
                    radius: Style.cornerRadius
                    color: root.fill(hitHover.hovered ? root.fillRest + root.fillLift : root.fillRest)
                    border.width: root.pick === index ? 1 : 0
                    border.color: root.accent
                    HoverHandler { id: hitHover; cursorShape: Qt.PointingHandCursor }
                    TapHandler { onTapped: root.takeAutoeq(hit.modelData) }
                    // What tells them apart comes first: the model, or who measured it.
                    Label {
                      id: hitName
                      anchors.left: parent.left
                      anchors.leftMargin: root.gutter
                      anchors.right: source.left
                      anchors.rightMargin: Style.spacing.lg
                      anchors.verticalCenter: parent.verticalCenter
                      text: !hit.importing ? hit.modelData.name : hit.modelData.source ? strings.t("autoeq.by").arg(hit.modelData.source) : "AutoEQ"
                    }
                    Label {
                      id: source
                      anchors.right: parent.right
                      anchors.rightMargin: root.gutter
                      anchors.verticalCenter: parent.verticalCenter
                      width: Math.min(implicitWidth, parent.width * 0.65)
                      text: !hit.importing ? strings.tn("autoeq.count", hit.modelData.count).arg(Commons.I18n.formatNumber(hit.modelData.count))
                        : root.added(hit.modelData) ? strings.t("autoeq.added") : hit.modelData.name
                      color: root.dim
                      font.pixelSize: Style.font.bodySmall
                    }
                    Accessible.role: Accessible.Button
                    Accessible.name: hitName.text + ", " + source.text
                  }
                }
              }
            }
            Label {
              visible: root.searching && root.found.length === 0
              anchors.centerIn: parent
              width: parent.width
              horizontalAlignment: Text.AlignHCenter
              wrapMode: Text.WordWrap
              elide: Text.ElideNone
              color: root.dim
              text: root.autoeqError || strings.t(root.autoeq ? "autoeq.none" : "autoeq.loading")
            }
            Label {
              visible: root.userPresets.length === 0 && !root.searching
              anchors.centerIn: parent
              width: parent.width
              horizontalAlignment: Text.AlignHCenter
              wrapMode: Text.WordWrap
              elide: Text.ElideNone
              text: root.eqOn ? strings.t("hp.emptyOn").arg(root.heroTitle) : strings.t("hp.empty")
              color: root.dim
            }
            PresetList { id: userList; visible: !root.searching; rows: root.userPresets; held: root.listRows; shown: root.userShown }
          }

          // Under the list: add to it, and put it right when it's out of balance.
          Item {
            visible: root.naming !== ""
            width: parent.width
            implicitHeight: newButton.implicitHeight
            ActionButton {
              enabled: root.naming === "import" || root.query.trim() !== ""
              text: strings.t(root.naming === "import" ? "import.paste" : root.naming === "hp-rename" ? "hp.renameButton" : "hp.addPlain")
              tooltipText: root.naming === "import" ? strings.t("import.pasteTip") : ""
              onClicked: if (root.naming === "import") root.paste(); else root.endNaming(root.query)
            }
            ActionButton {
              anchors.right: parent.right
              text: strings.t("edit.discard")
              onClicked: root.endNaming("")
            }
          }
          Item {
            visible: root.naming === ""
            width: parent.width
            implicitHeight: newButton.implicitHeight
            ActionButton {
              id: newButton
              text: strings.t("new.button")
              iconText: "󰐕"
              tooltipText: strings.t("new.tip")
              onClicked: root.newPreset()
            }
            ActionButton {
              anchors.left: newButton.right
              anchors.leftMargin: Style.spacing.md
              text: strings.t("import.button")
              iconText: "󰋺"
              tooltipText: strings.t("import.tip")
              onClicked: root.importPreset()
            }
            Row {
              visible: root.offCount > 0
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.spacing.lg
              Label {
                anchors.verticalCenter: parent.verticalCenter
                text: strings.tn("match.count", root.offCount).arg(Commons.I18n.formatNumber(root.offCount))
                color: root.dim
                font.pixelSize: Style.font.bodySmall
              }
              Hint {
                anchors.verticalCenter: parent.verticalCenter
                text: "󰋽"
                color: root.dim
                tip: strings.t("match.help")
              }
              ActionButton { text: strings.t("match.button"); onClicked: root.matchLevels() }
            }
          }
        }

        // The curve: a previewed preset over the current one, or the draft
        // over what's saved, with a point per band to drag.
        Item {
          id: graph
          visible: root.ready
          width: parent.width
          height: Style.space(root.editing ? 220 : 150) + legend.height
          readonly property var saved: root.editing ? root.presetNamed(root.draft.name) : null
          readonly property bool comparing: root.editing || !!root.preview

          Curve {
            id: plot
            anchors.fill: parent
            grid: true
            range: root.editing ? root.editRange : root.graphRange
            headroom: legend.height
            fontFamily: root.family
            foreground: root.fg
            values: root.editing ? root.draftCurve : root.preview ? root.preview.curve : root.ready ? root.eq.curve : []
            compare: root.editing ? (graph.saved ? graph.saved.curve : null) : root.preview && root.ready ? root.eq.curve : null
            extra: root.editing && root.selectedBand ? Eq.curve([root.selectedBand], 97) : null
            lineColor: root.eqOn || root.preview || root.editing ? root.accent : root.dim
            lineWidth: 2
          }

          Row {
            id: legend
            opacity: graph.comparing ? 1 : 0
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.rightMargin: Style.space(4)
            spacing: Style.spacing.xxl
            Label {
              text: "━ " + (root.editing ? strings.t(root.unsaved ? "legend.edited" : "legend.saved") : root.preview ? root.preview.label : "")
              color: root.accent
              font.pixelSize: Style.font.caption
              font.bold: true
            }
            Label {
              visible: root.editing
              text: "─ " + strings.t("legend.point")
              color: root.accent
              font.pixelSize: Style.font.caption
              font.bold: true
            }
            Label {
              visible: !root.editing || root.unsaved
              text: "━ " + strings.t(root.editing ? "legend.saved" : "legend.current")
              color: root.dim
              font.pixelSize: Style.font.caption
              font.bold: true
            }
          }

          Repeater {
            model: root.editing ? root.draft.bands.length : 0
            Rectangle {
              required property int index
              readonly property var b: root.editing ? root.draft.bands[index] : null
              readonly property bool picked: index === root.band
              readonly property bool idle: !!b && !picked && (!b.enabled || (Eq.usesGain(b) && b.gain === 0))
              visible: !!b && !b.spare
              // Filters that do nothing yet are smaller; switched-off ones are hollow.
              width: Style.space(picked ? 13 : idle ? 7 : 9)
              height: width
              radius: width / 2
              x: b ? plot.xOf(b.frequency) - width / 2 : 0
              y: b ? plot.yOf(Eq.usesGain(b) ? b.gain : 0) - height / 2 : 0
              readonly property color ink: picked ? root.accent : root.fill(0.5)
              color: b && b.enabled ? ink : Commons.Color.popups.background
              border.width: Math.max(1, Style.space(2))
              border.color: b && b.enabled ? Commons.Color.popups.background : ink
            }
          }

          MouseArea {
            anchors.fill: parent
            enabled: root.editing
            visible: root.editing
            preventStealing: true
            cursorShape: Qt.PointingHandCursor
            property bool held: false
            onPressed: function(m) {
              root.focusKeys()
              var best = -1, near = Style.space(18)
              for (var i = 0; i < root.draft.bands.length; i++) {
                var b = root.draft.bands[i]
                if (b.spare) continue
                var d = Math.hypot(m.x - plot.xOf(b.frequency), m.y - plot.yOf(Eq.usesGain(b) ? b.gain : 0))
                if (d < near) { near = d; best = i }
              }
              held = best >= 0
              root.dragging = held
              if (held) root.band = best
            }
            onPositionChanged: function(m) {
              if (held) root.setBand(Eq.usesGain(root.selectedBand)
                ? { frequency: plot.freqAt(m.x), gain: plot.dbAt(m.y) } : { frequency: plot.freqAt(m.x) })
            }
            onDoubleClicked: function(m) { if (!held) root.addBand(plot.freqAt(m.x), plot.dbAt(m.y)) }
            onReleased: { held = false; root.dragging = false }
            onCanceled: { held = false; root.dragging = false }
            onWheel: function(w) { if (root.selectedBand) root.setBand({ q: root.selectedBand.q * (w.angleDelta.y > 0 ? 1.08 : 1 / 1.08) }) }
          }
        }

        Shortcuts {
          // As tall as its longest, so the panel doesn't jump.
          property real tallest: 0
          onImplicitHeightChanged: tallest = Math.max(tallest, implicitHeight)
          height: tallest
          visible: root.ready && !root.editing
          keys: strings.t(root.removing ? "keys.remove" : root.naming === "" ? "keys.list" : root.naming === "hp-rename" ? "keys.rename" : "keys.search")
        }

        Row {
          id: fields
          visible: root.editing
          width: parent.width
          spacing: Style.spacing.lg
          // The type's column is wider, to fit its longest name.
          readonly property real typeCell: Style.space(144)
          readonly property real cell: (width - typeCell - spacing * 3) / 3
          // Tab steps through the fields and back to the graph's keys.
          function focusFrom(from, direction) {
            for (var i = from + direction; i > 0 && i < 4; i += direction)
              if (children[i].enabled) { children[i].take(); return }
            root.focusKeys()
          }
          Column {
            width: fields.typeCell
            spacing: Style.spacing.labelGap
            enabled: !!root.selectedBand
            opacity: enabled ? 1 : 0.4
            Label { text: strings.t("edit.type"); color: root.dim; font.pixelSize: Style.font.caption; width: parent.width }
            Dropdown {
              id: typeField
              width: parent.width
              showLabel: false
              rowHeight: frequencyField.fieldHeight
              foreground: root.fg
              accent: root.accent
              fontFamily: root.family
              value: root.selectedBand ? root.selectedBand.type : ""
              options: Eq.KINDS.map(function(k) { return { value: k, label: strings.t("type." + k) } })
              onChanged: function(v) { if (root.selectedBand && v !== root.selectedBand.type) root.changeBand({ type: v }) }
              onPopupOpenChanged: if (!popupOpen) root.focusKeys()
              Accessible.name: strings.t("edit.type")
            }
          }
          ValueField {
            id: frequencyField
            enabled: !!root.selectedBand
            width: fields.cell; label: strings.t("edit.frequency"); decimals: 0; step: 10
            number: root.selectedBand ? root.selectedBand.frequency : 0
            onChanged: function(v) { root.setBand({ frequency: v }) }
            onTabbed: function(direction) { fields.focusFrom(1, direction) }
          }
          ValueField {
            width: fields.cell; label: strings.t("edit.gain"); signed: true
            enabled: !!root.selectedBand && Eq.usesGain(root.selectedBand)
            number: root.selectedBand ? root.selectedBand.gain : 0
            onChanged: function(v) { root.setBand({ gain: v }) }
            onTabbed: function(direction) { fields.focusFrom(2, direction) }
          }
          ValueField {
            enabled: !!root.selectedBand
            width: fields.cell; label: strings.t("edit.q"); decimals: 2; step: 0.05
            number: root.selectedBand ? root.selectedBand.q : 0
            onChanged: function(v) { root.setBand({ q: v }) }
            onTabbed: function(direction) { fields.focusFrom(3, direction) }
          }
        }

        Item {
          visible: root.editing
          width: parent.width
          implicitHeight: addButton.implicitHeight
          ActionButton {
            id: addButton
            text: strings.t("band.add")
            iconText: "󰐕"
            tooltipText: strings.t("band.addTip")
            enabled: root.filterCount < Eq.SLOTS
            onClicked: root.addBand(Eq.gap(root.draft.bands), 0)
          }
          Row {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.spacing.md
            ActionButton {
              text: strings.t(root.selectedBand && !root.selectedBand.enabled ? "band.on" : "band.off")
              tooltipText: strings.t("band.offTip")
              enabled: !!root.selectedBand
              onClicked: root.changeBand({ enabled: !root.selectedBand.enabled })
            }
            ActionButton {
              text: strings.t("band.remove")
              tooltipText: strings.t("band.removeTip")
              enabled: !!root.selectedBand
              onClicked: root.removeBand()
            }
          }
        }

        // Whose preset this is; another choice moves it there on Save.
        Column {
          visible: root.editing && root.eq.headphones.length > 1
          width: parent.width
          spacing: Style.spacing.labelGap
          Label { text: strings.t("hp.move"); color: root.dim; font.pixelSize: Style.font.caption }
          Flow {
            width: parent.width
            spacing: Style.spacing.md
            Repeater {
              model: root.editing ? root.eq.headphones : []
              ActionButton {
                required property string modelData
                text: modelData
                selected: root.editing && root.draft.headphones === modelData
                onClicked: if (root.draft.headphones !== modelData) root.setDraft({ headphones: modelData })
                Accessible.role: Accessible.RadioButton
              }
            }
          }
        }

        Item {
          visible: root.editing
          width: parent.width
          implicitHeight: editButtons.implicitHeight
          ActionButton {
            text: strings.t(root.deleteArmed ? "edit.deleteSure" : "edit.delete")
            foreground: root.deleteArmed ? root.urgentColor : root.dim
            onClicked: root.deleteEdit()
          }
          Row {
            id: editButtons
            anchors.right: parent.right
            spacing: Style.spacing.md
            ActionButton { text: strings.t("edit.discard"); onClicked: root.discardEdit() }
            // Lights up once there's something to save.
            ActionButton {
              text: strings.t("edit.save")
              foreground: root.unsaved ? root.accent : root.fg
              onClicked: root.saveEdit()
            }
          }
        }

        Shortcuts {
          visible: root.editing
          keys: strings.t("keys.edit").arg(strings.t(root.unsaved ? "keys.escLater" : "keys.escBack"))
        }
      }
    }
  }
}
