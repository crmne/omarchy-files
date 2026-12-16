const test = require("node:test")
const assert = require("node:assert/strict")
const Model = require("../FilesModel.js")

const HOME = "/home/demo"

test("files are classified by extension, folders by their trailing slash", () => {
  assert.equal(Model.classify("Pictures/"), "folder")
  assert.equal(Model.classify("Pictures/beach.JPG"), "image")
  assert.equal(Model.classify("Videos/talk.mkv"), "video")
  assert.equal(Model.classify("Music/song.flac"), "audio")
  assert.equal(Model.classify("Documents/invoice.pdf"), "pdf")
  assert.equal(Model.classify("Downloads/release.tar.gz"), "archive")
  assert.equal(Model.classify("Code/app/main.rb"), "code")
  assert.equal(Model.classify("Code/app/Widget.qml"), "code")
  // TypeScript is far more common under $HOME than MPEG transport streams.
  assert.equal(Model.classify("Code/app/index.ts"), "code")
  assert.equal(Model.classify("notes/todo.md"), "text")
  assert.equal(Model.classify("Code/app/README"), "text")
  assert.equal(Model.classify("Code/app/Makefile"), "text")
  assert.equal(Model.classify("Downloads/blob.bin"), "generic")
  assert.equal(Model.classify("Downloads/noextension"), "generic")
  // A leading dot is a hidden name, not an extension.
  assert.equal(Model.classify(".bashrc"), "generic")
  assert.equal(Model.iconFor("folder"), Model.ICONS.folder)
  assert.equal(Model.iconFor("nonsense"), Model.ICONS.generic)
})

test("an index line becomes a row named by its basename and placed by its folder", () => {
  const file = Model.itemFor(HOME, "Documents/Taxes/2025 return.pdf")
  assert.equal(file.name, "2025 return.pdf")
  assert.equal(file.detail, "~/Documents/Taxes")
  assert.equal(file.path, "/home/demo/Documents/Taxes/2025 return.pdf")
  assert.equal(file.rel, "Documents/Taxes/2025 return.pdf")
  assert.equal(file.isDir, false)
  assert.equal(file.kind, "pdf")

  const folder = Model.itemFor(HOME, "Downloads/")
  assert.equal(folder.name, "Downloads")
  assert.equal(folder.detail, "~")
  assert.equal(folder.path, "/home/demo/Downloads")
  assert.equal(folder.rel, "Downloads")
  assert.equal(folder.isDir, true)
})

test("a query starting with / or ~/ is a path to browse, one folder at a time", () => {
  assert.deepEqual(Model.pathQuery("/", HOME), { folder: "/", name: "" })
  assert.deepEqual(Model.pathQuery("/etc/ho", HOME), { folder: "/etc/", name: "ho" })
  assert.deepEqual(Model.pathQuery("~/Code/app", HOME), { folder: "/home/demo/Code/", name: "app" })
  assert.equal(Model.pathQuery("tax 2025", HOME), null)
  assert.equal(Model.pathQuery("~", HOME), null)
  assert.equal(Model.pathQuery("a/b", HOME), null)
  assert.deepEqual(Model.pathQuery("/etc/hosts ", HOME), { folder: "/etc/", name: "hosts" })

  assert.equal(Model.pathUp("/etc/ho"), "/etc/")
  assert.equal(Model.pathUp("/etc/ssh/"), "/etc/")
  assert.equal(Model.pathUp("/etc/"), "/")
  assert.equal(Model.pathUp("/"), "")
  assert.equal(Model.pathUp("~/Code/"), "~/")
  assert.equal(Model.pathUp("~/"), "")

  const file = Model.itemFor(HOME, "/etc/hosts")
  assert.equal(file.path, "/etc/hosts")
  assert.equal(file.name, "hosts")
  assert.equal(file.detail, "/etc")
  assert.equal(file.absolute, true)
  const folder = Model.itemFor(HOME, "/home/demo/Code/")
  assert.equal(folder.path, "/home/demo/Code")
  assert.equal(folder.isDir, true)
  assert.equal(folder.detail, "~")
  assert.equal(Model.itemFor(HOME, "/bin/").detail, "/")
  assert.equal(Model.itemFor(HOME, "Code/").absolute, false)
})

