import AppKit

extension DockModel {
    /// Opens the floating Applications chooser; adding or replacing tiles needs an active licence.
    func showAppLauncher(_ mode: AppsLauncher.Mode = .launch, query: String = "") {
        guard mode == .launch || canUseFeatures else { settingsAction?(); return }
        systemError = nil
        AppsLauncher.shared.show(model: self, mode: mode, query: query)
    }
    func showAppPicker(replacing: DockApp? = nil) { showAppLauncher(replacing.map { .replace($0) } ?? .add) }
    func pickApplicationFile() -> DockApp? {
        chooseApplicationFile("Choose an application for your Dock.").map { DockApp(url: $0.standardizedFileURL) }
    }
    /// Finder can supply several files in a single drop. One drop is one undo step.
    func pinDroppedApplications(_ urls: [URL]) -> DockApp? {
        guard canUseFeatures else { return nil }
        var seen = Set(apps.map(\.id))
        let available = urls.filter { $0.isFileURL && $0.pathExtension.lowercased() == "app" }
            .map { DockApp(url: $0.standardizedFileURL) }
            .filter(\.isAvailable)
        let additions = available.filter { seen.insert($0.id).inserted }
        if let first = additions.first {
            rememberTileOrder()
            apps.append(contentsOf: additions)
            persistApps()
            systemError = nil
            return first
        }
        // Dropping an existing pin leads back to its page without changing its position.
        return available.first
    }

    @discardableResult func chooseApp(_ app: DockApp, replacing old: DockApp?) -> Bool {
        guard canUseFeatures else { systemError = "Activate DockGrove to change apps."; return false }
        guard app.isAvailable else { systemError = "This application is no longer installed."; return false }
        guard !apps.contains(app) else { systemError = "That application is already in the Dock."; return false }
        if let old {
            guard let index = apps.firstIndex(of: old) else { systemError = "The original tile changed. Close and try again."; return false }
            rememberTileOrder()
            let oldID = "app:" + old.id
            let newID = "app:" + app.id
            let order = savedAndVisibleEntryIDs
            apps[index] = app
            entryOrder = order.filter { $0 != newID }.map { $0 == oldID ? newID : $0 }
        } else { rememberTileOrder(); apps.append(app) }
        persistApps(); systemError = nil; return true
    }
}
