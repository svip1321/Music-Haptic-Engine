import Foundation
import AVFoundation

/// Shared, testable index for Files imports and audio selected through the document picker.
enum LocalAudioFileIndex {
    static let folderName = "音乐"
    static let audioExtensions: Set<String> = [
        "flac", "mp3", "m4a", "wav", "aiff", "aif", "alac", "aac", "caf",
        "aifc", "m4b", "mp4", "mp2", "mpa", "au", "snd", "ac3", "eac3",
        "ogg", "oga", "opus", "wma", "ape"
    ]
    struct Candidate: Sendable {
        let path: String
        let url: URL
        let bytes: Int
        let modified: Date?
    }
    static func canonicalRoot(_ documents: URL) -> URL {
        documents.resolvingSymlinksInPath().standardizedFileURL
    }

    /// Containment is checked component-by-component, rather than comparing
    /// two differently normalized URL strings. Never follow symlinks.
    static func resolve(documents: URL, relative: String) -> URL? {
        let pieces=relative.components(separatedBy:"/")
        guard let first=pieces.first, pieces.count==1 || first==folderName,
              pieces.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".") }),
              audioExtensions.contains(URL(fileURLWithPath:relative).pathExtension.lowercased()) else { return nil }
        let root=canonicalRoot(documents)
        var file=root
        for (index,part) in pieces.enumerated() {
            file=file.appendingPathComponent(part,isDirectory:index < pieces.count-1)
            guard let attrs=try? FileManager.default.attributesOfItem(atPath:file.path),
                  let type=attrs[.type] as? FileAttributeType,
                  type == (index < pieces.count-1 ? .typeDirectory : .typeRegular) else { return nil }
        }
        let resolved=file.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.pathComponents.starts(with:root.pathComponents),
              resolved.pathComponents.count==root.pathComponents.count+pieces.count else{return nil}
        return resolved
    }

    static func discover(documents: URL) throws -> [Candidate] {
        let fm=FileManager.default
        let root=canonicalRoot(documents)
        let music=root.appendingPathComponent(folderName,isDirectory:true)
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        if !fm.fileExists(atPath:music.path) {
            try fm.createDirectory(at:music,withIntermediateDirectories:true)
        }
        let keys:Set<URLResourceKey>=[.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.contentModificationDateKey]
        var result:[Candidate]=[]
        func add(_ url:URL, relative:String) {
            guard audioExtensions.contains(url.pathExtension.lowercased()),
                  let checked=resolve(documents:root,relative:relative),
                  let attrs=try? fm.attributesOfItem(atPath:checked.path) else{return}
            let bytes=(attrs[.size] as? NSNumber)?.intValue ?? 0
            result.append(.init(path:relative.precomposedStringWithCanonicalMapping,url:checked,bytes:bytes,modified:attrs[.modificationDate] as? Date))
        }
        for url in try fm.contentsOfDirectory(at:root,includingPropertiesForKeys:Array(keys),options:[.skipsHiddenFiles]) {
            add(url,relative:url.lastPathComponent)
        }
        // enumerator(atPath:) returns root-relative names. Apple's URL
        // enumerator may hand back /private/var while the Documents URL
        // uses /var; comparing their absolute prefixes silently lost all songs.
        if let attrs=try? fm.attributesOfItem(atPath:music.path), attrs[.type] as? FileAttributeType == .typeDirectory,
           let iter=fm.enumerator(atPath:music.path) {
            while let name=iter.nextObject() as? String {
                let parts=name.components(separatedBy:"/")
                guard parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && $0 != ".." }) else {
                    iter.skipDescendants();continue
                }
                let url=parts.reduce(music) { $0.appendingPathComponent($1) }
                if (try? fm.attributesOfItem(atPath:url.path)[.type] as? FileAttributeType) == .typeSymbolicLink {
                    iter.skipDescendants();continue
                }
                add(url,relative:folderName+"/"+name)
            }
        }
        return result
    }

    /// A media file can have valid AVAsset audio even when AVAudioFile cannot
    /// open that particular container directly. Distinguish recognized tracks
    /// from corrupt/unfinished files; never require metadata or artist tags.
    static func duration(_ url:URL) async -> TimeInterval? {
        let asset=AVURLAsset(url:url)
        if let seconds=try? await asset.load(.duration).seconds,
           seconds.isFinite,seconds>0,seconds<360_000,
           let tracks=try? await asset.loadTracks(withMediaType:.audio),!tracks.isEmpty {
            return seconds
        }
        if let audio=try? AVAudioFile(forReading:url),audio.length>0,audio.processingFormat.sampleRate>0 {
            let seconds=Double(audio.length)/audio.processingFormat.sampleRate
            if seconds.isFinite,seconds>0,seconds<360_000 { return seconds }
        }
        return nil
    }

    /// Copy through the file provider's coordinated access first. Movie/audio
    /// codecs and tags are checked only on the completed local copy.
    static func copyPickedFile(_ url:URL,documents:URL) throws -> Candidate {
        guard audioExtensions.contains(url.pathExtension.lowercased()) else { throw CocoaError(.fileReadUnknown) }
        let scoped=url.startAccessingSecurityScopedResource()
        defer { if scoped {url.stopAccessingSecurityScopedResource()} }
        let root=canonicalRoot(documents)
        let fm=FileManager.default
        let music=root.appendingPathComponent(folderName,isDirectory:true)
        let importRoot=music.appendingPathComponent("导入",isDirectory:true)
        func ensureSafeDirectory(_ dir:URL) throws {
            if fm.fileExists(atPath:dir.path) {
                let attrs=try fm.attributesOfItem(atPath:dir.path)
                guard attrs[.type] as? FileAttributeType == .typeDirectory else { throw CocoaError(.fileWriteInvalidFileName) }
            } else { try fm.createDirectory(at:dir,withIntermediateDirectories:true) }
        }
        try ensureSafeDirectory(root)
        try ensureSafeDirectory(music)
        try ensureSafeDirectory(importRoot)
        let selected=url.resolvingSymlinksInPath().standardizedFileURL
        let prefix=music.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        if selected.pathComponents.starts(with:prefix),selected.pathComponents.count>prefix.count {
            let relative=([folderName]+Array(selected.pathComponents.dropFirst(prefix.count))).joined(separator:"/")
            if let checked=resolve(documents:root,relative:relative),let attrs=try? fm.attributesOfItem(atPath:checked.path) {
                return .init(path:relative.precomposedStringWithCanonicalMapping,url:checked,bytes:(attrs[.size] as? NSNumber)?.intValue ?? 0,modified:attrs[.modificationDate] as? Date)
            }
        }
        let token=UUID().uuidString
        let filename=url.lastPathComponent.precomposedStringWithCanonicalMapping
        let relative=folderName+"/导入/"+token+"/"+filename
        let folder=importRoot.appendingPathComponent(token,isDirectory:true)
        let target=folder.appendingPathComponent(filename)
        try ensureSafeDirectory(folder)
        var error:NSError?,operationError:Error?
        NSFileCoordinator().coordinate(readingItemAt:url,options:.withoutChanges,error:&error) { coordinated in
            do { try FileManager.default.copyItem(at:coordinated,to:target) }
            catch { operationError=error }
        }
        if let error {try? FileManager.default.removeItem(at:folder);throw error}
        if let operationError {try? FileManager.default.removeItem(at:folder);throw operationError}
        guard let checked=resolve(documents:root,relative:relative),
              let attrs=try? FileManager.default.attributesOfItem(atPath:checked.path) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return .init(path:relative,url:checked,bytes:(attrs[.size] as? NSNumber)?.intValue ?? 0,modified:attrs[.modificationDate] as? Date)
    }
}