test("helper output keeps its order and drops blank lines and trashed paths", () => {
  const rows = Model.rowsFromOutput(HOME, "a.txt\n\nPictures/\nb.png\n", { "/home/demo/b.png": true })
  assert.deepEqual(rows.map(r => r.name), ["a.txt", "Pictures"])
  assert.deepEqual(Model.rowsFromOutput(HOME, ""), [])
})

test("actions depend on what the item is", () => {
  const ids = item => Model.actionsFor(item).map(a => a.id)
  const image = Model.itemFor(HOME, "Pictures/sky.png")
  const code = Model.itemFor(HOME, "Code/app/main.go")
  const folder = Model.itemFor(HOME, "Code/app/")
  const pdf = Model.itemFor(HOME, "Documents/a.pdf")

  assert.equal(ids(image)[0], "open", "the primary action leads")
  assert.ok(ids(image).includes("background"))
  assert.ok(!ids(image).includes("editor"))
  assert.ok(ids(code).includes("editor"))
  assert.ok(!ids(code).includes("background"))
  assert.ok(ids(folder).includes("editor"))
  assert.ok(ids(folder).includes("terminal"))
  assert.ok(!ids(pdf).includes("editor"))
  assert.ok(ids(pdf).includes("openWith"))
  assert.equal(ids(pdf).slice(-1)[0], "trash", "the destructive action goes last")

  const labels = Model.actionsFor(folder).map(a => a.label)
  assert.ok(labels.includes("Copy Folder"))
  assert.ok(labels.includes("Open Folder in Editor"))
  assert.ok(Model.actionsFor(pdf).map(a => a.label).includes("Copy File"))
  assert.deepEqual(Model.actionsFor(null), [])
})

test("every action with a shortcut shows it, and Open With is a submenu", () => {
  const actions = Model.actionsFor(Model.itemFor(HOME, "Pictures/sky.png"))
  const byId = Object.fromEntries(actions.map(a => [a.id, a]))
  assert.equal(byId.open.shortcut, "↵")
  assert.equal(byId.reveal.shortcut, "Ctrl ↵")
  assert.equal(byId.share.shortcut, "Alt ↵")
  assert.equal(byId.copyPath.shortcut, "Ctrl C")
  assert.equal(byId.copyFile.shortcut, "Ctrl Shift C")
  assert.equal(byId.trash.shortcut, "Ctrl Del")
  assert.equal(byId.background.shortcut, "")
  assert.equal(byId.openWith.submenu, true)
  assert.equal(byId.open.submenu, false)
})

test("typing narrows actions by substring first, then by letters in order", () => {
  const actions = Model.actionsFor(Model.itemFor(HOME, "Pictures/sky.png"))
  assert.deepEqual(Model.filterActions(actions, "copy").map(a => a.id), ["copyPath", "copyFile"])
  assert.deepEqual(Model.filterActions(actions, "trash").map(a => a.id), ["trash"])
  assert.equal(Model.filterActions(actions, "cp")[0].id, "copyPath")
  assert.equal(Model.filterActions(actions, "  OPEN ")[0].id, "open")
  assert.deepEqual(Model.filterActions(actions, "zzz"), [])
  assert.equal(Model.filterActions(actions, "").length, actions.length)
})

