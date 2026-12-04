.pragma library
// The backend's filter maths (peqctl.py, biquad_coefficients), so the curve
// follows a dragged point without a round trip.

function coefficients(b) {
  var w = 2 * Math.PI * Math.min(b.frequency, 23520) / 48000
  var s = Math.sin(w), c = Math.cos(w), al = s / (2 * b.q), a = Math.pow(10, b.gain / 40)
  if (b.type === "bell") return [1 + al * a, -2 * c, 1 - al * a, 1 + al / a, -2 * c, 1 - al / a]
  if (b.type === "low-shelf" || b.type === "high-shelf") {
    var k = b.type === "low-shelf" ? 1 : -1
    var r = 2 * Math.sqrt(a) * s / 2 * Math.sqrt(Math.max(0, (a + 1 / a) * (1 / b.q - 1) + 2))
    return [a * ((a + 1) - k * (a - 1) * c + r), k * 2 * a * ((a - 1) - k * (a + 1) * c), a * ((a + 1) - k * (a - 1) * c - r),
            (a + 1) + k * (a - 1) * c + r, -k * 2 * ((a - 1) + k * (a + 1) * c), (a + 1) + k * (a - 1) * c - r]
  }
  if (b.type === "low-pass") return [(1 - c) / 2, 1 - c, (1 - c) / 2, 1 + al, -2 * c, 1 - al]
  if (b.type === "high-pass") return [(1 + c) / 2, -(1 + c), (1 + c) / 2, 1 + al, -2 * c, 1 - al]
  if (b.type === "notch") return [1, -2 * c, 1, 1 + al, -2 * c, 1 - al]
  return [al, 0, -al, 1 + al, -2 * c, 1 - al]
}

function power(x, y, z, w) {
  var re = x + y * Math.cos(w) + z * Math.cos(2 * w), im = y * Math.sin(w) + z * Math.sin(2 * w)
  return re * re + im * im
}

// dB at `points` log-spaced frequencies, 20 Hz to 20 kHz, preamp excluded.
function curve(bands, points) {
  var on = bands.filter(function(b) { return b.enabled }).map(coefficients), out = []
  for (var i = 0; i < points; i++) {
    var w = 2 * Math.PI * 20 * Math.pow(1000, i / (points - 1)) / 48000, db = 0
    for (var j = 0; j < on.length; j++) {
      var k = on[j]
      db += 10 * Math.log(Math.max(1e-24, power(k[0], k[1], k[2], w) / power(k[3], k[4], k[5], w))) / Math.LN10
    }
    out.push(db)
  }
  return out
}

function usesGain(b) { return b.type === "bell" || b.type === "low-shelf" || b.type === "high-shelf" }

// Loudness change the bands make to pink noise, in dB: presets.py's loudness(),
// from a curve of theirs. BS.1770 K-weighting at 48 kHz.
function loudness(db) {
  var sum = 0, flat = 0
  for (var i = 0; i < db.length; i++) {
    var w = 2 * Math.PI * 20 * Math.pow(1000, i / (db.length - 1)) / 48000
    var k = power(1.53512485958697, -2.69169618940638, 1.19839281085285, w) / power(1, -1.69065929318241, 0.73248077421585, w)
          * power(1, -2, 1, w) / power(1, -1.99004745483398, 0.99007225036621, w)
    flat += k
    sum += k * Math.pow(10, db[i] / 10)
  }
  return 10 * Math.log(sum / flat) / Math.LN10
}

// ---- Filter slots ---------------------------------------------------------
//
// Every preset carries the same 16 slots (presets.py, SPARE). The spare ones are
// hidden; adding a filter, removing one or changing its type trades places with a
// spare where it can, which is heard at once instead of rebuilding the audio graph.

var SPARES = { "low-shelf": [80, 0.707], "bell": [1000, 1], "high-shelf": [10000, 0.707],
               "high-pass": [10, 0.707], "low-pass": [24000, 0.707], "notch": [24000, 10] }
var KINDS = ["low-shelf", "bell", "high-shelf", "high-pass", "low-pass", "notch"]
var SLOTS = 16

// The audio graph builds a switched-off filter as a bell.
function slotOf(b) { return b.enabled ? b.type : "bell" }
function spare(kind) {
  return { enabled: true, type: kind, frequency: SPARES[kind][0], gain: 0, q: SPARES[kind][1], spare: true }
}
function isSpare(b) {
  if (usesGain(b)) return b.gain === 0
  return b.enabled && !!SPARES[b.type] && b.frequency === SPARES[b.type][0]
}

// A preset's bands for editing. A flat one opens with points ready to grab;
// those left at 0 dB are dropped again on Save.
function opened(bands) {
  var out = bands.map(function(b) { return Object.assign({}, b, { spare: isSpare(b) }) })
  if (out.some(function(b) { return !b.spare })) return out
  var ready = { "low-shelf": [40], "bell": [80, 160, 315, 630, 1250, 2500, 5000], "high-shelf": [10000] }
  return out.map(function(b) {
    var kind = slotOf(b), at = ready[kind] || []
    return at.length ? { enabled: true, type: kind, frequency: at.shift(), gain: 0, q: kind === "bell" ? 1 : 0.707, spare: false } : b
  })
}

// Put a filter in a slot: { bands, index, rebuilt }, or null when all are used.
function place(bands, b) {
  var out = bands.slice(), kind = slotOf(b), i
  b = Object.assign({}, b, { spare: false })
  for (i = 0; i < out.length; i++)
    if (out[i].spare && slotOf(out[i]) === kind) { out[i] = b; return { bands: out, index: i, rebuilt: false } }
  if (out.length >= SLOTS) {
    var drop = -1
    for (i = 0; i < out.length; i++) if (out[i].spare && (drop < 0 || slotOf(out[i]) === "bell")) drop = i
    if (drop < 0) return null
    out.splice(drop, 1)
  }
  for (i = 0; i < out.length && KINDS.indexOf(slotOf(out[i])) <= KINDS.indexOf(kind); i++) {}
  out.splice(i, 0, b)
  return { bands: out, index: i, rebuilt: true }
}

// The middle of the widest stretch without a filter.
function gap(bands) {
  var f = [20, 20000].concat(bands.filter(function(b) { return !b.spare }).map(function(b) { return b.frequency }))
  f.sort(function(a, b) { return a - b })
  var best = 1
  for (var i = 1; i < f.length; i++) if (f[i] / f[i - 1] > f[best] / f[best - 1]) best = i
  return Math.sqrt(f[best] * f[best - 1])
}
