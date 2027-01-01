import AppleArchive
import Foundation
import System

/// Egy ingatlan mappája egyetlen `.hazfelmero` fájlban (Apple Archive, LZFSE).
/// Az első bejegyzés a `hazfelmero.json` (formátumverzió, darabszám), utána a mappa sima fájljai és almappái.
public enum ProjectArchive {
    public static let fileExtension = "hazfelmero"
    static let formatVersion = 1
    static let manifestName = "hazfelmero.json"
    private static let projectName = "project.json"
    private static let temporaryPrefix = "modell-ideiglenes-"

    private static let maxEntries = 200_000, maxDepth = 4
    private static let maxFile: UInt64 = 2 << 30, maxTotal: UInt64 = 32 << 30, maxJSON: UInt64 = 64 << 20
    private static let chunk = 1 << 20

    private static var typ: ArchiveHeader.FieldKey { .init("TYP") }
    private static var pat: ArchiveHeader.FieldKey { .init("PAT") }
    private static var dat: ArchiveHeader.FieldKey { .init("DAT") }

    public enum Failure: LocalizedError, Equatable {
        case cannotOpen, notArchive, damaged, newerFormat, unsafe, tooLarge, badProject, noSpace
        public var errorDescription: String? {
            switch self {
            case .cannotOpen: "A fájl nem nyitható meg."
            case .notArchive: "Ez nem Házfelmérő-fájl, vagy az eleje sérült."
            case .damaged: "A fájl sérült vagy csonka. Készítsd el és vidd át újra."
            case .newerFormat: "Ezt a fájlt az app újabb változata készítette. Frissítsd az appot ezen az eszközön."
            case .unsafe: "A fájl nem megengedett elemet tartalmaz (hivatkozást vagy a mappán kívülre mutató útvonalat), ezért nem tölthető be."
            case .tooLarge: "A fájl tartalma irreálisan nagy, ezért nem tölthető be."
            case .badProject: "Az ingatlan adatai nem olvashatók. Ha a fájl újabb appal készült, frissítsd az appot ezen az eszközön."
            case .noSpace: "Nincs elég szabad hely."
            }
        }
    }

    private struct Manifest: Codable { var version: Int; var files: Int? }
    private struct Entry { var path: String; var url: URL; var isDirectory: Bool }

    // MARK: Írás

