// Renders the real Files overlay on a made-up desktop for the README and
// marketplace images. Nothing under the real $HOME is listed, indexed or
// previewed: the overlay is summoned with a fictional folder as its root,
// built by tools/render-preview, which also sets the device scale.
//
// The desktop is a layer holding a stock theme's wallpaper under a stand-in
// for the Omarchy bar, sized by FILES_PREVIEW_SCREEN ("1190x660", logical
// pixels) to fill the image's desktop. Files opens in its own
// window, as it does in use; the script grabs both and stacks them.
//
// FILES_PREVIEW_SHOTS lists the shots, each "<name>:<query>":
//   desktop:tide   the desktop, and the overlay's window searching "tide"
//   code:recipe    the overlay's card alone (grabbed)
//   settings:-     the card flipped to its settings (grabbed)
//   actions:tide-chart    the actions for the first result (grabbed)
//   open-with:tide-chart  Open With for the first result (grabbed)
//   browse:@Projects      inside that folder (grabbed); "-" types nothing
import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "plugin" as Plugin

ShellRoot {
  id: shell

  readonly property string outDir: Quickshell.env("FILES_PREVIEW_OUT")
  readonly property string demoHome: Quickshell.env("FILES_PREVIEW_HOME")
  readonly property string wallpaper: Quickshell.env("FILES_PREVIEW_WALLPAPER") || ""
  readonly property var screenSize: String(Quickshell.env("FILES_PREVIEW_SCREEN") || "1280x720").split("x")
  readonly property var shots: String(Quickshell.env("FILES_PREVIEW_SHOTS") || "").split(",")

  Plugin.Files { id: files }

  // A glyph in the bar, drawn the way Omarchy's status icons are.
  component BarGlyph: Text {
    property bool dim: false
    width: Style.bar.iconSlot
    height: Style.bar.sizeHorizontal
    horizontalAlignment: Text.AlignHCenter
    verticalAlignment: Text.AlignVCenter
    color: Commons.Color.foreground
    opacity: dim ? 0.5 : 1
    font.family: Style.font.family
    font.pixelSize: Style.bar.iconFont
  }

  // The desktop: a layer, so nothing on the real desktop is retiled, that
  // never takes the keyboard.
  PanelWindow {
    id: desktop
    anchors { top: true; left: true; right: true; bottom: true }
    exclusionMode: ExclusionMode.Ignore
    color: "transparent"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    WlrLayershell.namespace: "crmne-files-preview"

    Item {
      id: screen
      width: Number(shell.screenSize[0])
      height: Number(shell.screenSize[1])
      clip: true

      Rectangle { anchors.fill: parent; color: Commons.Color.background }

      Image {
        anchors.fill: parent
        source: shell.wallpaper ? "file://" + shell.wallpaper : ""
        fillMode: Image.PreserveAspectCrop
        asynchronous: false
        smooth: true
        mipmap: true
      }

      Rectangle {
        id: barStrip
        anchors { top: parent.top; left: parent.left; right: parent.right }
        height: Style.bar.sizeHorizontal
        color: Commons.Color.background

        Row {
          anchors { left: parent.left; leftMargin: Style.space(4); verticalCenter: parent.verticalCenter }
          BarGlyph { text: ""; font.family: "omarchy" }
          Repeater {
            model: 5
            BarGlyph {
              required property int index
              width: Style.space(20)
              text: index === 0 ? "󱓻" : String(index + 1)
              dim: index > 2
            }
          }
        }

        Text {
          anchors.centerIn: parent
          text: "Tuesday 14:32"
          color: Commons.Color.foreground
          font.family: Style.font.family
          font.pixelSize: Style.font.body
        }

        Row {
          anchors { right: parent.right; rightMargin: Style.space(4); top: parent.top; bottom: parent.bottom }
          BarGlyph { text: "󰂯" }
          BarGlyph { text: "󰕾" }
          BarGlyph { text: "󰈀" }
          BarGlyph { text: "" }
        }
      }
    }
  }

  // The card: the bordered surface the overlay draws its content in.
  function findCard(item) {
    if (!item) return null
    if (item !== files && item.borderSpec !== undefined && item.padding !== undefined) return item
    var kids = item.data || item.children || []
    for (var i = 0; i < kids.length; i++) {
      var found = findCard(kids[i])
      if (found) return found
    }
    return null
  }

  // Grabs come out at the window's device scale, so as sharp as the screen.
  function grab(item, name, next) {
    item.grabToImage(function(result) {
      result.saveToFile(shell.outDir + "/" + name + ".png")
      next()
    })
  }

  function settled() {
    var state = JSON.parse(files.state())
    return state.count > 0 && !files.searching && !files.indexing
  }

  // One shot at a time: open the overlay on it, let the search and the
  // preview settle, capture, move on.
  property int shot: -1
  property int waits: 0
  property bool primed: false
  function nextShot() {
    shot++
    waits = 0
    primed = false
    if (shot >= shots.length) { files.close(); Qt.quit(); return }
    var parts = String(shots[shot]).split(":")
    var what = parts[1] === "-" ? "" : parts[1]
    files.close()
    // "@folder" opens inside that folder of the fictional home.
    files.open(JSON.stringify(what.charAt(0) === "@" ? {root: shell.demoHome, scope: what.slice(1)}
                                                     : {root: shell.demoHome, query: what}))
    settle.start()
  }
  function capture() {
    var parts = String(shots[shot]).split(":")
    var kind = parts[0]
    var card = shell.findCard(files)
    if ((!card || !shell.settled()) && waits++ < 20) { settle.start(); return }
    // One more beat once the results are in, for the preview to load.
    if (!primed) { primed = true; settle.start(); return }
    if (kind === "settings" && !files.settingsVisible) {
      files.preferences = {root: "/home/demo", excludes: ["go", "Android"], shortcut: "SUPER + CTRL + ALT + SPACE", preview: true, include: []}
      files.flipSettings()
      settle.start()
      return
    }
    if (kind === "actions" && files.view !== "actions") {
      files.openActions(files.currentItem)
      settle.start()
      return
    }
    if (kind === "open-with" && files.view !== "apps") {
      files.openActions(files.currentItem)
      files.openApps()
      settle.start()
      return
    }
    if (kind === "open-with" && files.appsLoading && waits++ < 20) { settle.start(); return }
    if (kind !== "desktop") { shell.grab(card, kind, shell.nextShot); return }
    // The desktop and the overlay are separate windows: grab the desktop,
    // the overlay's scrim and its card, and log where the card sits in the
    // overlay's window, for the script to stack.
    var overlay = card.parent
    var scrim = null
    for (var i = 0; i < overlay.children.length; i++)
      if (overlay.children[i] !== card && overlay.children[i].color !== undefined) { scrim = overlay.children[i]; break }
    var g = card.mapToItem(overlay, 0, 0)
    console.log("FILES-GEOMETRY " + JSON.stringify({
      name: kind,
      card: { x: g.x, y: g.y, width: card.width, height: card.height },
      overlay: { width: overlay.width, height: overlay.height },
      screen: { width: screen.width, height: screen.height },
      state: JSON.parse(files.state())
    }))
    shell.grab(screen, "desktop", function() {
      shell.grab(scrim, "scrim", function() { shell.grab(card, "card", shell.nextShot) })
    })
  }

  Timer { id: settle; interval: 1500; onTriggered: shell.capture() }
  Timer { interval: 1200; running: true; onTriggered: shell.nextShot() }
}
