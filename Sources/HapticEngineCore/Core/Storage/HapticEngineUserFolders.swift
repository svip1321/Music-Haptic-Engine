import Foundation

/// The Files app gets the app's actual Documents directory through the
/// two Info.plist File Sharing flags. Make both public subdirectories before
/// root tabs or onboarding appear; tolerate protected-data delays by retrying.
public enum HapticEngineUserFolders {
    public static func prepare() throws {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            throw CocoaError(.fileNoSuchFile)
        }
        try prepare(documents: documents)
    }

    static func prepare(documents input: URL) throws {
        let fm = FileManager.default
        let documents = input.resolvingSymlinksInPath().standardizedFileURL
        try fm.createDirectory(at: documents, withIntermediateDirectories: true)
        func ensure(_ folder: URL) throws {
            if fm.fileExists(atPath: folder.path) {
                let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isDirectory == true, values.isSymbolicLink != true else { throw CocoaError(.fileWriteInvalidFileName) }
            } else {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            }
        }
        let music = documents.appendingPathComponent("音乐", isDirectory: true)
        let model = documents.appendingPathComponent("model", isDirectory: true)
        try ensure(music)
        try ensure(model)

        // One-time migration ONLY from this independent app's 1.0.3 nesting.
        // Never read models using the old location, and never overwrite a
        // user-installed file. Existing conflicts remain untouched there.
        let recentParent = documents.appendingPathComponent("HapticEngine", isDirectory: true)
        let recent = recentParent.appendingPathComponent("model", isDirectory: true)
        if fm.fileExists(atPath: recent.path),
           recent.resolvingSymlinksInPath().path == recent.path {
            let values = try recent.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values.isDirectory == true, values.isSymbolicLink != true {
                for file in try fm.contentsOfDirectory(at: recent, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [.skipsHiddenFiles]) {
                    if (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { continue }
                    let target = model.appendingPathComponent(file.lastPathComponent)
                    if !fm.fileExists(atPath: target.path) { try? fm.moveItem(at: file, to: target) }
                }
                if (try? fm.contentsOfDirectory(atPath: recent.path).isEmpty) == true { try? fm.removeItem(at: recent) }
                if (try? fm.contentsOfDirectory(atPath: recentParent.path).isEmpty) == true { try? fm.removeItem(at: recentParent) }
            }
        }
        // Keep the real Files container discoverable even with an empty library.
        // No music, lyrics or models are embedded; these are plain read-only guides.
        for (folder, text) in [
            (music, "把本地音乐、同名歌词与封面放入此文件夹，回到触感引擎后自动识别。\n"),
            (model, "把本地模型 ONNX、配置及所需词典放入此文件夹。打开触感引擎的设置 → 模型管理检查文件。\n")
        ] {
            let guide = folder.appendingPathComponent("README.txt")
            if !fm.fileExists(atPath: guide.path) {
                try Data(text.utf8).write(to: guide, options: .withoutOverwriting)
            }
        }
    }
}
