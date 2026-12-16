import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "FilesModel.js" as Model
import "ui/KeyEdit.js" as KeyEdit

Item {
  id: root

  // Injected by omarchy-shell when this plugin is summoned.
  property string omarchyPath: Quickshell.env("OMARCHY_PATH")
  property var shell: null
  property var manifest: null

  readonly property string pluginId: (root.manifest && root.manifest.id) || "crmne.files"
  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }
  readonly property var tr: ({
    locale: strings.language,
    catalog: strings.strings,
    t: function(key, fallback) { return strings.t(key, fallback) },
    tn: function(key, count, fallback) { return strings.tn(key, count, fallback) },
    formatNumber: function(value, decimals) { return Commons.I18n.formatNumber(value, decimals) }
  })
  onTrChanged: if (root.opened) root.rebuildDisplay()
  // Where the search looks: $HOME, unless a summon payload names a folder.
  property string home: Quickshell.env("HOME")
  // Where "~/" in a typed path points, whatever folder is being searched.
  readonly property string userHome: Quickshell.env("HOME")
  readonly property string helper: decodeURIComponent(String(Qt.resolvedUrl("bin/crmne-files")).replace(/^file:\/\//, ""))
  readonly property int resultLimit: 200
  // Rebuild the index on open once it is older than this many seconds.
  readonly property int indexMaxAge: 60

  readonly property string supportHelper: decodeURIComponent(String(Qt.resolvedUrl("bin/files-support")).replace(/^file:\/\//, ""))
  property var preferences: ({root: Quickshell.env("HOME"), excludes: ["go", "Android"], shortcut: "SUPER + CTRL + ALT + SPACE", preview: true, include: []})
  property bool settingsVisible: false
  property bool demoRoot: false
  readonly property bool showPreview: preferences.preview && !settingsVisible && panel.width >= Style.space(900)
  function flipSettings() {
    if (flip.running) return
    flip.start()
  }
  function applyPreferences(value) {
    var searchChanged = preferences.root !== value.root || JSON.stringify(preferences.excludes) !== JSON.stringify(value.excludes) || JSON.stringify(preferences.include) !== JSON.stringify(value.include)
    preferences = value
    if (searchChanged && opened && !demoRoot) {
      home = value.root
      scope = ""
      scopeStack = []
      resultRows = []
      if (indexProc.running) indexProc.running = false
      runSearch()
      refreshIndex()
    }
  }
  Process {
    id: preferencesReader
    command: [root.supportHelper, "load"]
    running: true
    stdout: StdioCollector { id: preferencesOutput }
    onExited: {
      try { var reply = JSON.parse(preferencesOutput.text); if (reply.ok) root.applyPreferences(reply.result) } catch (e) {}
    }
  }

  property bool opened: false
  // Discard a delayed clipboard result after any navigation or edit.
  property int inputRevision: 0
  onViewChanged: inputRevision++
  onQueryChanged: { inputRevision++; caretBlink.restart() }
  onActionQueryChanged: { inputRevision++; caretBlink.restart() }
  onScopeChanged: inputRevision++

  // "results" lists files, "actions" lists what can be done to one of them,
  // and "apps" lists the applications Open With offers.
  property string view: "results"
  property string query: ""
  property string scope: ""
  property var resultRows: []
  property var scopeStack: []
  property var removedPaths: ({})
  // A query starting with "/" or "~/" browses that path anywhere on the system.
  readonly property bool pathMode: Model.pathQuery(root.query, root.userHome) !== null

  property var actionTarget: null
  property string actionQuery: ""
  property var actionRows: []
  property int resultsIndex: 0
  property int actionsIndex: 0
  property var apps: []
  property var appRows: []
  property bool appsLoading: false

  property int selectedIndex: 0
  property bool cursorActive: true
  property bool resetSelection: true

  property bool hasIndex: true
  property bool searching: searchProc.running || debounce.running
  property bool indexing: indexProc.running
  property int searchSerial: 0
  property var wantedSearch: null

  property bool trashConfirmOpen: false
  property var trashTarget: null
  onOpenedChanged: {
    inputRevision++
    if (!opened) { trashConfirmOpen = false; trashTarget = null }
  }
  onTrashConfirmOpenChanged: inputRevision++

  // Shares the [menu] surface tokens, so a theme that styles the menu styles
  // this overlay the same way.
  property color background: Commons.Color.menu.background
  property color foreground: Commons.Color.menu.text
  property color border: Commons.Color.menu.border
  property var borderSpec: Border.surfaceSpec("menu", "border", border, Math.max(1, Style.space(2)))
  property color scrim: Commons.Color.menu.scrim
  property color selectedBackground: Commons.Color.menu.selectedBackground
  property color selectedText: Commons.Color.menu.selectedText
  property color selectedBorder: Commons.Color.menu.selectedBorder
  property var selectedBorderSpec: Border.surfaceSpec("menu", "selected-border", selectedBorder, 0)
  readonly property real rowReservedBorderLeft: Border.left(selectedBorderSpec)
  readonly property real rowReservedBorderRight: Border.right(selectedBorderSpec)
  readonly property int cornerRadius: Style.cornerRadius
  property string fontFamily: Style.font.menuFamily
  property int contentMargin: Style.spacing.panelPadding
  property int headerHeight: Math.max(Style.space(34), Style.font.title + Style.spacing.controlPaddingY * 2)
  property int contentSpacing: Style.spacing.md
  property int baseRowHeight: Math.max(Style.space(50), Style.font.body + Style.spacing.rowPaddingX * 2)
  property int detailRowHeight: Math.max(Style.space(58), Style.font.body + Style.font.caption + Style.spacing.rowPaddingX * 2)
  property int rowPeek: Math.round(baseRowHeight * 0.55)
  property int rowSpacing: Style.spacing.xs
  property int footerHeight: Style.font.caption + Style.spacing.sm * 2
  // Seven result rows and the top of an eighth, so the fold reads as more
  // below. The card keeps this height while results change under it.
  property int listHeight: detailRowHeight * 7 + rowSpacing * 7 + rowPeek
  property int cardWidth: Math.min(Style.space(root.showPreview ? 1000 : 620), panel.width - Style.gapsOut * 2)
  property int cardHeight: Math.min(contentMargin * 2 + headerHeight + contentSpacing + listHeight + contentSpacing + footerHeight,
    panel.height - Style.gapsOut * 2)

  readonly property var currentItem: {
    if (root.view !== "results") return root.actionTarget
    if (root.selectedIndex < 0 || root.selectedIndex >= root.resultRows.length) return null
    return root.resultRows[root.selectedIndex]
  }
  readonly property string filterText: root.view === "results" ? root.query : root.actionQuery

  // The caret and selection in the filter being typed, as KeyEdit positions.
  // A filter replaced from outside (a new view, going back, a folder) puts
  // the caret at its end and starts a new undo history.
  property int caret: 0
  property int caretAnchor: 0
  property bool editingFilter: false
  property var filterHistory: []
  onFilterTextChanged: {
    if (root.editingFilter) return
    root.caret = root.filterText.length
    root.caretAnchor = root.caret
    root.filterHistory = []
  }
  onCaretChanged: { caretBlink.lit = true; caretBlink.restart() }

  function filterState() {
    return { text: root.filterText, cursor: root.caret, anchor: root.caretAnchor }
  }

  // Move the caret, or apply a typed edit to the filter, which runs the search.
  function editFilter(next) {
    if (next.text !== root.filterText) {
      root.filterHistory = root.filterHistory.concat([root.filterState()]).slice(-100)
    }
    root.editingFilter = true
    root.caret = next.cursor
    root.caretAnchor = next.anchor
    if (next.text !== root.filterText) {
      if (root.view === "results") root.setQuery(next.text)
      else root.setActionQuery(next.text)
    }
    root.editingFilter = false
  }

  function undoFilter() {
    if (!root.filterHistory.length) return
    var previous = root.filterHistory[root.filterHistory.length - 1]
    var history = root.filterHistory.slice(0, -1)
    root.editFilter(previous)
    root.filterHistory = history
  }

  // ------------------------------------------------------------ lifecycle

  // payloadJson may carry {"query": "...", "scope": "Downloads"} to open
  // straight onto a search or a folder, and {"root": "/abs/path"} to search
  // a folder other than $HOME.
  function open(payloadJson) {
    var payload = ({})
    try { payload = JSON.parse(payloadJson || "{}") } catch (e) { payload = ({}) }

    root.demoRoot = !!payload.root
    root.settingsVisible = false
    root.home = Model.rootFrom(payload, root.preferences.root)
    root.view = "results"
    root.scopeStack = []
    root.scope = String(payload.scope || "").replace(/^\/+|\/+$/g, "")
    root.query = String(payload.query || "")
    root.resultRows = []
    root.actionTarget = null
    root.selectedIndex = 0
    root.cursorActive = true
    root.resetSelection = true
    pointerGate.reset()
    displayModel.clear()
    root.opened = true
    root.runSearch()
    root.refreshIndex()
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  function close() {
    root.opened = false
  }

  function dismiss() {
    root.opened = false
    if (root.shell && typeof root.shell.hide === "function") root.shell.hide(root.pluginId)
  }

  function toggle() {
    if (root.opened) root.dismiss()
    else root.open("{}")
  }

  // Read-only snapshot for scripts and tests:
  // omarchy-shell shell call crmne.files state ""
  function state() {
    return JSON.stringify({
      opened: root.opened,
      settingsVisible: root.settingsVisible,
      inputFocused: keyCatcher.activeFocus,
      caretVisible: inputCaret.visible,
      view: root.view,
      scope: root.scope,
      query: root.query,
      actionQuery: root.actionQuery,
      selectedIndex: root.selectedIndex,
      count: displayModel.count,
      hasIndex: root.hasIndex,
      indexing: root.indexing,
      selected: root.currentItem ? root.currentItem.rel : "",
      labels: root.visibleLabels(),
      card: { x: card.x, y: card.y, width: card.width, height: card.height }
    })
  }

  function visibleLabels() {
    var out = []
    for (var i = 0; i < Math.min(displayModel.count, 12); i++) out.push(displayModel.get(i).label)
    return out
  }

  // --------------------------------------------------------------- search

  // The saved search settings, as the helper reads them.
  function searchEnvironment() {
    return {CRMNE_FILES_EXCLUDES: root.preferences.excludes.join("\n"), CRMNE_FILES_INCLUDE: root.preferences.include.join("\n")}
  }

  function refreshIndex() {
    if (indexProc.running) return
    indexProc.environment = root.searchEnvironment()
    indexProc.command = [root.helper, "--root", root.home, "index", String(root.indexMaxAge)]
    indexProc.running = true
  }

  function setQuery(text) {
    root.query = text
    root.resetSelection = true
    if (text) debounce.restart()
    else {
      debounce.stop()
      root.runSearch()
    }
  }

  function runSearch() {
    root.searchSerial += 1
    root.wantedSearch = Model.searchCommand(root.helper, root.home, root.query, root.scope, root.userHome)
    var settings = root.searchEnvironment()
    for (var name in settings) root.wantedSearch.environment[name] = settings[name]
    // A search still running belongs to an older query: stop it, and its exit
    // starts this one.
    if (searchProc.running) searchProc.running = false
    else root.startSearch()
  }

  function startSearch() {
    searchProc.collected = ""
    searchProc.serial = root.searchSerial
    searchProc.command = root.wantedSearch.command
    searchProc.environment = root.wantedSearch.environment
    searchProc.running = true
  }

  function applyResults(text, exitCode) {
    if (exitCode === 3) {
      root.hasIndex = false
      root.resultRows = []
      root.refreshIndex()
    } else {
      root.hasIndex = true
      var previous = root.currentItem
      var rows = Model.rowsFromOutput(root.home, text, root.removedPaths)
      root.resultRows = rows
      root.selectedIndex = root.resetSelection ? 0 : Model.indexAfterRefresh(rows, previous ? previous.path : "", root.selectedIndex)
    }
    root.resetSelection = false
    if (root.view === "results") root.rebuildDisplay()
  }

  // ----------------------------------------------------------- navigation

  function browseInto(item) {
    if (!item || !item.isDir) return
    // A typed path descends by typing more of it.
    if (item.absolute) {
      root.setQuery(item.path + "/")
      return
    }
    root.scopeStack = root.scopeStack.concat([{
      scope: root.scope, query: root.query, rows: root.resultRows, index: root.selectedIndex
    }])
    root.scope = item.rel
    root.query = ""
    root.resultRows = []
    root.selectedIndex = 0
    root.resetSelection = true
    debounce.stop()
    pointerGate.reset()
    displayModel.clear()
    root.runSearch()
  }

  function goUp() {
    pointerGate.reset()
    if (root.scopeStack.length > 0) {
      var previous = root.scopeStack[root.scopeStack.length - 1]
      root.scopeStack = root.scopeStack.slice(0, -1)
      debounce.stop()
      root.searchSerial += 1
      if (searchProc.running) searchProc.running = false
      root.scope = previous.scope
      root.query = previous.query
      root.resultRows = previous.rows.filter(function(row) { return !root.removedPaths[row.path] })
      root.selectedIndex = Math.min(previous.index, Math.max(0, root.resultRows.length - 1))
      root.rebuildDisplay()
      return true
    }
    if (!root.scope) return false
    // Opened straight into a folder: climb to its parent.
    var parent = Model.parentRel(root.scope)
    root.scope = parent
    root.query = ""
    root.resetSelection = true
    root.runSearch()
    return true
  }

  function openActions(item) {
    if (!item) return
    root.resultsIndex = root.selectedIndex
    root.actionTarget = item
    root.actionQuery = ""
    root.view = "actions"
    root.selectedIndex = 0
    pointerGate.reset()
    root.rebuildDisplay()
  }

  function closeActions() {
    root.view = "results"
    root.actionQuery = ""
    root.selectedIndex = root.resultsIndex
    pointerGate.reset()
    root.rebuildDisplay()
  }

  function openApps() {
    if (!root.actionTarget) return
    root.actionsIndex = root.selectedIndex
    root.view = "apps"
    root.actionQuery = ""
    root.apps = []
    root.selectedIndex = 0
    root.appsLoading = true
    pointerGate.reset()
    root.rebuildDisplay()
    appsProc.collected = ""
    var call = Model.appsCommand(root.helper, root.actionTarget.path)
    appsProc.command = call.command
    appsProc.environment = call.environment
    appsProc.running = true
  }

  function closeApps() {
    root.view = "actions"
    root.actionQuery = ""
    root.selectedIndex = root.actionsIndex
    pointerGate.reset()
    root.rebuildDisplay()
  }

  function back() {
    if (root.view === "apps") root.closeApps()
    else if (root.view === "actions") root.closeActions()
    else return root.goUp()
    return true
  }

  // -------------------------------------------------------------- display

  function rowHeightFor(detail) {
    return detail ? root.detailRowHeight : root.baseRowHeight
  }

  function rebuildDisplay() {
    displayModel.clear()
    if (root.view === "results") {
      // A folder's own listing needs no location line, as the menu shows
      // detail only while a search narrows it.
      var listing = (!!root.scope && !root.query) || root.pathMode
      for (var i = 0; i < root.resultRows.length; i++) {
        var row = root.resultRows[i]
        displayModel.append({ rowKind: "file", icon: row.icon, appIcon: "", label: row.name, detail: listing ? "" : row.detail, trail: "", chevron: row.isDir })
      }
    } else if (root.view === "actions") {
      root.actionRows = Model.filterActions(Model.actionsFor(root.actionTarget, root.tr), root.actionQuery, root.tr)
      for (var j = 0; j < root.actionRows.length; j++) {
        var action = root.actionRows[j]
        displayModel.append({ rowKind: "action", icon: action.icon, appIcon: "", label: action.label, detail: "", trail: action.shortcut, chevron: action.submenu })
      }
    } else {
      root.appRows = Model.filterApps(root.apps, root.actionQuery, root.tr)
      for (var k = 0; k < root.appRows.length; k++) {
        var app = root.appRows[k]
        displayModel.append({ rowKind: "app", icon: "", appIcon: app.icon, label: app.name, detail: "", trail: app.isDefault ? strings.t("apps.defaultBadge", "Default") : "", chevron: false })
      }
    }

    if (displayModel.count === 0) root.selectedIndex = 0
    else root.selectedIndex = Math.max(0, Math.min(root.selectedIndex, displayModel.count - 1))
    root.cursorActive = displayModel.count > 0
    Qt.callLater(root.revealCursor)
  }

  function revealCursor() {
    if (displayModel.count === 0) return
    resultList.positionViewAtIndex(root.selectedIndex, ListView.Contain)
  }

  function select(delta, wrap) {
    if (displayModel.count === 0) return
    pointerGate.reset()
    root.cursorActive = true
    var next = root.selectedIndex + delta
    if (wrap) next = (next + displayModel.count) % displayModel.count
    else next = Math.max(0, Math.min(displayModel.count - 1, next))
    root.selectedIndex = next
    root.revealCursor()
  }

  function selectFromPointer(index, item, mouse) {
    if (!pointerGate.moved(item, mouse)) return
    root.cursorActive = true
    root.selectedIndex = index
  }

  function setActionQuery(text) {
    root.actionQuery = text
    root.selectedIndex = 0
    pointerGate.reset()
    root.rebuildDisplay()
  }

  // -------------------------------------------------------------- actions

  function activateIndex(index) {
    if (index < 0 || index >= displayModel.count) return
    root.selectedIndex = index
    if (root.view === "results") root.runAction("open", root.resultRows[index])
    else if (root.view === "actions") root.runAction(root.actionRows[index].id, root.actionTarget)
    else root.launchApp(root.appRows[index])
  }

  function runAction(id, item) {
    if (!id || !item) return
    if (id === "openWith") {
      if (root.view === "results") root.openActions(item)
      root.openApps()
      return
    }
    if (id === "trash") {
      root.trashTarget = item
      trashConfirm.selectedIndex = 1
      root.trashConfirmOpen = true
      return
    }
    var command = Model.commandFor(id, item, { home: root.home, tr: root.tr })
    if (!command) return
    root.dismiss()
    Util.execArgv(command)
  }

  function launchApp(app) {
    if (!app || !root.actionTarget) return
    var command = Model.commandFor("openWith", root.actionTarget, { home: root.home, appId: app.id })
    if (!command) return
    root.dismiss()
    Util.execArgv(command)
  }

  function cancelTrash() {
    root.trashConfirmOpen = false
    root.trashTarget = null
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  // Keys while the Trash confirmation is open. A held Enter that opened it
  // keeps sending auto-repeat events, which must not confirm it: only a
  // fresh press does.
  function handleTrashKey(event) {
    if (event.isAutoRepeat && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)) return true
    return trashConfirm.handleKey(event)
  }

  function confirmTrash() {
    var target = root.trashTarget
    root.trashConfirmOpen = false
    root.trashTarget = null
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
    if (!target || trashProc.running) return
    trashProc.target = target
    trashProc.command = Model.commandFor("trash", target, { home: root.home })
    trashProc.running = true
  }

  function trashed(target) {
    var removed = ({})
    for (var key in root.removedPaths) removed[key] = true
    removed[target.path] = true
    root.removedPaths = removed

    var index = root.view === "results" ? root.selectedIndex : root.resultsIndex
    root.resultRows = root.resultRows.filter(function(row) { return row.path !== target.path })
    if (root.view !== "results") {
      root.view = "results"
      root.actionQuery = ""
    }
    root.selectedIndex = Math.min(index, Math.max(0, root.resultRows.length - 1))
    root.rebuildDisplay()
  }

  // Key names the model's shortcut table speaks.
  function keyName(key) {
    if (key === Qt.Key_Return || key === Qt.Key_Enter) return "Enter"
    if (key === Qt.Key_Delete) return "Delete"
    if (key >= Qt.Key_A && key <= Qt.Key_Z) return String.fromCharCode(key)
    return ""
  }

  function isPrintable(event) {
    return event.text && event.text.length === 1 && event.text.charCodeAt(0) >= 32 && event.text.charCodeAt(0) !== 127
      && (event.modifiers === Qt.NoModifier || event.modifiers === Qt.ShiftModifier)
  }

  function pasteFilter() {
    if (pasteProc.running || !root.opened || root.trashConfirmOpen) return
    pasteProc.revision = root.inputRevision
    pasteProc.running = true
  }

  function handleKey(event) {
    var ctrl = (event.modifiers & Qt.ControlModifier) !== 0
    var shift = (event.modifiers & Qt.ShiftModifier) !== 0
    var alt = (event.modifiers & Qt.AltModifier) !== 0
    var filter = root.filterText

    if ((event.key === Qt.Key_V && event.modifiers === Qt.ControlModifier)
        || (event.key === Qt.Key_Insert && event.modifiers === Qt.ShiftModifier)) {
      root.pasteFilter()
      return true
    }

    // Clipboard keys act on selected text. Without a selection, Ctrl C stays
    // Copy Path. Copying writes the clipboard and never reads it.
    var s = root.filterState()
    if (event.modifiers === Qt.ControlModifier && KeyEdit.hasSelection(s)
        && (event.key === Qt.Key_C || event.key === Qt.Key_X)) {
      Quickshell.clipboardText = KeyEdit.selectedText(s)
      if (event.key === Qt.Key_X) root.editFilter(KeyEdit.backspace(s, false))
      return true
    }

    var target = root.currentItem
    if (root.view !== "apps") {
      var shortcut = Model.shortcutAction({ key: root.keyName(event.key), ctrl: ctrl, shift: shift, alt: alt }, target)
      if (shortcut) {
        root.runAction(shortcut, target)
        return true
      }
    }

    if (event.key === Qt.Key_Escape) {
      if (filter) root.editFilter(KeyEdit.clear())
      else if (!root.back()) root.dismiss()
      return true
    }

    if (event.key === Qt.Key_Backtab || (event.key === Qt.Key_Tab && shift)) {
      if (root.view !== "results") root.back()
      return true
    }

    if (event.key === Qt.Key_Tab || (event.key === Qt.Key_K && ctrl)) {
      if (root.view === "results") root.openActions(target)
      else if (event.key === Qt.Key_K) root.back()
      return true
    }

    if (event.modifiers === Qt.ControlModifier) {
      if (event.key === Qt.Key_A) { root.editFilter(KeyEdit.selectAll(s)); return true }
      if (event.key === Qt.Key_Z) { root.undoFilter(); return true }
      if (event.key === Qt.Key_U) { root.editFilter(KeyEdit.clear()); return true }
    }

    if (event.key === Qt.Key_Backspace && !alt) {
      if (!filter) root.back()
      // In a typed path, Ctrl Backspace climbs one folder at a time.
      else if (ctrl && root.view === "results" && root.pathMode && !KeyEdit.hasSelection(s)
               && root.caret === filter.length) root.editFilter(KeyEdit.state(Model.pathUp(filter)))
      else root.editFilter(KeyEdit.backspace(s, ctrl))
      return true
    }

    if (event.key === Qt.Key_Delete && !ctrl && !alt) {
      root.editFilter(KeyEdit.forwardDelete(s, false))
      return true
    }

    if (event.key === Qt.Key_Home || event.key === Qt.Key_End) {
      root.editFilter(KeyEdit.moveTo(s, event.key === Qt.Key_Home ? 0 : filter.length, shift))
      return true
    }

    // ← and → move the caret. At the start of the text ← goes back, and at
    // its end → browses into a folder or opens the actions, as before.
    var plainArrow = !ctrl && !shift && !alt && !KeyEdit.hasSelection(s)
    if (event.key === Qt.Key_Left) {
      if (plainArrow && root.caret === 0) root.back()
      else root.editFilter(KeyEdit.left(s, ctrl, shift))
      return true
    }

    if (event.key === Qt.Key_Right) {
      if (!plainArrow || root.caret < filter.length) {
        root.editFilter(KeyEdit.right(s, ctrl, shift))
      } else if (root.view === "results" && target) {
        if (target.isDir) root.browseInto(target)
        else root.openActions(target)
      } else if (root.view === "actions" && root.actionRows[root.selectedIndex] && root.actionRows[root.selectedIndex].submenu) {
        root.openApps()
      }
      return true
    }

    if (event.key === Qt.Key_Up) { root.select(-1, true); return true }
    if (event.key === Qt.Key_Down) { root.select(1, true); return true }
    if (event.key === Qt.Key_PageUp) { root.select(-6, false); return true }
    if (event.key === Qt.Key_PageDown) { root.select(6, false); return true }

    if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
      if (displayModel.count > 0) root.activateIndex(root.selectedIndex)
      return true
    }

    if (root.isPrintable(event)) {
      root.editFilter(KeyEdit.insert(s, event.text))
      return true
    }

    return false
  }

  // No Qt text input: clipboard reads happen only on an explicit paste.
  // The timeout covers the entire pipeline, including a stalled provider.
  Process {
    id: pasteProc
    objectName: "clipboardPaste"
    property int revision: -1
    command: ["timeout", "-k", "1", "2", "sh", "-c", "wl-paste --no-newline --type text 2>/dev/null | head -c 4096"]
    stdout: StdioCollector { id: pasteOutput }
    onExited: function(exitCode, exitStatus) {
      if (exitCode !== 0 || exitStatus !== 0 || revision !== root.inputRevision
          || !root.opened || root.trashConfirmOpen) return
      root.editFilter(KeyEdit.insert(root.filterState(), Model.pastedFilter("", pasteOutput.text), 4096))
    }
  }

  Timer {
    id: caretBlink
    property bool lit: true
    interval: 530
    repeat: true
    running: root.opened && !root.trashConfirmOpen
    onRunningChanged: lit = true
    onTriggered: lit = !lit
  }

  ListModel { id: displayModel }

  PointerMoveGate {
    id: pointerGate
    referenceItem: card
  }

  Timer {
    id: debounce
    interval: 50
    onTriggered: root.runSearch()
  }

  Process {
    id: searchProc
    property int serial: 0
    property string collected: ""
    stdout: SplitParser {
      onRead: function(line) { searchProc.collected += line + "\n" }
    }
    onExited: function(exitCode, exitStatus) {
      if (searchProc.serial === root.searchSerial && exitStatus === 0) {
        root.applyResults(searchProc.collected, exitCode)
      } else if (root.opened) {
        Qt.callLater(function() {
          if (!searchProc.running && searchProc.serial !== root.searchSerial) root.startSearch()
        })
      }
    }
  }

  Process {
    id: indexProc
    stdout: SplitParser { onRead: function(line) {} }
    onExited: function(exitCode, exitStatus) {
      // A first build lands while the overlay shows "Indexing…": search again.
      if (root.opened && !root.hasIndex && exitCode === 0) root.runSearch()
    }
  }

  Process {
    id: appsProc
    property string collected: ""
    stdout: SplitParser {
      onRead: function(line) { appsProc.collected += line + "\n" }
    }
    onExited: {
      root.apps = Model.parseApps(appsProc.collected)
      root.appsLoading = false
      if (root.view === "apps") root.rebuildDisplay()
    }
  }

  Process {
    id: trashProc
    property var target: null
    onExited: function(exitCode) {
      var target = trashProc.target
      trashProc.target = null
      if (!target) return
      if (exitCode === 0) root.trashed(target)
      else Util.execArgv(["omarchy-notification-send", "-u", "normal", strings.t("notification.trashFailed", "Could not move to Trash"), target.name])
    }
  }

  PanelWindow {
    id: panel
    visible: root.opened
    anchors { top: true; bottom: true; left: true; right: true }
    color: "transparent"
    WlrLayershell.namespace: "crmne-files"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
    exclusionMode: ExclusionMode.Ignore

    Rectangle {
      anchors.fill: parent
      color: root.scrim
    }

    MouseArea {
      anchors.fill: parent
      onClicked: root.dismiss()
    }

    BorderSurface {
      id: card
      width: root.cardWidth
      height: root.cardHeight
      radius: root.cornerRadius
      anchors.centerIn: parent
      color: root.background
      borderSpec: root.borderSpec
      padding: root.contentMargin

      MouseArea { anchors.fill: parent; onClicked: {} }

      Item {
        id: keyCatcher
        anchors.fill: parent
        z: root.trashConfirmOpen ? 20 : 0
        focus: !root.settingsVisible

        Keys.priority: Keys.BeforeItem
        Keys.onPressed: function(event) {
          if (root.settingsVisible) { event.accepted = false; return }
          if (root.trashConfirmOpen) {
            if (root.handleTrashKey(event)) event.accepted = true
            return
          }
          if (root.handleKey(event)) event.accepted = true
        }

        ConfirmDialog {
          id: trashConfirm

          anchors.fill: parent
          opened: root.trashConfirmOpen
          z: 10
          message: strings.t("trash.confirmMessage", "Move “%1” to the Trash?").arg((root.trashTarget && root.trashTarget.name) || "")
          confirmText: strings.t("trash.confirmButton", "Trash")
          background: root.background
          foreground: root.foreground
          scrim: root.scrim
          selectedBackground: root.selectedBackground
          selectedText: root.selectedText
          fontFamily: root.fontFamily
          cornerRadius: root.cornerRadius
          onCanceled: root.cancelTrash()
          onConfirmed: root.confirmTrash()
        }
      }

      transform: Rotation { id: cardRotation; origin.x: card.width / 2; origin.y: card.height / 2; axis { x: 0; y: 1; z: 0 } }
      SequentialAnimation {
        id: flip
        NumberAnimation { target: cardRotation; property: "angle"; to: 90; duration: 100 }
        ScriptAction { script: {
          root.settingsVisible = !root.settingsVisible
          if (root.settingsVisible) settingsView.reset()
          else keyCatcher.forceActiveFocus()
        } }
        PropertyAction { target: cardRotation; property: "angle"; value: -90 }
        NumberAnimation { target: cardRotation; property: "angle"; to: 0; duration: 100 }
      }
      SettingsView {
        id: settingsView
        strings: strings
        fontFamily: root.fontFamily
        objectName: "filesSettings"
        visible: root.settingsVisible
        anchors.fill: parent
        anchors.margins: root.contentMargin
        preferences: root.preferences
        helper: root.supportHelper
        onBack: root.flipSettings()
        onSaved: function(value) { root.applyPreferences(value) }
        onRebuild: {
          if (indexProc.running) indexProc.running = false
          indexProc.environment = root.searchEnvironment()
          indexProc.command = [root.helper, "--root", root.home, "index", "0"]
          indexProc.running = true
        }
      }
      Preview {
        strings: strings
        fontFamily: root.fontFamily
        visible: root.showPreview
        active: root.opened && root.showPreview && !root.trashConfirmOpen
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.margins: root.contentMargin
        width: Style.space(330)
        helper: root.supportHelper
        path: root.currentItem ? root.currentItem.path : ""
        // A path typed by hand is previewed wherever it is.
        searchRoot: root.currentItem && root.currentItem.absolute ? "/" : root.home
      }
      Column {
        visible: !root.settingsVisible
        anchors.fill: parent
        anchors.topMargin: card.contentTopInset
        anchors.rightMargin: card.contentRightInset + (root.showPreview ? Style.space(350) : 0)
        anchors.bottomMargin: card.contentBottomInset
        anchors.leftMargin: card.contentLeftInset
        spacing: root.contentSpacing

        Item {
          id: header
          width: parent.width
          height: root.headerHeight

          Button {
            id: settingsButton
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            iconText: "󰒓"
            tooltipText: strings.t("settings.title", "Files settings")
            onClicked: root.flipSettings()
          }

          readonly property string prefix: {
            if (!root.filterText) return ""
            if (root.view === "actions") return root.actionTarget ? root.actionTarget.name + " › " : ""
            if (root.view === "apps") return root.actionTarget ? strings.t("header.appsPrefix", "%1 › Open With ›").arg(root.actionTarget.name) + " " : ""
            return root.scope && !root.pathMode ? Model.basename(root.scope) + " › " : ""
          }

          Text {
            id: prefixText
            textFormat: Text.PlainText
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            width: Math.min(implicitWidth, parent.width * 0.5)
            visible: header.prefix.length > 0
            text: header.prefix
            color: root.foreground
            opacity: 0.58
            font.family: root.fontFamily
            font.pixelSize: Style.font.heading
            elide: Text.ElideMiddle
          }

          Item {
            id: filterBox
            anchors.left: prefixText.visible ? prefixText.right : parent.left
            anchors.right: settingsButton.left
            anchors.rightMargin: Style.spacing.sm
            anchors.verticalCenter: parent.verticalCenter
            height: root.headerHeight
            clip: true

            readonly property real caretX: filterMetrics.advanceWidth(root.filterText.slice(0, root.caret))
            // Long text scrolls so the caret stays in view.
            readonly property real offset: Math.min(0, width - caretX - Style.space(3))
            function positionAt(x) {
              var text = root.filterText
              return KeyEdit.positionInLine(text, { start: 0, end: text.length, hard: true }, x - offset,
                function(value) { return filterMetrics.advanceWidth(value) })
            }

            FontMetrics { id: filterMetrics; font: filterLabel.font }

            Rectangle {
              readonly property int from: Math.min(root.caret, root.caretAnchor)
              readonly property int to: Math.max(root.caret, root.caretAnchor)
              visible: to > from && keyCatcher.activeFocus
              x: filterBox.offset + filterMetrics.advanceWidth(root.filterText.slice(0, from))
              width: filterMetrics.advanceWidth(root.filterText.slice(from, to))
              height: Style.font.heading * 1.3
              anchors.verticalCenter: parent.verticalCenter
              color: Style.selectionFillFor(root.foreground, Commons.Color.accent)
            }

            Text {
              id: filterLabel
              anchors.verticalCenter: parent.verticalCenter
              x: root.filterText ? filterBox.offset : 0
              textFormat: Text.PlainText
              text: root.filterText || Model.headerPlaceholder(root.view, root.scope, root.actionTarget ? root.actionTarget.name : "", root.tr)
              color: root.foreground
              opacity: root.filterText ? 1 : 0.58
              font.family: root.fontFamily
              font.pixelSize: Style.font.heading
            }

            Rectangle {
              id: inputCaret
              objectName: "inputCaret"
              x: root.filterText ? filterBox.offset + filterBox.caretX : 0
              anchors.verticalCenter: parent.verticalCenter
              width: Math.max(1, Style.space(1))
              height: Style.font.heading * 1.2
              color: root.foreground
              visible: keyCatcher.activeFocus && !root.trashConfirmOpen && caretBlink.lit
            }
            // Click places the caret, dragging selects, a double click selects everything.
            MouseArea {
              anchors.fill: parent
              cursorShape: Qt.IBeamCursor
              onPressed: function(mouse) {
                keyCatcher.forceActiveFocus()
                root.editFilter(KeyEdit.moveTo(root.filterState(), filterBox.positionAt(mouse.x), false))
              }
              onPositionChanged: function(mouse) {
                if (pressed) root.editFilter(KeyEdit.moveTo(root.filterState(), filterBox.positionAt(mouse.x), true))
              }
              onDoubleClicked: root.editFilter(KeyEdit.selectAll(root.filterState()))
            }
          }
        }

        Item {
          width: parent.width
          height: root.listHeight

          ListView {
            id: resultList
            anchors.fill: parent
            model: displayModel
            clip: true
            spacing: root.rowSpacing
            boundsBehavior: Flickable.StopAtBounds

            delegate: BorderSurface {
              id: row
              required property int index
              required property string rowKind
              required property string icon
              required property string appIcon
              required property string label
              required property string detail
              required property string trail
              required property bool chevron

              readonly property bool hasCursor: root.cursorActive && row.index === root.selectedIndex
              readonly property bool isApp: row.rowKind === "app"

              width: ListView.view.width
              height: root.rowHeightFor(row.detail)
              radius: root.cornerRadius
              color: row.hasCursor ? root.selectedBackground : "transparent"
              borderSpec: row.hasCursor ? root.selectedBorderSpec : Border.none()

              Text {
                id: iconText
                textFormat: Text.PlainText
                visible: !row.isApp
                text: row.icon
                color: row.hasCursor ? root.selectedText : root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.iconLarge
                width: Style.space(36)
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                anchors.left: parent.left
                anchors.leftMargin: root.rowReservedBorderLeft + Style.space(8)
                y: contentColumn.y + labelText.y + (labelText.height - height) / 2
              }

              Image {
                visible: row.isApp
                width: Style.font.iconLarge
                height: Style.font.iconLarge
                fillMode: Image.PreserveAspectFit
                sourceSize.width: width * Screen.devicePixelRatio
                sourceSize.height: height * Screen.devicePixelRatio
                source: row.isApp && row.appIcon ? Quickshell.iconPath(row.appIcon, "application-x-executable") : ""
                asynchronous: true
                anchors.left: parent.left
                anchors.leftMargin: root.rowReservedBorderLeft + Style.space(8) + (Style.space(36) - width) / 2
                y: contentColumn.y + labelText.y + (labelText.height - height) / 2
              }

              Column {
                id: contentColumn
                anchors.left: iconText.right
                anchors.leftMargin: Style.space(6)
                anchors.right: trailRow.left
                anchors.rightMargin: Style.space(6)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(3)

                Text {
                  id: labelText
                  textFormat: Text.PlainText
                  width: parent.width
                  text: row.label
                  color: row.hasCursor ? root.selectedText : root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.heading
                  font.weight: Font.Medium
                  elide: Text.ElideMiddle
                }

                Text {
                  textFormat: Text.PlainText
                  width: parent.width
                  text: row.detail
                  visible: row.detail.length > 0
                  color: root.foreground
                  opacity: 0.52
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  elide: Text.ElideLeft
                }
              }

              Row {
                id: trailRow
                anchors.right: parent.right
                anchors.rightMargin: root.rowReservedBorderRight + Style.space(8)
                y: contentColumn.y + labelText.y + (labelText.height - height) / 2
                spacing: Style.space(8)

                Text {
                  textFormat: Text.PlainText
                  visible: row.trail.length > 0
                  text: row.trail
                  color: root.foreground
                  opacity: 0.45
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  anchors.verticalCenter: parent.verticalCenter
                }

                Text {
                  textFormat: Text.PlainText
                  width: Style.space(14)
                  text: row.chevron ? "›" : ""
                  color: row.hasCursor ? root.selectedText : root.foreground
                  opacity: row.chevron ? 0.36 : 0
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.heading
                  font.weight: Font.Normal
                  anchors.verticalCenter: parent.verticalCenter
                }
              }

              MouseArea {
                id: mouseArea
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onEntered: root.selectFromPointer(row.index, row, { x: mouseArea.mouseX, y: mouseArea.mouseY })
                onPositionChanged: function(mouse) { root.selectFromPointer(row.index, row, mouse) }
                onClicked: {
                  root.cursorActive = true
                  root.activateIndex(row.index)
                }
              }
            }
          }

          // Scroll scrims, as in the Omarchy menu: each edge fades by how
          // much is still hidden past it.
          Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            height: Math.min(Style.space(28), parent.height / 2)
            visible: opacity > 0
            opacity: resultList.contentHeight > resultList.height
              ? Math.max(0, Math.min(1, (resultList.contentY - resultList.originY) / height))
              : 0
            gradient: Gradient {
              GradientStop { position: 0; color: root.background }
              GradientStop { position: 1; color: Util.alpha(root.background, 0) }
            }
          }

          Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: Math.min(Style.space(28), parent.height / 2)
            visible: opacity > 0
            opacity: resultList.contentHeight > resultList.height
              ? Math.max(0, Math.min(1, (resultList.originY + resultList.contentHeight - resultList.height - resultList.contentY) / height))
              : 0
            gradient: Gradient {
              GradientStop { position: 0; color: Util.alpha(root.background, 0) }
              GradientStop { position: 1; color: root.background }
            }
          }

          Column {
            id: emptyState
            anchors.centerIn: parent
            spacing: Style.space(8)
            readonly property bool waitingForIndex: root.view === "results" && !root.hasIndex
            visible: displayModel.count === 0
              && (emptyState.waitingForIndex || (root.view === "results" ? !root.searching : (root.view === "actions" || !root.appsLoading)))

            Text {
              text: emptyState.waitingForIndex ? "󰥨" : "󰈉"
              color: root.selectedText
              opacity: 0.8
              font.family: root.fontFamily
              font.pixelSize: Style.font.displayLarge
              horizontalAlignment: Text.AlignHCenter
              width: Style.space(320)
            }

            Text {
              textFormat: Text.PlainText
              text: {
                if (emptyState.waitingForIndex) return strings.t("empty.indexing", "Indexing your files…")
                if (root.filterText) return strings.t("empty.noMatches", "No matches for “%1”").arg(root.filterText)
                if (root.view === "apps") return strings.t("empty.noApps", "No applications for this file")
                if (root.scope) return strings.t("empty.folderEmpty", "This folder is empty")
                return strings.t("empty.nothingHere", "Nothing here yet")
              }
              color: root.foreground
              opacity: 0.7
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              horizontalAlignment: Text.AlignHCenter
              width: Style.space(320)
            }
          }
        }

        Item {
          width: parent.width
          height: root.footerHeight

          Text {
            id: statusText
            textFormat: Text.PlainText
            anchors.left: parent.left
            anchors.leftMargin: root.rowReservedBorderLeft + Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            text: Model.footerStatus({
              view: root.view, query: root.query, scope: root.scope, count: root.resultRows.length,
              limit: root.resultLimit, indexing: root.indexing, hasIndex: root.hasIndex
            }, root.tr)
            color: root.foreground
            opacity: 0.52
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }

          Text {
            textFormat: Text.PlainText
            anchors.right: parent.right
            anchors.rightMargin: root.rowReservedBorderRight + Style.space(8)
            anchors.left: statusText.right
            anchors.leftMargin: Style.space(12)
            anchors.verticalCenter: parent.verticalCenter
            horizontalAlignment: Text.AlignRight
            text: displayModel.count > 0 ? Model.footerHint(root.view, root.currentItem, root.tr) : ""
            color: root.foreground
            opacity: 0.52
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            elide: Text.ElideLeft
          }
        }
      }
    }
  }
}