test("shortcuts map to actions straight from the results list", () => {
  const file = Model.itemFor(HOME, "Documents/a.pdf")
  const code = Model.itemFor(HOME, "Code/app/main.go")
  assert.equal(Model.shortcutAction({ key: "Enter", ctrl: true }, file), "reveal")
  assert.equal(Model.shortcutAction({ key: "Enter", alt: true }, file), "share")
  assert.equal(Model.shortcutAction({ key: "C", ctrl: true }, file), "copyPath")
  assert.equal(Model.shortcutAction({ key: "C", ctrl: true, shift: true }, file), "copyFile")
  assert.equal(Model.shortcutAction({ key: "Delete", ctrl: true }, file), "trash")
  assert.equal(Model.shortcutAction({ key: "T", ctrl: true }, file), "terminal")
  assert.equal(Model.shortcutAction({ key: "E", ctrl: true }, code), "editor")
  // Not offered for a PDF, so its shortcut does nothing either.
  assert.equal(Model.shortcutAction({ key: "E", ctrl: true }, file), "")
  // Plain keys belong to the list and the search field.
  assert.equal(Model.shortcutAction({ key: "Enter" }, file), "")
  assert.equal(Model.shortcutAction({ key: "C" }, file), "")
  assert.equal(Model.shortcutAction({ key: "Delete" }, file), "")
  assert.equal(Model.shortcutAction({ key: "C", ctrl: true }, null), "")
})

test("the header reads as a breadcrumb while browsing", () => {
  assert.equal(Model.breadcrumb(""), "Files")
  assert.equal(Model.breadcrumb("Downloads"), "Files › Downloads")
  assert.equal(Model.breadcrumb("Code/app/"), "Files › Code › app")
  assert.equal(Model.headerPlaceholder("results", "", ""), "Search files…")
  assert.equal(Model.headerPlaceholder("results", "Downloads", ""), "Files › Downloads…")
  assert.equal(Model.headerPlaceholder("actions", "", "sky.png"), "sky.png ›")
  assert.equal(Model.headerPlaceholder("apps", "", "sky.png"), "sky.png › Open With")
})

test("the footer hint follows the selection and the view", () => {
  assert.equal(Model.footerHint("results", Model.itemFor(HOME, "Downloads/")), "↵ Open   ⇥ Actions   → Browse")
  assert.equal(Model.footerHint("results", Model.itemFor(HOME, "a.pdf")), "↵ Open   ⇥ Actions")
  assert.equal(Model.footerHint("results", null), "")
  assert.equal(Model.footerHint("actions", null), "↵ Run   esc Back")

  const status = s => Model.footerStatus(Object.assign({ view: "results", query: "", scope: "", count: 0, limit: 200, indexing: false, hasIndex: true }, s))
  assert.equal(status({}), "Recent")
  assert.equal(status({ scope: "Downloads", count: 3 }), "3 items")
  assert.equal(status({ query: "tax", count: 1 }), "1 result")
  assert.equal(status({ query: "tax", count: 200 }), "200+ results")
  assert.equal(status({ indexing: true, hasIndex: false }), "Indexing…")
  assert.equal(status({ view: "actions" }), "")
})

