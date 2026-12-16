import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "ui" as Fields

FocusScope {
  id: root
  Commons.Translations { id: defaultStrings; directory: Qt.resolvedUrl("i18n") }
  property var strings: defaultStrings
  property string fontFamily: Style.font.menuFamily
  property var preferences: ({root: Quickshell.env("HOME"), excludes: ["go", "Android"], shortcut: "SUPER + CTRL + ALT + SPACE", preview: true, include: []})
  property string helper: ""
  property string messageKey: ""
  property var messageArgs: []
  property string messageFallback: ""
  readonly property string message: {
    if (!messageKey) return messageFallback
    var text = root.strings.t(messageKey, messageFallback)
    for (var i = 0; i < messageArgs.length; i++) text = text.arg(messageArgs[i])
    return text
  }
  readonly property bool saving: writer.running
  property bool applyShortcut: false
  property bool previewEnabled: true
  property var includeValues: []
  signal back()
  signal saved(var preferences)
  signal rebuild()
  function reset() {
    folder.text = preferences.root
    excludes.text = preferences.excludes.join(", ")
    shortcut.text = preferences.shortcut
    applyShortcut = false
    previewEnabled = preferences.preview
    includeValues = preferences.include || []
    messageKey = ""
    messageArgs = []
    messageFallback = ""
    folder.forceActiveFocus()
  }
  Keys.onEscapePressed: root.back()
  function save() {
    if (writer.running) return
    var payload = {root: folder.text, excludes: excludes.text.split(",").map(function(x) { return x.trim() }).filter(function(x) { return x.length }), shortcut: shortcut.text, preview: previewEnabled, include: includeValues, applyShortcut: applyShortcut}
    writer.payload = JSON.stringify(payload)
    writer.running = true
  }
  Process {
    id: writer
    property string payload: ""
    command: [root.helper, "save"]
    stdinEnabled: true
    onStarted: { write(payload); stdinEnabled = false }
    stdout: StdioCollector { id: output }
    onExited: function() {
      stdinEnabled = true
      try {
        var response = JSON.parse(output.text)
        if (!response.ok) {
          root.messageKey = response.errorKey || ""
          root.messageArgs = response.errorArgs || []
          root.messageFallback = response.error || ""
          return
        }
        root.preferences = response.result
        root.applyShortcut = false
        root.messageKey = "settings.saved"
        root.messageArgs = []
        root.messageFallback = "Settings saved."
        root.saved(response.result)
      } catch (e) {
        root.messageKey = "settings.saveFailed"
        root.messageArgs = []
        root.messageFallback = "Could not save settings."
      }
    }
  }
  Flickable {
    anchors.fill: parent
    contentHeight: form.height
    clip: true
    Column {
      id: form
      width: parent.width
      spacing: Style.spacing.md
      Row {
        spacing: Style.spacing.md
        Button { fontFamily: root.fontFamily; text: root.strings.t("settings.backToSearch", "‹ Back to search"); onClicked: root.back() }
        Text { font.family: root.fontFamily; text: root.strings.t("settings.title", "Files settings"); color: Commons.Color.menu.text; font.pixelSize: Style.font.heading }
      }
      Text { font.family: root.fontFamily; text: root.strings.t("settings.searchLocation", "Search location"); color: Commons.Color.menu.text; font.pixelSize: Style.font.body }
      Fields.KeyField { font.family: root.fontFamily; id: folder; objectName: "searchLocation"; width: parent.width; maximumLength: 2048 }
      Text { font.family: root.fontFamily; text: root.strings.t("settings.excludedFolders", "Excluded folder names or patterns (comma separated)"); color: Commons.Color.menu.text; font.pixelSize: Style.font.body }
      Fields.KeyField { font.family: root.fontFamily; id: excludes; objectName: "excludedFolders"; width: parent.width; maximumLength: 4096 }
      Text { font.family: root.fontFamily; text: root.strings.t("settings.include", "Include hidden files"); color: Commons.Color.menu.text; font.pixelSize: Style.font.body }
      MultiSelect {
        objectName: "includeHidden"
        fontFamily: root.fontFamily
        width: parent.width
        showLabel: false
        foreground: Commons.Color.menu.text
        noSelectionText: root.strings.t("settings.none", "None")
        values: root.includeValues
        options: [
          {value: "hidden", label: root.strings.t("settings.hidden", "Hidden files"), description: root.strings.t("settings.hiddenHelp", "Names starting with a dot, such as ~/.config. Makes the index much larger.")},
          {value: "gitignored", label: root.strings.t("settings.gitignored", "Git-ignored files"), description: root.strings.t("settings.gitignoredHelp", "Files a .gitignore excludes, such as build output.")},
          {value: "symlinks", label: root.strings.t("settings.links", "Symbolic links"), description: root.strings.t("settings.linksHelp", "Links to other files and folders.")}
        ]
        onChanged: function(values) { root.includeValues = values }
      }
      Text { font.family: root.fontFamily; text: root.strings.t("settings.openingShortcut", "Opening shortcut"); color: Commons.Color.menu.text; font.pixelSize: Style.font.body }
      Fields.KeyField { font.family: root.fontFamily; id: shortcut; objectName: "openingShortcut"; width: parent.width; maximumLength: 100 }
      Toggle { fontFamily: root.fontFamily; width: parent.width; label: root.strings.t("settings.applyShortcut", "Apply shortcut to Hyprland"); checked: root.applyShortcut; onClicked: root.applyShortcut = !root.applyShortcut }
      Text { font.family: root.fontFamily;
        width: parent.width; wrapMode: Text.Wrap; textFormat: Text.PlainText
        color: Commons.Color.menu.text; opacity: 0.7; font.pixelSize: Style.font.caption
        text: root.applyShortcut
          ? root.strings.t("settings.applyShortcutHelp", "Apply will bind %1, create ~/.config/hypr/crmne-files.lua and load it from bindings.lua. Conflicting shortcuts are rejected. Backups are kept; failed validation restores the previous files.").arg(shortcut.text)
          : root.strings.t("settings.noShortcutHelp", "No shortcut is installed automatically. Enable the option above to apply this binding.")
      }
      Toggle { fontFamily: root.fontFamily; width: parent.width; label: root.strings.t("settings.showPreviews", "Show file previews"); checked: root.previewEnabled; onClicked: root.previewEnabled = !root.previewEnabled }
      Row {
        spacing: Style.spacing.md
        Button { fontFamily: root.fontFamily; text: writer.running ? root.strings.t("settings.saving", "Saving…") : root.strings.t("settings.save", "Save settings"); enabled: !writer.running; onClicked: root.save() }
        Button { fontFamily: root.fontFamily; text: root.strings.t("settings.rebuildIndex", "Rebuild search index"); onClicked: { root.rebuild(); root.messageKey = "settings.rebuildingIndex"; root.messageArgs = []; root.messageFallback = "Rebuilding the index for saved settings…" } }
      }
      Text { font.family: root.fontFamily; width: parent.width; text: root.message; wrapMode: Text.Wrap; textFormat: Text.PlainText; color: Commons.Color.menu.text; font.pixelSize: Style.font.body }
      Text { font.family: root.fontFamily;
        width: parent.width; wrapMode: Text.Wrap; color: Commons.Color.menu.text; opacity: 0.7; font.pixelSize: Style.font.caption
        text: root.strings.t("settings.shortcutsHint", "↑ / ↓ Select · Enter Open · Tab Actions · Esc Back\nCtrl+V / Shift+Insert Paste · Ctrl+U Clear search")
      }
    }
  }
}
