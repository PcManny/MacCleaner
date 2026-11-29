import Foundation

/// Runs every scanner once without changing anything and prints a summary.
/// Start with: /Applications/MacCleaner.app/Contents/MacOS/MacCleaner --selftest
enum SelfTest {
    @MainActor
    static func run() async {
        func line(_ s: String) { print(s); fflush(stdout) }

        DiskModel.shared.refresh()
        line("== Speicher: \(Fmt.bytes(DiskModel.shared.free)) frei von \(Fmt.bytes(DiskModel.shared.total))")

        let clean = CleanupModel.shared
        await clean.scan()
        line("== Aufräumen (vorausgewählt: \(Fmt.bytes(clean.selectedTotal)))")
        for c in clean.categories {
            line("  \(c.selected ? "[x]" : "[ ]") \(c.name): \(Fmt.bytes(c.total)) in \(c.items.count) Einträgen\(c.noAccess ? " – KEIN ZUGRIFF" : "")")
        }

        let apps = AppScanner.findApps()
        line("== Programme: \(apps.count) gefunden")
        for app in apps.filter({ $0.bundleID != nil }).prefix(3) {
            let found = AppScanner.leftovers(for: app)
            line("  \(app.name) (\(app.bundleID ?? "-")): \(found.filter { $0.2 }.count) Reste, \(found.filter { !$0.2 }.count) vom Hersteller")
            for f in found.prefix(8) { line("     \(mark(f.2)) \(Fmt.path(f.0.path))") }
        }
        let orphans = AppScanner.orphans(installed: apps)
        line("== Reste ohne Programm: \(orphans.count)")
        line("== Tote Anmeldeobjekte: \(AppScanner.deadLoginItems().joined(separator: ", "))")
        // Sample as written by sfltool: an app in the emptied Trash (dead), MacCleaner (alive),
        // an app on an unplugged drive (not dead) and a plug-in with a relative URL (ignored).
        let uid = getuid()
        let sample = """
         #1:
                         Name: Beispiel VPN
                         Type: app (0x2)
                          URL: /Users/\(uid)/.Trash/Beispiel VPN.app
         #2:
                         Name: MacCleaner
                         Type: app (0x2)
                          URL: \(Bundle.main.bundlePath)
         #3:
                         Name: Auf USB
                         Type: app (0x2)
                          URL: /Volumes/Nicht-Angesteckt-XYZ/Auf USB.app
         #4:
                         Name: Vorschau.appex
                         Type: quicklook (0x800)
                          URL: Contents/PlugIns/Vorschau.appex
        """
        let found = AppScanner.deadLoginItems(dump: sample)
        line("== Probe tote Anmeldeobjekte: \(found == ["Beispiel VPN"] ? "OK" : "FEHLER \(found)")")
        for o in orphans.prefix(15) { line("  \(o.2 ? "[x]" : "[ ]") \(Fmt.path(o.0.path)) – \(o.1)") }

        let big = await SpaceScanner.bigFiles(minBytes: 1_000_000_000)
        line("== Dateien > 1 GB: \(big.count)")
        for b in big.prefix(5) { line("  \(Fmt.bytes(b.size))  \(Fmt.path(b.url.path))") }

        let dl = await SpaceScanner.children(of: home.appendingPathComponent("Downloads"))
        line("== Größte Einträge in ~/Downloads: \(dl.prefix(3).map { "\($0.url.lastPathComponent) \(Fmt.bytes($0.size))" }.joined(separator: ", "))")

        let sec = SecurityModel.shared
        await sec.scan()
        line("== Sicherheit: \(sec.statusText)")
        for c in sec.checks where c.level >= .warn { line("  ⚠️ \(c.title): \(c.detail)") }
        for a in sec.autostart where a.level >= .info { line("  [\(a.level)] \(a.label): \(a.note)") }
        line("  Autostart gesamt: \(sec.autostart.count), davon OK: \(sec.autostart.filter { $0.level == .ok }.count)")
        for p in sec.processes { line("  Prozess [\(p.level)] \(Fmt.path(p.path)): \(p.note)") }

        let ms = MemoryStats.snapshot()
        line("== Arbeitsspeicher: \(Fmt.bytes(ms.used)) von \(Fmt.bytes(ms.total)) in Gebrauch, Vorrat \(Fmt.bytes(ms.cached)), Druck: \(ms.pressure.text)")
        for u in MemoryStats.topUsers(limit: 5) { line("  \(Fmt.bytes(u.bytes))  \(u.name) (\(u.processes) Prozesse)") }

        let mal = MalwareModel.shared
        await mal.scan()
        line("== Malware-Suche: \(mal.statusText) · XProtect \(mal.protection.xprotect), Auto-Updates: \(mal.protection.autoUpdates ? "an" : "AUS")")
        for t in mal.threats where t.kind != .extensions || t.level >= .warn {
            line("  [\(t.level)] \(t.kind.rawValue): \(t.title) – \(t.detail.replacingOccurrences(of: "\n", with: " | "))")
        }
        line("  Browser-Erweiterungen: \(mal.threats.filter { $0.kind == .extensions }.map(\.title).joined(separator: ", "))")

        line("== Wartung: \(MaintenanceModel.shared.tasks.map(\.title).joined(separator: ", "))")
    }

    private static func mark(_ preselected: Bool) -> String { preselected ? "[x]" : "[ ]" }
}