test("action commands are argv vectors with the path as its own argument", () => {
  const file = Model.itemFor(HOME, "Docs/a b; $(rm -rf ~).pdf")
  const folder = Model.itemFor(HOME, "Code/app/")
  const image = Model.itemFor(HOME, "Pictures/sky.png")
  const opts = { home: HOME }

  assert.deepEqual(Model.commandFor("open", file, opts), ["uwsm-app", "--", "xdg-open", file.path])
  assert.deepEqual(Model.commandFor("open", folder, opts), ["uwsm-app", "--", "xdg-open", folder.path])
  const revealFile = Model.commandFor("reveal", file, opts)
  assert.equal(revealFile[0], "bash")
  assert.equal(revealFile[1], "-c")
  assert.ok(!revealFile[2].includes(file.path) && !revealFile[2].includes("nautilus"))
  assert.equal(revealFile[4], "ShowItems")
  assert.equal(revealFile[5], Model.fileUri(file.path))
  assert.equal(revealFile[6], "/home/demo/Docs")
  const revealFolder = Model.commandFor("reveal", folder, opts)
  assert.equal(revealFolder[0], "bash")
  assert.equal(revealFolder[4], "ShowFolders")
  assert.equal(revealFolder[5], "file:///home/demo/Code/app")
  assert.equal(revealFolder[6], "/home/demo/Code/app")
  const tricky = Model.itemFor(HOME, "Docs/O'Reilly $HOME #1.txt")
  const revealTricky = Model.commandFor("reveal", tricky, opts)
  assert.ok(!revealTricky[2].includes(tricky.path))
  assert.equal(revealTricky[4], "ShowItems")
  assert.equal(revealTricky[5], Model.fileUri(tricky.path))
  assert.equal(revealTricky[6], "/home/demo/Docs")
  assert.deepEqual(Model.commandFor("terminal", file, opts), ["uwsm-app", "--", "xdg-terminal-exec", "--dir=/home/demo/Docs"])
  assert.deepEqual(Model.commandFor("terminal", folder, opts), ["uwsm-app", "--", "xdg-terminal-exec", "--dir=/home/demo/Code/app"])
  assert.deepEqual(Model.commandFor("editor", folder, opts), ["omarchy-launch-editor", folder.path])
  assert.deepEqual(Model.commandFor("share", file, opts), ["omarchy-menu-share", "file", file.path])
  assert.deepEqual(Model.commandFor("share", folder, opts), ["omarchy-menu-share", "folder", folder.path])
  assert.deepEqual(Model.commandFor("background", image, opts), ["omarchy-theme-bg-set", image.path])
  assert.equal(Model.commandFor("background", file, opts), null)
  assert.deepEqual(Model.commandFor("trash", file, opts), ["gio", "trash", "--", file.path])
  assert.deepEqual(Model.commandFor("openWith", image, { home: HOME, appId: "imv.desktop" }), ["uwsm-app", "--", "imv.desktop", image.path])
  assert.equal(Model.commandFor("openWith", image, opts), null)
  assert.equal(Model.commandFor("unknown", image, opts), null)

  // The copy commands run a constant script; the path only ever arrives as $1.
  const copy = Model.commandFor("copyPath", file, opts)
  assert.equal(copy[0], "bash")
  assert.ok(!copy[2].includes(file.path))
  assert.equal(copy[4], file.path)
  assert.equal(copy[5], "~/Docs/a b; $(rm -rf ~).pdf")
  const copyFile = Model.commandFor("copyFile", folder, opts)
  assert.equal(copyFile[4], "file:///home/demo/Code/app")
  assert.equal(copyFile[6], "Folder copied")
})

test("file URIs percent-encode each segment", () => {
  assert.equal(Model.fileUri("/home/demo/a b/c#d.txt"), "file:///home/demo/a%20b/c%23d.txt")
})

test("Open With lists the default handler first and filters by name", () => {
  const apps = Model.parseApps("imv.desktop\tImage Viewer\timv\t1\nchromium.desktop\tChromium\tchromium\t0\nimv.desktop\tImage Viewer\timv\t0\nbad\n")
  assert.deepEqual(apps.map(a => a.id), ["imv.desktop", "chromium.desktop"])
  assert.equal(apps[0].isDefault, true)
  assert.equal(apps[1].icon, "chromium")
  assert.deepEqual(Model.filterApps(apps, "chrom").map(a => a.id), ["chromium.desktop"])
  assert.equal(Model.filterApps(apps, "").length, 2)
})

test("the cursor follows its path across refreshes, otherwise stays in range", () => {
  const rows = Model.rowsFromOutput(HOME, "a\nb\nc\n")
  assert.equal(Model.indexAfterRefresh(rows, "/home/demo/c", 0), 2)
  assert.equal(Model.indexAfterRefresh(rows, "/home/demo/gone", 7), 2)
  assert.equal(Model.indexAfterRefresh([], "/home/demo/a", 3), 0)
})

test("a summon payload can point the search at another absolute folder", () => {
  assert.equal(Model.rootFrom({}, HOME), HOME)
  assert.equal(Model.rootFrom(null, "/home/demo/"), HOME)
  assert.equal(Model.rootFrom({ root: "/tmp/demo-home/" }, HOME), "/tmp/demo-home")
  assert.equal(Model.rootFrom({ root: "demo-home" }, HOME), HOME, "relative roots are ignored")
  assert.equal(Model.rootFrom({ root: "/tmp/../etc" }, HOME), HOME)
  assert.equal(Model.rootFrom({ root: 42 }, HOME), HOME)

  const item = Model.itemFor("/tmp/demo-home", "Documents/notes.md")
  assert.equal(item.path, "/tmp/demo-home/Documents/notes.md")
  assert.equal(item.detail, "~/Documents")
  assert.equal(Model.commandFor("copyPath", item, { home: "/tmp/demo-home" })[5], "~/Documents/notes.md")
})

