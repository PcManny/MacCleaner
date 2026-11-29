import AppKit
import Foundation

struct AppEntry: Identifiable, Hashable {
    let url: URL
    let name: String
    let bundleID: String?
    var id: String { url.path }
}

struct Leftover: Identifiable {
    let url: URL
    var size: Int64
    let note: String
    var selected: Bool
    var id: String { url.path }
}

enum AppScanner {
    static func findApps() -> [AppEntry] {
        var result: [AppEntry] = []
        func scan(_ dir: String, depth: Int) {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return }
            for n in names {
                let p = dir + "/" + n
                if n.hasSuffix(".app") {
                    let bid = Bundle(path: p)?.bundleIdentifier
                    if bid?.hasPrefix("com.apple.") == true { continue }
                    result.append(AppEntry(url: URL(fileURLWithPath: p), name: String(n.dropLast(4)), bundleID: bid))
                } else if depth > 0, FS.isDirectory(p) {
                    scan(p, depth: depth - 1)
                }
            }
        }
        scan("/Applications", depth: 1)
        scan(home.path + "/Applications", depth: 1)
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static let userLibrary = [
        "Application Support", "Caches", "Preferences", "Preferences/ByHost", "Containers", "Group Containers",
        "Saved Application State", "LaunchAgents", "Logs", "HTTPStorages", "WebKit", "Cookies", "Application Scripts",
    ].map { home.path + "/Library/" + $0 }

    static let systemLibrary = [
        "/Library/Application Support", "/Library/Caches", "/Library/Preferences", "/Library/LaunchAgents",
        "/Library/LaunchDaemons", "/Library/PrivilegedHelperTools", "/Library/Logs", "/Library/Audio/Plug-Ins/HAL",
    ]

    static func stem(_ name: String) -> String {
        var s = name.lowercased()
        for suffix in [".plist", ".savedstate", ".binarycookies"] where s.hasSuffix(suffix) {
            s.removeLast(suffix.count)
        }
        return s
    }

