import Foundation

/// Re-signed installations may have no App Groups entitlement. In that case
/// the main app must use its own sandbox; extensions cannot share that data.
public enum SGAppStorage {
    public static func resolve(
        appGroupIdentifier: String,
        groupContainer: (String) -> URL?,
        privateContainer: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        if let shared = groupContainer(appGroupIdentifier) {
            return shared
        }
        let standalone = privateContainer.appendingPathComponent("VasyagramData", isDirectory: true)
        let dataPath = "telegram-data"
        if !fileManager.fileExists(atPath: standalone.path), fileManager.fileExists(atPath: privateContainer.path) {
            // When the signer reuses the same sandbox, keep the previous local database.
            // Migrate only an unambiguous app-specific container and leave other files alone.
            let previousContainers = try fileManager.contentsOfDirectory(at: privateContainer, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]).filter { candidate in
                guard candidate.lastPathComponent.hasSuffix("gramData"), candidate.lastPathComponent != standalone.lastPathComponent,
                      let values = try? candidate.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      values.isDirectory == true, values.isSymbolicLink != true else { return false }
                var isDirectory: ObjCBool = false
                return fileManager.fileExists(atPath: candidate.appendingPathComponent(dataPath).path, isDirectory: &isDirectory) && isDirectory.boolValue
            }
            if previousContainers.count == 1, let previous = previousContainers.first {
                try fileManager.moveItem(at: previous, to: standalone)
            }
        }
        try fileManager.createDirectory(at: standalone, withIntermediateDirectories: true, attributes: nil)
        return standalone
    }
}
