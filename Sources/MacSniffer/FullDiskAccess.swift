import AppKit

enum FullDiskAccess {
    /// Probes locations that are readable only with Full Disk Access.
    static func isGranted() -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser
        if (try? FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent("Library/Safari").path)) != nil {
            return true
        }
        let tcc = home.appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db")
        if let handle = try? FileHandle(forReadingFrom: tcc) {
            try? handle.close()
            return true
        }
        return false
    }

    @MainActor static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}