    /// Files and folders that belong to an app. Vendor matches are only suggested, not preselected.
    static func leftovers(for app: AppEntry) -> [(URL, String, Bool)] {
        let name = app.name.lowercased()
        let compact = name.replacingOccurrences(of: " ", with: "")
        let bid = app.bundleID?.lowercased()
        let parts = bid?.split(separator: ".") ?? []
        let vendor = parts.count >= 3 ? parts.prefix(2).joined(separator: ".") : nil

        // Name variants: "Beispiel_5" also stands for "beispiel 5" and "beispiel5".
        let names = Set([name, compact, name.replacingOccurrences(of: "_", with: " "),
                         name.replacingOccurrences(of: "_", with: ""), name.replacingOccurrences(of: " ", with: "_")])
        let separators = [" ", "_", "-", "."]
        // Same product, other version: com.hersteller.produkt5 → com.hersteller.produkt4.menu
        var family: String?
        if let bid, parts.count >= 3, let last = parts.last {
            let base = String(last.reversed().drop(while: \.isNumber).reversed())
            if base.count >= 4, base.count < last.count { family = parts.dropLast().joined(separator: ".") + "." + base }
        }

        // Distinctive words of the name: "Cloudflare WARP" → cloudflare, warp.
        let generic: Set<String> = ["helper", "plus", "mini", "free", "lite", "client", "desktop", "update", "updater", "agent"]
        let words = Set(name.split(whereSeparator: { " _-.".contains($0) }).map(String.init)
            .filter { $0.count >= 4 && !generic.contains($0) })
        let appPath = app.url.path + "/"
        // Company folder: "/Library/Application Support/Cloudflare" for com.cloudflare.… "Cloudflare WARP".
        let company = parts.count >= 3 && vendor != "com.apple" ? String(parts[1]) : nil
        var otherVendorApp: Bool?
        func vendorHasOtherApp() -> Bool {
            if let known = otherVendorApp { return known }
            let found = findApps().contains { other in
                other.url != app.url && vendor.map { other.bundleID?.lowercased().hasPrefix($0 + ".") == true } == true
            }
            otherVendorApp = found
            return found
        }

        var out: [(URL, String, Bool)] = []
        for dir in userLibrary + systemLibrary {
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
            for n in entries {
                let s = stem(n)
                let u = URL(fileURLWithPath: dir).appendingPathComponent(n)
                let rest = vendor.flatMap { s.hasPrefix($0 + ".") ? s.dropFirst($0.count + 1).split(separator: ".").map(String.init) : nil }
                if dir.hasSuffix("/LaunchAgents") || dir.hasSuffix("/LaunchDaemons"),
                   let program = launchProgram(u), program.hasPrefix(appPath) {
                    out.append((u, "Hintergrunddienst von \(app.name)", true))
                } else if let bid, s == bid || s.hasPrefix(bid + ".") || (parts.count >= 3 && s.contains(bid)) {
                    out.append((u, "gehört zu \(app.name)", true))
                } else if name.count >= 4, names.contains(s) {
                    out.append((u, "trägt den Namen „\(app.name)“", true))
                } else if name.count >= 6, names.contains(where: { v in separators.contains { s.hasPrefix(v + $0) } }) {
                    // Short names ("Claude" → "claude-cli-nodejs") hit other programs: only suggest.
                    let sure = name.count >= 10
                    out.append((u, sure ? "Teil von „\(app.name)“" : "Teil von „\(app.name)“? – bitte prüfen", sure))
                } else if let family, let other = otherVersionID(s, family: family), other != bid {
                    // Preselect only if that other version is not installed any more.
                    let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: other) != nil
                    out.append((u, installed ? "andere Version (\(other)) – ist noch installiert"
                                             : "ältere Version von \(app.name)", !installed))
                } else if let vendor, vendor != "com.apple", let rest, rest.contains(where: { words.contains($0) }) {
                    // Same vendor and the product name in the entry: com.cloudflare.warp.updater → Cloudflare WARP.
                    out.append((u, "gehört zu \(app.name)", true))
                } else if let company, s == company, words.contains(s), FS.isDirectory(u.path) {
                    // Preselect only if no other program of that company is installed.
                    let other = vendorHasOtherApp()
                    out.append((u, other ? "Ordner des Herstellers – anderes Programm von ihm ist noch installiert"
                                         : "Ordner des Herstellers \(app.name.split(separator: " ").first ?? "")", !other))
                } else if let vendor, vendor != "com.apple", s.hasPrefix(vendor + ".") {
                    out.append((u, "gleicher Hersteller (\(vendor)) – nur wählen, wenn nichts anderes von ihm bleibt", false))
                }
            }
        }
        return out
    }

    /// The program a launchd plist starts (for "open …app" the app itself).
    static func launchProgram(_ plist: URL) -> String? {
        guard let data = try? Data(contentsOf: plist.resolvingSymlinksInPath()),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        let args = dict["ProgramArguments"] as? [String] ?? []
        let program = (dict["Program"] as? String) ?? args.first
        if program == "/usr/bin/open", let app = args.first(where: { $0.hasSuffix(".app") }) { return app }
        return program
    }

    /// "com.hersteller.produkt4.menu" with family "com.hersteller.produkt" → "com.hersteller.produkt4".
    static func otherVersionID(_ s: String, family: String) -> String? {
        guard s.hasPrefix(family) else { return nil }
        let rest = s.dropFirst(family.count)
        let digits = rest.prefix(while: \.isNumber)
        guard !digits.isEmpty else { return nil }
        let after = rest.dropFirst(digits.count)
        guard after.isEmpty || after.hasPrefix(".") else { return nil }
        return family + digits
    }

    /// Library entries named like a bundle ID whose app is no longer installed.
    /// Third value: sure (strong proof, preselected) or "bitte prüfen" (not preselected).
    static func orphans(installed: [AppEntry]) -> [(URL, String, Bool)] {
        let ids = installed.compactMap { $0.bundleID?.lowercased() }
        let regex = try! NSRegularExpression(pattern: "^[a-z0-9-]+\\.[a-z0-9-]+\\.[a-z0-9._-]+$")
        let dirs = ["Application Support", "Caches", "Preferences", "Containers", "Saved Application State",
                    "HTTPStorages", "WebKit", "Logs"].map { home.path + "/Library/" + $0 }
            + ["/Library/Application Support", "/Library/Caches", "/Library/Preferences", "/Library/Logs",
               "/Library/PrivilegedHelperTools"]
        var out: [(URL, String, Bool)] = []
        // macOS itself and developer tools, not programs: printer settings, system groups, Swift.
        let systemNames = ["systemgroup.com.apple", "org.cups.", "org.swift.", "com.apple"]
        var seen = Set<String>()
        func add(_ u: URL, _ note: String, sure: Bool) {
            if seen.insert(u.path).inserted { out.append((u, sure ? "sicher: " + note : note + " – bitte prüfen", sure)) }
        }

        for dir in dirs {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
            for n in names {
                let s = stem(n)
                let range = NSRange(s.startIndex..., in: s)
                guard regex.firstMatch(in: s, range: range) != nil,
                      !s.hasPrefix("com.apple."), !s.hasPrefix("group.com.apple"), !s.hasPrefix("app.maccleaner"),
                      !systemNames.contains(where: { s.hasPrefix($0) })
                else { continue }
                if ids.contains(where: { s == $0 || s.hasPrefix($0 + ".") || $0.hasPrefix(s + ".") }) { continue }
                if isInstalled(bundleID: s) { continue }
                // Sure only if no program of that company is installed any more (else it may share settings).
                let vendor = s.split(separator: ".").prefix(2).joined(separator: ".")
                let sure = !ids.contains { $0.hasPrefix(vendor + ".") }
                add(URL(fileURLWithPath: dir).appendingPathComponent(n), "Programm „\(s)“ ist nicht mehr installiert", sure: sure)
            }
        }

        // Programs installed with an installer package (receipt in /var/db/receipts) whose app is gone:
        // their folders ("/Library/Application Support/Cloudflare") and the receipt itself are left over.
        for removed in removedPackages(installed: installed) {
            let others = installed.contains { app in
                app.bundleID?.lowercased().hasPrefix(removed.vendor + ".") == true
                    || app.name.lowercased().contains(removed.company)
            }
            if others { continue }   // another program of that company still needs its folders
            let appNames = Set(removed.apps.map { $0.lowercased() })
            for dir in userLibrary + systemLibrary + dirs {
                for n in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] {
                    let s = stem(n)
                    guard s == removed.company || appNames.contains(s) || s.hasPrefix(removed.vendor + ".") else { continue }
                    add(URL(fileURLWithPath: dir).appendingPathComponent(n), "Rest von „\(removed.apps[0])“ (Programm entfernt)", sure: true)
                }
            }
            for ext in ["plist", "bom"] {
                let u = URL(fileURLWithPath: "/var/db/receipts/\(removed.id).\(ext)")
                if FS.exists(u) { add(u, "Installationsbeleg von „\(removed.apps[0])“", sure: true) }
            }
        }

        // Autostart entries and background services whose program no longer exists
        // (e.g. an updater left behind after the app was removed).
        for (dir, _) in SecurityScanner.launchDirs {
            for u in FS.children(dir) ?? [] where u.pathExtension == "plist" {
                if let program = launchProgram(u), program.hasPrefix("/"), !FileManager.default.fileExists(atPath: program) {
                    add(u, "Autostart-Eintrag, dessen Programm fehlt", sure: true)
                }
            }
        }
        return out
    }

    /// Installed somewhere other than the Trash (LaunchServices still knows apps lying in the Trash).
    static func isInstalled(bundleID: String) -> Bool {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return false }
        return !url.path.contains("/.Trash/") && FileManager.default.fileExists(atPath: url.path)
    }

    struct RemovedPackage { let id: String; let vendor: String; let company: String; let apps: [String] }

    /// Non-Apple installer receipts whose programs (.app) no longer exist.
    static func removedPackages(installed: [AppEntry]) -> [RemovedPackage] {
        let receipts = "/var/db/receipts"
        let ids = ((try? FileManager.default.contentsOfDirectory(atPath: receipts)) ?? [])
            .filter { $0.hasSuffix(".plist") }.map { String($0.dropLast(6)) }
            .filter { !$0.lowercased().hasPrefix("com.apple.") }
        var out: [RemovedPackage] = []
        for id in ids {
            let parts = id.lowercased().split(separator: ".")
            guard parts.count >= 3, parts[1].count >= 4,
                  let data = FileManager.default.contents(atPath: "\(receipts)/\(id).plist"),
                  let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            else { continue }
            var prefix = info["InstallPrefixPath"] as? String ?? "/"
            if !prefix.hasPrefix("/") { prefix = "/" + prefix }
            // Top-level programs of the package, e.g. "Cloudflare WARP.app" in /Applications.
            let files = runSync("/usr/sbin/pkgutil", ["--only-dirs", "--files", id])
            let apps = files.split(separator: "\n").map(String.init).filter { line in
                line.hasSuffix(".app") && !line.dropLast(4).contains(".app/")
                    && (line.split(separator: "/").count == 1 || line.hasPrefix("Applications/"))
            }
            guard !apps.isEmpty else { continue }
            let gone = apps.allSatisfy { rel in
                let path = (prefix as NSString).appendingPathComponent(rel)
                return !FileManager.default.fileExists(atPath: path)
            }
            guard gone else { continue }
            let names = apps.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
            if installed.contains(where: { names.contains($0.name) }) { continue }   // moved elsewhere
            out.append(RemovedPackage(id: id, vendor: parts.prefix(2).joined(separator: "."),
                                      company: String(parts[1]), apps: names))
        }
        return out
    }

    /// Login items / background items (System Settings → Login Items) whose program is gone,
    /// e.g. "Cloudflare WARP" still pointing into the emptied Trash. Read without admin rights.
    static func deadLoginItems(dump given: String? = nil) -> [String] {
        let dump = given ?? runSync("/usr/bin/sfltool", ["dumpbtm"])
        let uidHome = "/Users/\(getuid())/"
        var names: [String] = []
        for block in dump.components(separatedBy: "\n #") {
            var name: String?, url: String?, type = ""
            for line in block.split(separator: "\n") {
                let l = line.trimmingCharacters(in: .whitespaces)
                if l.hasPrefix("Name: ") { name = String(l.dropFirst(6)) }
                if l.hasPrefix("URL: ") { url = String(l.dropFirst(5)) }
                if l.hasPrefix("Type: ") { type = String(l.dropFirst(6)) }
            }
            guard let name, name != "(null)", var path = url, type.hasPrefix("app") || type.contains("legacy")
                    || type.hasPrefix("login item") else { continue }
            if path.hasPrefix("file://") { path = URL(string: path)?.path ?? path }
            guard path.hasPrefix("/") else { continue }
            if path.hasPrefix(uidHome) { path = home.path + "/" + path.dropFirst(uidHome.count) }
            else if path.hasPrefix("/Users/") && !path.hasPrefix(home.path + "/") { continue }   // other user
            if path.hasPrefix("/Volumes/") {
                // External drive not connected: the program is not gone, only unplugged.
                let vol = "/Volumes/" + (path.dropFirst(9).split(separator: "/").first.map(String.init) ?? "")
                if !FileManager.default.fileExists(atPath: vol) { continue }
            }
            if !FileManager.default.fileExists(atPath: path), !names.contains(name) { names.append(name) }
        }
        return names
    }

    private static func runSync(_ path: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

@MainActor
final class UninstallModel: ObservableObject {
    static let shared = UninstallModel()

    @Published var apps: [AppEntry] = []
    @Published var sizes: [String: Int64] = [:]
    @Published var selection: Set<AppEntry.ID> = []
    @Published var leftovers: [Leftover] = []
    @Published var orphans: [Leftover] = []
    @Published var busy = false
    @Published var orphanBusy = false
    @Published var orphansScanned = false
    @Published var message: String?
    @Published var search = ""
    @Published var sortBySize = false

    /// Selected apps in list order.
    var selectedApps: [AppEntry] { apps.filter { selection.contains($0.id) } }
    var selectedApp: AppEntry? { selectedApps.count == 1 ? selectedApps.first : nil }

    var filtered: [AppEntry] {
        let list = search.isEmpty ? apps : apps.filter { $0.name.localizedCaseInsensitiveContains(search) }
        return sortBySize ? list.sorted { (sizes[$0.id] ?? 0) > (sizes[$1.id] ?? 0) } : list
    }

    var uninstallTotal: Int64 {
        selectedApps.reduce(0) { $0 + (sizes[$1.id] ?? 0) } + leftovers.filter(\.selected).reduce(0) { $0 + $1.size }
    }

    var orphanTotal: Int64 { orphans.filter(\.selected).reduce(0) { $0 + $1.size } }

    func loadApps() async {
        let list = await Task.detached { AppScanner.findApps() }.value
        apps = list
        sizes = await DiskUsage.sizes(list.map(\.url.path))
    }

    func select(_ ids: Set<AppEntry.ID>) async {
        selection = ids
        message = nil
        leftovers = []
        let chosen = selectedApps
        guard !chosen.isEmpty else { busy = false; return }
        busy = true
        let found = await Task.detached { () -> [(URL, String, Bool)] in
            var seen = Set<String>()
            var all: [(URL, String, Bool)] = []
            for app in chosen {
                for f in AppScanner.leftovers(for: app) where seen.insert(f.0.path).inserted {
                    // With several apps, say which program each leftover belongs to.
                    all.append(chosen.count > 1 ? (f.0, "\(app.name): \(f.1)", f.2) : f)
                }
            }
            return all
        }.value
        let s = await DiskUsage.sizes(found.map { $0.0.path })
        guard selection == ids else { return }
        leftovers = found.map { Leftover(url: $0.0, size: s[$0.0.path] ?? 0, note: $0.1, selected: $0.2) }
            .sorted { $0.selected != $1.selected ? $0.selected : $0.size > $1.size }
        busy = false
    }

    func toggle(_ id: AppEntry.ID) async {
        var ids = selection
        if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
        await select(ids)
    }

    func uninstall() async {
        let chosen = selectedApps
        guard !chosen.isEmpty else { return }
        busy = true
        var waited = false
        for app in chosen {
            guard let bid = app.bundleID else { continue }
            for running in NSRunningApplication.runningApplications(withBundleIdentifier: bid) {
                running.terminate()
                waited = true
            }
        }
        if waited { try? await Task.sleep(for: .seconds(1.5)) }
        let urls = chosen.map(\.url) + leftovers.filter(\.selected).map(\.url)
        let error = await Remover.moveToTrash(urls)
        busy = false
        message = error ?? (chosen.count == 1 ? "\(chosen[0].name) wurde in den Papierkorb gelegt."
                                             : "\(chosen.count) Programme wurden in den Papierkorb gelegt.")
        if error == nil {
            selection = []
            leftovers = []
        }
        await loadApps()
        DiskModel.shared.refresh()
    }

    @Published var deadLogins: [String] = []
    @Published var loginResetRunning = false

    func scanOrphans() async {
        orphanBusy = true
        deadLogins = await Task.detached { AppScanner.deadLoginItems() }.value
        let installed = apps.isEmpty ? await Task.detached { AppScanner.findApps() }.value : apps
        let found = await Task.detached { AppScanner.orphans(installed: installed) }.value
        let s = await DiskUsage.sizes(found.map { $0.0.path })
        orphans = found.map { Leftover(url: $0.0, size: s[$0.0.path] ?? 0, note: $0.1, selected: $0.2) }
            .sorted { $0.size > $1.size }
        orphanBusy = false
        orphansScanned = true
    }

    /// Apple lets nobody delete a single login item entry; only the whole list can be reset
    /// (needs the password once, in Terminal). Programs that still exist register again by themselves.
    func resetLoginItems() {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("MacCleaner-Anmeldeobjekte.command")
        let text = """
        #!/bin/sh
        clear
        echo "MacCleaner räumt die Liste der Anmeldeobjekte auf."
        echo "Bitte dein Mac-Passwort eingeben (man sieht beim Tippen nichts) und Enter drücken:"
        echo
        if sudo /usr/bin/sfltool resetbtm; then
          echo; echo "Fertig. Bitte den Mac jetzt neu starten. Dieses Fenster kannst du schließen."
        else
          echo; echo "Hat nicht geklappt – nichts wurde verändert. Dieses Fenster kannst du schließen."
        fi
        """
        do {
            try text.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        } catch { message = "Konnte das Terminal nicht vorbereiten."; return }
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        loginResetRunning = true
        let before = deadLogins
        Task {
            // Wait (up to 5 min) until the dead entries are gone, then put MacCleaner back in the list.
            for _ in 0..<150 {
                try? await Task.sleep(for: .seconds(2))
                let still = await Task.detached { AppScanner.deadLoginItems() }.value
                if !still.contains(where: before.contains) {
                    LoginItem.repairAtLaunch()
                    deadLogins = []
                    message = "Anmeldeobjekte aufgeräumt – bitte den Mac neu starten."
                    break
                }
            }
            loginResetRunning = false
        }
    }

    func removeOrphans() async {
        orphanBusy = true
        let error = await Remover.moveToTrash(orphans.filter(\.selected).map(\.url))
        message = error ?? "Ausgewählte Reste wurden in den Papierkorb gelegt."
        await scanOrphans()
    }
}
