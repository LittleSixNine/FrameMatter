//  Library.swift — the folder is the session. One file or one folder (no
//  subfolders), listed and sorted once.

import AppKit
import UniformTypeIdentifiers

enum Library {
    private static func isPhoto(_ url: URL) -> Bool {
        guard ImageDecoder.openable.contains(url.pathExtension.lowercased()),
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
        if info.isSymbolicLink == true {
            return (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
        return info.isRegularFile == true
    }

    static func frames(at url: URL) -> [Frame] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return [] }
        if !isDir.boolValue {
            return isPhoto(url) ? [Frame(id: url)] : []
        }
        let items = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])) ?? []
        return items
            .filter(isPhoto)
            .sorted(by: FrameOrder.byName)
            .map { Frame(id: $0) }
    }

    @MainActor
    static func chooseFilesOrFolder() -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = "Open a folder of negatives, or one or more image files."
        panel.allowedContentTypes = [.folder, .image, .rawImage, .tiff, .png, .jpeg, .heic]
        return panel.runModal() == .OK ? panel.urls : []
    }

    /// Expand a drop / open selection into frames: folders list, files pass.
    static func frames(from urls: [URL], recursive: Bool = false) -> [Frame] {
        var seen = Set<URL>()
        var out: [Frame] = []
        for u in urls {
            var batch = frames(at: u)
            if recursive, (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
               let walker = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
                batch = []
                for case let file as URL in walker where isPhoto(file) {
                    batch.append(Frame(id: file))
                }
                batch.sort { $0.id.path.localizedStandardCompare($1.id.path) == .orderedAscending }
            }
            for f in batch where seen.insert(f.id.standardizedFileURL).inserted {
                out.append(f)
            }
        }
        return out
    }
}