test("the search and Open With calls keep what was typed off the command line", () => {
  const search = Model.searchCommand("/plugin/bin/crmne-files", HOME, "tax 2025", "Documents")
  assert.deepEqual(search.command, ["/plugin/bin/crmne-files", "--root", HOME, "search"])
  assert.deepEqual(search.environment, { CRMNE_FILES_QUERY: "tax 2025", CRMNE_FILES_FOLDER: "Documents" })

  const listing = Model.searchCommand("/plugin/bin/crmne-files", HOME, "", "Documents")
  assert.deepEqual(listing.command, ["/plugin/bin/crmne-files", "--root", HOME, "list"])
  assert.deepEqual(listing.environment, { CRMNE_FILES_QUERY: "", CRMNE_FILES_FOLDER: "Documents" })

  assert.deepEqual(Model.searchCommand("h", HOME, "", "").command, ["h", "--root", HOME, "search"])

  const typed = Model.searchCommand("h", HOME, "/etc/ho", "Documents")
  assert.deepEqual(typed.command, ["h", "browse"])
  assert.deepEqual(typed.environment, { CRMNE_FILES_QUERY: "ho", CRMNE_FILES_FOLDER: "/etc/" })
  // "~/" is the real home, even while a demo root is searched.
  assert.deepEqual(Model.searchCommand("h", "/tmp/demo", "~/Code/", "", HOME).environment,
    { CRMNE_FILES_QUERY: "", CRMNE_FILES_FOLDER: "/home/demo/Code/" })

  const apps = Model.appsCommand("/plugin/bin/crmne-files", "/home/demo/Documents/taxes.pdf")
  assert.deepEqual(apps.command, ["/plugin/bin/crmne-files", "apps"])
  assert.deepEqual(apps.environment, { CRMNE_FILES_PATH: "/home/demo/Documents/taxes.pdf" })
})


test("preview sizes read as people write them", () => {
  assert.equal(Model.sizeLabel(0), "0 bytes")
  assert.equal(Model.sizeLabel(1), "1 byte")
  assert.equal(Model.sizeLabel(999), "999 bytes")
  assert.equal(Model.sizeLabel(1000), "1.0 kB")
  assert.equal(Model.sizeLabel(318640578), "318.6 MB")
  assert.equal(Model.sizeLabel(999999999), "1.0 GB")
  assert.equal(Model.sizeLabel(undefined), "")
})

test("pasted filters normalize lines, strip controls and bound clipboard text", () => {
  assert.equal(Model.pastedFilter("old ", "one\r\ntwo\tthree\u0000\u001b"), "old one two three")
  assert.equal(Model.pastedFilter("", "x".repeat(6000)).length, 4096)
  assert.equal(Model.pastedFilter("", "partial\ufffd"), "partial")
  assert.equal(Model.pastedFilter("", "x".repeat(4095) + "😀"), "x".repeat(4095))
  assert.equal(Model.pastedFilter("", "$(touch /tmp/never)"), "$(touch /tmp/never)")
  assert.equal(Model.pastedFilter("", "/home/demo/Code/\n"), "/home/demo/Code/")
  assert.equal(Model.pastedFilter("", "file:///home/demo/My%20Files/a.txt\n"), "/home/demo/My Files/a.txt")
  assert.equal(Model.pastedFilter("", "file:///bad%zz"), "file:///bad%zz")
})

