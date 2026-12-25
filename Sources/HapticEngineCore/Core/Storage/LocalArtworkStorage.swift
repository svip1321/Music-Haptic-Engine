import Foundation
import CryptoKit
import ImageIO

enum LocalArtworkStorage {
    private static var directory: URL {
        URL.applicationSupportDirectory.appending(path: "MusicCloudCovers", directoryHint: .isDirectory)
    }

    private static func path(_ scope: String) -> URL {
        let key = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: key + ".jpg")
    }

    static func existing(_ scope: String) -> URL? {
        let file = path(scope)
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
              values.isRegularFile == true,
              let date = values.contentModificationDate else { return nil }
        var parts = URLComponents(url: file, resolvingAgainstBaseURL: false)
        parts?.fragment = String(date.timeIntervalSince1970)
        return parts?.url ?? file
    }

    /// App container paths can change during an update; use only a validated
    /// app-owned cache filename, never a stale absolute sandbox path.
    static func rebased(_ address: String?) -> URL? {
        guard let address, let old=URL(string:address),old.isFileURL,
              old.deletingLastPathComponent().lastPathComponent == directory.lastPathComponent,
              old.lastPathComponent.range(of:#"^[0-9a-f]{64}\.jpg$"#,options:.regularExpression) != nil else {return nil}
        let file=directory.appendingPathComponent(old.lastPathComponent)
        guard let values=try? file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.contentModificationDateKey]),
              values.isRegularFile == true,values.isSymbolicLink != true else {return nil}
        var components=URLComponents(url:file,resolvingAgainstBaseURL:false)
        if let date=values.contentModificationDate {components?.fragment=String(date.timeIntervalSince1970)}
        return components?.url ?? file
    }

    static func read(_ url: URL) throws -> Data {
        let file = URL(fileURLWithPath: url.path).standardizedFileURL
        guard file.deletingLastPathComponent().path == directory.standardizedFileURL.path,
              file.lastPathComponent.range(of: #"^[0-9a-f]{64}\.jpg$"#, options: .regularExpression) != nil,
              (try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).map({
                  $0.isRegularFile == true && $0.isSymbolicLink != true
              }) == true else { throw CocoaError(.fileReadNoPermission) }
        return try Data(contentsOf: file)
    }

    static func write(_ bytes: Data, scope: String) throws -> URL {
        let file = path(scope)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try bytes.write(to: file, options: .atomic)
        return existing(scope) ?? file
    }

    static func load(_ data: Data) throws -> CGImage {
        guard data.count <= 64 * 1024 * 1024,
              let src = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 4096
              ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
        return image
    }
}

