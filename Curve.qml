import QtQuick
import QtQuick.Shapes
import qs.Commons

// An EQ curve: dB values sampled log-evenly from 20 Hz to 20 kHz. Drawn
// small on each preset card, and large (with grid and labels) as the panel's
// graph, where `compare` lays a second curve under it for a preview.
Item {
  id: root

  property var values: []
  property var compare: null        // drawn under `values`, faint
  property var extra: null          // a third, in the line colour, faint
  property color foreground: "white"
  property color lineColor: foreground
  property real lineWidth: 1.5
  property real range: 9            // ± dB shown
  property bool grid: false
  property string fontFamily: Style.font.family

  // Room for the axis labels when the grid is on.
  readonly property real padLeft: grid ? Style.space(22) : 1
  readonly property real padBottom: grid ? Style.font.caption + Style.space(4) : 1
  property real headroom: 0          // reserved above the plot, e.g. for a legend
  readonly property real padTop: grid ? Style.space(4) + headroom : 1
  readonly property real padRight: grid ? Style.space(4) : 1

  // Plot geometry, for anything laid over the curve.
  readonly property real plotWidth: Math.max(1, width - padLeft - padRight)
  readonly property real plotHeight: Math.max(1, height - padTop - padBottom)
  function xOf(freq) { return padLeft + plotWidth * Math.log(Math.max(20, Math.min(20000, freq)) / 20) / Math.log(1000) }
  function yOf(db) { return padTop + plotHeight / 2 - Math.max(-range, Math.min(range, db)) / range * plotHeight / 2 }
  function freqAt(x) { return 20 * Math.pow(1000, Math.max(0, Math.min(1, (x - padLeft) / plotWidth))) }
  function dbAt(y) { return Math.max(-range, Math.min(range, (padTop + plotHeight / 2 - y) / (plotHeight / 2) * range)) }

  function alpha(c, a) { return Qt.rgba(c.r, c.g, c.b, a) }

  // Vector lines, not a Canvas: a Canvas is painted a frame after it appears,
  // and shows whatever was in graphics memory until then.
  function points(vals) {
    if (!vals || vals.length < 2 || width <= 0 || height <= 0) return []
    var out = []
    for (var i = 0; i < vals.length; i++)
      out.push(Qt.point(padLeft + plotWidth * i / (vals.length - 1), yOf(vals[i])))
    return out
  }

  component Rule: Rectangle { color: root.alpha(root.foreground, 0.08); width: 1; height: 1 }
  component Tick: Text {
    textFormat: Text.PlainText
    color: root.alpha(root.foreground, 0.65)
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
  }

  Repeater {
    model: root.grid ? [100, 1000, 10000] : []
    Rule {
      required property real modelData
      x: Math.round(root.xOf(modelData)); y: root.padTop
      height: root.plotHeight
    }
  }
  // Cards carry only the 0 dB line, so a flat preset still reads.
  Repeater {
    model: root.grid ? [-6, 0, 6] : [0]
    Rule {
      required property real modelData
      x: root.padLeft; y: Math.round(root.yOf(modelData))
      width: root.plotWidth
      color: root.alpha(root.foreground, !root.grid ? 0.14 : modelData === 0 ? 0.22 : 0.08)
    }
  }
  Repeater {
    model: root.grid ? [-6, 0, 6] : []
    Tick {
      required property real modelData
      text: (modelData > 0 ? "+" : modelData < 0 ? "−" : "") + Math.abs(modelData)
      x: root.padLeft - Style.space(5) - width
      y: Math.round(root.yOf(modelData) - height / 2)
    }
  }
  Repeater {
    model: root.grid ? [[20, "20"], [100, "100"], [1000, "1k"], [10000, "10k"], [20000, "20k"]] : []
    Tick {
      required property var modelData
      required property int index
      text: modelData[1]
      x: Math.round(root.xOf(modelData[0]) - (index === 0 ? 0 : index === 4 ? width : width / 2))
      y: root.height - height
    }
  }

  Shape {
    anchors.fill: parent
    preferredRendererType: Shape.CurveRenderer
    ShapePath {
      strokeColor: root.compare ? root.alpha(root.foreground, 0.5) : "transparent"
      strokeWidth: Math.max(1, root.lineWidth * 0.6)
      fillColor: "transparent"
      joinStyle: ShapePath.RoundJoin
      capStyle: ShapePath.RoundCap
      PathPolyline { path: root.points(root.compare) }
    }
    ShapePath {
      strokeColor: root.extra ? root.alpha(root.lineColor, 0.75) : "transparent"
      strokeWidth: Math.max(1, root.lineWidth * 0.6)
      fillColor: "transparent"
      joinStyle: ShapePath.RoundJoin
      capStyle: ShapePath.RoundCap
      PathPolyline { path: root.points(root.extra) }
    }
    ShapePath {
      strokeColor: root.lineColor
      strokeWidth: root.lineWidth
      fillColor: "transparent"
      joinStyle: ShapePath.RoundJoin
      capStyle: ShapePath.RoundCap
      PathPolyline { path: root.points(root.values) }
    }
  }
}
