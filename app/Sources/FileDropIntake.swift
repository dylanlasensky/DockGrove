import AppKit
import UniformTypeIdentifiers

enum FileDropIntake {
    /// Request every URL while the drop is active. Finder can deliver them in a different order.
    @MainActor static func receive(_ providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) -> Bool {
        let identifier = UTType.fileURL.identifier
        let supported = providers.filter { $0.hasItemConformingToTypeIdentifier(identifier) }
        guard !supported.isEmpty else { return false }
        var urls = [URL?](repeating: nil, count: supported.count)
        var remaining = supported.count
        for (index, provider) in supported.enumerated() {
            provider.loadDataRepresentation(forTypeIdentifier: identifier) { data, _ in
                let url = data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                Task { @MainActor in
                    urls[index] = url
                    remaining -= 1
                    guard remaining == 0 else { return }
                    let ordered = urls.compactMap { $0 }
                    let existing = await Task.detached(priority: .userInitiated) { existingURLs(ordered) }.value
                    completion(existing)
                }
            }
        }
        return true
    }

    static func existingURLs(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.compactMap { url in
            guard url.isFileURL, url.host.map({ $0.isEmpty || $0 == "localhost" }) != false else { return nil }
            let normalized = url.standardizedFileURL
            guard FileManager.default.fileExists(atPath: normalized.path), seen.insert(normalized.path).inserted else { return nil }
            return normalized
        }
    }
}