    /// A teljes mappát csomagolja; `includePhotos == false` esetén a 3D-modellhez készült képek és mélységek kimaradnak.
    public static func write(folder: URL, to file: URL, includePhotos: Bool) throws {
        guard FileManager.default.fileExists(atPath: folder.appending(path: projectName).path) else { throw CocoaError(.fileNoSuchFile) }
        let entries = try list(folder, prefix: "", includePhotos: includePhotos)
        do {
            try encode(entries, to: file)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    private static func list(_ folder: URL, prefix: String, includePhotos: Bool) throws -> [Entry] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey]
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
        var out: [Entry] = []
        let inModel = folder.lastPathComponent.hasPrefix("modell-") && !prefix.isEmpty
        for u in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = u.lastPathComponent, path = prefix + name
            // A szimbolikus hivatkozás se nem mappa, se nem sima fájl: kimarad.
            let v = try u.resourceValues(forKeys: keys)
            if v.isDirectory == true {
                if name.hasPrefix(temporaryPrefix) { continue }
                out.append(Entry(path: path, url: u, isDirectory: true))
                out += try list(u, prefix: path + "/", includePhotos: includePhotos)
            } else if v.isRegularFile == true {
                if prefix.isEmpty && name == manifestName { continue }
                if !includePhotos && inModel && (name == "kockak.json" || name.hasPrefix("kep-") || name.hasPrefix("melyseg-")) { continue }
                out.append(Entry(path: path, url: u, isDirectory: false))
            }
        }
        return out
    }

    private static func encode(_ entries: [Entry], to file: URL) throws {
        guard let output = ArchiveByteStream.fileStream(path: FilePath(file.path), mode: .writeOnly, options: [.create, .truncate],
                                                        permissions: FilePermissions(rawValue: 0o644)) else { throw Failure.cannotOpen }
        defer { try? output.close() }
        guard let compressed = ArchiveByteStream.compressionStream(using: .lzfse, writingTo: output) else { throw Failure.cannotOpen }
        defer { try? compressed.close() }
        guard let archive = ArchiveStream.encodeStream(writingTo: compressed) else { throw Failure.cannotOpen }
        var closed = false
        defer { if !closed { try? archive.close() } }

        let manifest = try JSONEncoder().encode(Manifest(version: formatVersion, files: entries.count))
        try archive.writeHeader(header(manifestName, size: UInt64(manifest.count)))
        try manifest.withUnsafeBytes { try archive.writeBlob(key: dat, from: $0) }

        var buffer = [UInt8](repeating: 0, count: chunk)
        for e in entries {
            try Task.checkCancellation()
            if e.isDirectory { try archive.writeHeader(header(e.path, size: nil)); continue }
            let input = try FileHandle(forReadingFrom: e.url)
            defer { try? input.close() }
            var left = try input.seekToEnd()
            try input.seek(toOffset: 0)
            try archive.writeHeader(header(e.path, size: left))
            while left > 0 {
                let n = try buffer.withUnsafeMutableBytes { b in
                    try FileDescriptor(rawValue: input.fileDescriptor).read(into: UnsafeMutableRawBufferPointer(rebasing: b[..<Int(min(left, UInt64(chunk)))]))
                }
                // Közben rövidült a fájl.
                guard n > 0 else { throw CocoaError(.fileReadUnknown) }
                try buffer.withUnsafeBytes { try archive.writeBlob(key: dat, from: UnsafeRawBufferPointer(rebasing: $0[..<n])) }
                left -= UInt64(n)
            }
        }
        // A lezárások hibája is számít: ekkor íródik ki a vége.
        closed = true
        try archive.close()
        try compressed.close()
        try output.close()
    }

    private static func header(_ path: String, size: UInt64?) -> ArchiveHeader {
        let h = ArchiveHeader()
        let type: ArchiveHeader.EntryType = size == nil ? .directory : .regularFile
        h.append(.uint(key: typ, value: UInt64(type.rawValue)))
        h.append(.string(key: pat, value: path))
        if let size { h.append(.blob(key: dat, size: size)) }
        return h
    }

    // MARK: Olvasás

    /// Kicsomagolja és ellenőrzi; `folder` még nem létező mappa. Hiba esetén semmi nem marad utána.
    /// A fájlt megbízhatatlan bemenetként kezeli: csak sima fájlt és mappát hoz létre, a mappán belül.
    public static func read(_ file: URL, into folder: URL) throws -> Project {
        guard !FileManager.default.fileExists(atPath: folder.path) else { throw CocoaError(.fileWriteFileExists) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try extract(file, into: folder)
            return try validate(folder)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            switch error {
            case is Failure, is CancellationError: throw error
            case Errno.noSpace: throw Failure.noSpace
            case Errno.fileExists, Errno.notDirectory, Errno.isDirectory: throw Failure.unsafe
            case is ArchiveError: throw Failure.damaged
            default: throw error
            }
        }
    }

    private static func extract(_ file: URL, into folder: URL) throws {
        guard let input = ArchiveByteStream.fileStream(path: FilePath(file.path), mode: .readOnly, options: [],
                                                       permissions: FilePermissions(rawValue: 0o644)) else { throw Failure.cannotOpen }
        defer { try? input.close() }
        guard let plain = ArchiveByteStream.decompressionStream(readingFrom: input) else { throw Failure.notArchive }
        defer { try? plain.close() }
        guard let archive = ArchiveStream.decodeStream(readingFrom: plain) else { throw Failure.notArchive }
        defer { try? archive.close() }

        var buffer = [UInt8](repeating: 0, count: chunk)

        // Az első bejegyzés a leíró; enélkül nem a mi fájlunk.
        let manifest: Manifest
        do {
            guard let h = try archive.readHeader(), string(h) == manifestName, let size = blobSize(h), size < 4096 else { throw Failure.notArchive }
            var data = [UInt8](repeating: 0, count: Int(size))
            try data.withUnsafeMutableBytes { try archive.readBlob(key: dat, into: $0) }
            manifest = try JSONDecoder().decode(Manifest.self, from: Data(data))
        } catch {
            throw Failure.notArchive
        }
        guard manifest.version <= formatVersion else { throw Failure.newerFormat }
        guard let expected = manifest.files, expected >= 0 else { throw Failure.damaged }
        guard expected <= maxEntries else { throw Failure.tooLarge }

        var count = 0, total: UInt64 = 0
        while let h = try archive.readHeader() {
            try Task.checkCancellation()
            count += 1
            guard count <= expected else { throw Failure.damaged }
            guard let path = string(h), case .uint(_, let type)? = h.field(forKey: typ) else { throw Failure.damaged }
            let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard parts.count <= maxDepth, parts.allSatisfy(isPlainName) else { throw Failure.unsafe }
            let target = parts.reduce(folder) { $0.appending(path: $1) }

            if type == UInt64(ArchiveHeader.EntryType.directory.rawValue) {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            } else if type == UInt64(ArchiveHeader.EntryType.regularFile.rawValue) {
                guard var left = blobSize(h) else { throw Failure.damaged }
                guard left <= maxFile, total + left <= maxTotal else { throw Failure.tooLarge }
                total += left
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                let out = try FileDescriptor.open(FilePath(target.path), .writeOnly, options: [.create, .exclusiveCreate],
                                                  permissions: FilePermissions(rawValue: 0o644))
                try out.closeAfter {
                    while left > 0 {
                        let n = Int(min(left, UInt64(chunk)))
                        try buffer.withUnsafeMutableBytes { try archive.readBlob(key: dat, into: UnsafeMutableRawBufferPointer(rebasing: $0[..<n])) }
                        _ = try buffer.withUnsafeBytes { try out.writeAll(UnsafeRawBufferPointer(rebasing: $0[..<n])) }
                        left -= UInt64(n)
                    }
                }
            } else {
                throw Failure.unsafe
            }
        }
        guard count == expected else { throw Failure.damaged }
    }

    private static func string(_ h: ArchiveHeader) -> String? {
        if case .string(_, let s)? = h.field(forKey: pat) { s } else { nil }
    }
    private static func blobSize(_ h: ArchiveHeader) -> UInt64? {
        if case .blob(_, let size, _)? = h.field(forKey: dat) { size } else { nil }
    }
    private static func isPlainName(_ s: String) -> Bool {
        !s.isEmpty && s != "." && s != ".." && s.utf8.count <= 255 && !s.contains("/") && !s.contains("\0")
    }

    private static func validate(_ folder: URL) throws -> Project {
        let url = folder.appending(path: projectName)
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, UInt64(size) <= maxJSON,
              let project = try? JSONDecoder().decode(Project.self, from: Data(contentsOf: url)) else { throw Failure.badProject }
        // A hivatkozott fájlnevekkel az app olvas és töröl is: nem mutathatnak ki a mappából.
        for room in project.levels.flatMap(\.rooms) {
            guard [room.captureFile, room.pointsFile].compactMap({ $0 }).allSatisfy(isPlainName) else { throw Failure.unsafe }
        }
        return project
    }
}