test("model helpers localize strings and format numbers via tr", () => {
  const dict = {
    "action.open": "Aç",
    "action.copyFolder": "Klasörü kopyala",
    "action.editorFolder": "Klasörü düzenleyicide aç",
    "header.files": "Dosyalar",
    "header.searchPlaceholder": "Dosya ara…",
    "header.appsPlaceholder": "%1 › Birlikte aç",
    "footer.hint.folder": "↵ Aç   ⇥ İşlemler   → Göz at",
    "footer.status.items": { one: "%1 öğe", other: "%1 öğe" },
    "footer.status.results": { one: "%1 sonuç", other: "%1 sonuç" },
    "footer.status.resultsLimit": "%1+ sonuç",
    "preview.sizeBytes": { one: "%1 bayt", other: "%1 bayt" },
    "notification.pathCopied": "Yol kopyalandı",
    "notification.folderCopied": "Klasör kopyalandı",
    "notification.fileCopied": "Dosya kopyalandı"
  }
  const tr = {
    t: (k, fb) => (typeof dict[k] === "string" ? dict[k] : fb),
    tn: (k, count, fb) => (dict[k] ? (count === 1 ? dict[k].one : dict[k].other) : fb),
    formatNumber: (v, d) => {
      const s = d !== undefined ? Number(v).toFixed(d) : String(v)
      return s.replace(".", ",")
    }
  }
  const folder = Model.itemFor(HOME, "Code/app/")
  const file = Model.itemFor(HOME, "Docs/%2demo.txt")
  const actions = Model.actionsFor(folder, tr)
  assert.equal(actions.find(a => a.id === "open").label, "Aç")
  assert.equal(actions.find(a => a.id === "copyFile").label, "Klasörü kopyala")
  assert.equal(actions.find(a => a.id === "editor").label, "Klasörü düzenleyicide aç")

  assert.equal(Model.headerPlaceholder("results", "", "", tr), "Dosya ara…")
  assert.equal(Model.headerPlaceholder("results", "Code/app/", "", tr), "Dosyalar › Code › app…")
  assert.equal(Model.headerPlaceholder("apps", "", "%2demo.txt", tr), "%2demo.txt › Birlikte aç")
  assert.equal(Model.footerHint("results", folder, tr), "↵ Aç   ⇥ İşlemler   → Göz at")
  assert.equal(Model.footerStatus({ view: "results", query: "", scope: "Code", count: 3, limit: 200, indexing: false, hasIndex: true }, tr), "3 öğe")
  assert.equal(Model.footerStatus({ view: "results", query: "a", scope: "", count: 200, limit: 200, indexing: false, hasIndex: true }, tr), "200+ sonuç")
  assert.equal(Model.sizeLabel(1, tr), "1 bayt")
  assert.equal(Model.sizeLabel(1500, tr), "1,5 kB")
  assert.equal(Model.commandFor("copyPath", file, { home: HOME, tr })[7], "Yol kopyalandı")
  assert.equal(Model.commandFor("copyFile", folder, { home: HOME, tr })[6], "Klasör kopyalandı")
  assert.equal(Model.commandFor("copyFile", file, { home: HOME, tr })[6], "Dosya kopyalandı")
})

test("action and app filtering respects Turkish dotless/dotted i case folding", () => {
  const tr = { locale: "tr" }
  const actions = [
    { id: "openWith", label: "Birlikte aç…" },
    { id: "index", label: "İndeksle" },
    { id: "copy", label: "Dosyayı kopyala" }
  ]
  assert.deepEqual(Model.filterActions(actions, "İ", tr).map(a => a.id), ["openWith", "index"])
  assert.deepEqual(Model.filterActions(actions, "i", tr).map(a => a.id), ["openWith", "index"])
  assert.deepEqual(Model.filterActions(actions, "I", tr).map(a => a.id), ["copy"])
  assert.deepEqual(Model.filterActions(actions, "ı", tr).map(a => a.id), ["copy"])

  const apps = [
    { id: "isik", name: "Işık" },
    { id: "imv", name: "İmge" }
  ]
  assert.deepEqual(Model.filterApps(apps, "i", tr).map(a => a.id), ["imv"])
  assert.deepEqual(Model.filterApps(apps, "İ", tr).map(a => a.id), ["imv"])
  assert.deepEqual(Model.filterApps(apps, "ı", tr).map(a => a.id), ["isik"])
  assert.deepEqual(Model.filterApps(apps, "I", tr).map(a => a.id), ["isik"])
})
