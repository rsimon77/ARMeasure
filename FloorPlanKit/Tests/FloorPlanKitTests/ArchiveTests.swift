import AppleArchive
import Foundation
import System
import Testing
@testable import FloorPlanKit

private var fm: FileManager { .default }

private func temporary() throws -> URL {
    let u = fm.temporaryDirectory.appending(path: "archiv-\(UUID().uuidString)", directoryHint: .isDirectory)
    try fm.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

private func put(_ data: Data, _ path: String, in folder: URL) throws {
    let u = folder.appending(path: path)
    try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: u)
}

/// Relatív útvonal → tartalom.
private func contents(_ folder: URL) throws -> [String: Data] {
    var out: [String: Data] = [:]
    for p in try fm.subpathsOfDirectory(atPath: folder.path) {
        var dir: ObjCBool = false
        _ = fm.fileExists(atPath: folder.appending(path: p).path, isDirectory: &dir)
        if !dir.boolValue { out[p] = try Data(contentsOf: folder.appending(path: p)) }
    }
    return out
}

private func noise(_ n: Int) -> Data {
    var g = SystemRandomNumberGenerator()
    var d = Data(count: n)
    d.withUnsafeMutableBytes { b in
        let words = b.bindMemory(to: UInt64.self)
        for i in words.indices { words[i] = g.next() }
    }
    return d
}

private func sampleFolder(_ project: Project = SampleData.project()) throws -> URL {
    let f = try temporary()
    try put(try JSONEncoder().encode(project), "project.json", in: f)
    try put(Data("{}".utf8), "szoba-a.json", in: f)
    try put(Data(), "ures.bin", in: f)
    for n in ["kockak.json", "kep-0.heic", "melyseg-0.bin", "modell.bin", "nevek.json", "info.json"] {
        try put(Data(n.utf8), "modell-X/\(n)", in: f)
    }
    try put(Data("x".utf8), "modell-ideiglenes-1/kep-0.heic", in: f)
    return f
}

/// Kézzel összerakott archívum a rosszindulatú esetekhez.
private struct Item {
    var path: String
    var type = ArchiveHeader.EntryType.regularFile
    var data = Data()
    var link: String?
}

private func craft(_ items: [Item], version: Int = 1, files: Int? = nil, to url: URL) throws {
    let out = ArchiveByteStream.fileStream(path: FilePath(url.path), mode: .writeOnly, options: [.create], permissions: FilePermissions(rawValue: 0o644))!
    let comp = ArchiveByteStream.compressionStream(using: .lzfse, writingTo: out)!
    let enc = ArchiveStream.encodeStream(writingTo: comp)!
    let manifest = Item(path: "hazfelmero.json", data: Data("{\"version\":\(version),\"files\":\(files ?? items.count)}".utf8))
    for i in [manifest] + items {
        let h = ArchiveHeader()
        h.append(.uint(key: .init("TYP"), value: UInt64(i.type.rawValue)))
        h.append(.string(key: .init("PAT"), value: i.path))
        if let l = i.link { h.append(.string(key: .init("LNK"), value: l)) }
        if i.type == .regularFile { h.append(.blob(key: .init("DAT"), size: UInt64(i.data.count))) }
        try enc.writeHeader(h)
        if i.type == .regularFile, !i.data.isEmpty { try i.data.withUnsafeBytes { try enc.writeBlob(key: .init("DAT"), from: $0) } }
    }
    try enc.close(); try comp.close(); try out.close()
}

private func expectFailure(_ file: URL, _ expected: ProjectArchive.Failure, in work: URL, sourceLocation: SourceLocation = #_sourceLocation) {
    let into = work.appending(path: "ki")
    #expect(throws: expected, sourceLocation: sourceLocation) { _ = try ProjectArchive.read(file, into: into) }
    #expect(!fm.fileExists(atPath: into.path), sourceLocation: sourceLocation)
}

private func projectItem(_ p: Project = SampleData.project()) throws -> Item { Item(path: "project.json", data: try JSONEncoder().encode(p)) }

@Suite struct ArchiveTests {
    @Test func roundTripIsIdentical() throws {
        let project = SampleData.project()
        let source = try sampleFolder(project), work = try temporary()
        let file = work.appending(path: "a.hazfelmero")
        try ProjectArchive.write(folder: source, to: file, includePhotos: true)
        let read = try ProjectArchive.read(file, into: work.appending(path: "ki"))
        #expect(read == project)
        var expected = try contents(source)
        expected["modell-ideiglenes-1/kep-0.heic"] = nil
        #expect(try contents(work.appending(path: "ki")) == expected)
        #expect(!fm.fileExists(atPath: work.appending(path: "ki/modell-ideiglenes-1").path))
    }

    @Test func withoutPhotos() throws {
        let source = try sampleFolder(), work = try temporary()
        let file = work.appending(path: "a.hazfelmero")
        try ProjectArchive.write(folder: source, to: file, includePhotos: false)
        _ = try ProjectArchive.read(file, into: work.appending(path: "ki"))
        #expect(Set(try contents(work.appending(path: "ki")).keys) ==
            ["project.json", "szoba-a.json", "ures.bin", "modell-X/modell.bin", "modell-X/nevek.json", "modell-X/info.json"])
    }

    @Test func symlinkInSourceIsSkipped() throws {
        let source = try sampleFolder(), work = try temporary()
        try fm.createSymbolicLink(at: source.appending(path: "hivatkozas"), withDestinationURL: URL(filePath: "/etc/hosts"))
        let file = work.appending(path: "a.hazfelmero")
        try ProjectArchive.write(folder: source, to: file, includePhotos: true)
        _ = try ProjectArchive.read(file, into: work.appending(path: "ki"))
        #expect(!fm.fileExists(atPath: work.appending(path: "ki/hivatkozas").path))
    }

    @Test func largeFile() throws {
        let source = try sampleFolder(), work = try temporary()
        let big = noise(40 << 20)
        try put(big, "nagy.bin", in: source)
        let file = work.appending(path: "a.hazfelmero")
        try ProjectArchive.write(folder: source, to: file, includePhotos: true)
        _ = try ProjectArchive.read(file, into: work.appending(path: "ki"))
        #expect(try Data(contentsOf: work.appending(path: "ki/nagy.bin")) == big)
    }

    @Test(arguments: ["../kint", "a/../../kint", "/tmp/kint", "a//b", "./a", ""])
    func escapingPathIsRejected(path: String) throws {
        let work = try temporary(), file = work.appending(path: "a.hazfelmero")
        try craft([try projectItem(), Item(path: path, data: Data("x".utf8))], to: file)
        // Egyes útvonalakat már maga az AppleArchive visszadob („sérült”).
        let into = work.appending(path: "ki")
        do { _ = try ProjectArchive.read(file, into: into); Issue.record("Nem dobott hibát") }
        catch let e as ProjectArchive.Failure { #expect(e == .unsafe || e == .damaged) }
        #expect(!fm.fileExists(atPath: into.path))
        #expect(!fm.fileExists(atPath: work.appending(path: "kint").path))
    }

    @Test func symlinkIsRejected() throws {
        let work = try temporary(), file = work.appending(path: "a.hazfelmero")
        try craft([try projectItem(), Item(path: "l", type: .link, link: "/tmp")], to: file)
        expectFailure(file, .unsafe, in: work)
    }

    @Test func duplicateIsRejected() throws {
        let work = try temporary(), file = work.appending(path: "a.hazfelmero")
        try craft([try projectItem(), try projectItem()], to: file)
        expectFailure(file, .unsafe, in: work)
    }

    @Test func badReferencedName() throws {
        var p = SampleData.project()
        p.levels[0].rooms[0].captureFile = "../../beallitasok.json"
        let work = try temporary(), file = work.appending(path: "a.hazfelmero")
        try craft([try projectItem(p)], to: file)
        expectFailure(file, .unsafe, in: work)
    }

    @Test func badOrMissingProject() throws {
        let work = try temporary()
        let file = work.appending(path: "a.hazfelmero")
        try craft([Item(path: "project.json", data: Data("{}".utf8))], to: file)
        expectFailure(file, .badProject, in: work)
        let other = work.appending(path: "b.hazfelmero")
        try craft([Item(path: "mas.json")], to: other)
        expectFailure(other, .badProject, in: work)
    }

    @Test func newerFormat() throws {
        let work = try temporary(), file = work.appending(path: "a.hazfelmero")
        try craft([try projectItem()], version: 2, to: file)
        expectFailure(file, .newerFormat, in: work)
    }

    @Test func missingEntries() throws {
        let work = try temporary(), file = work.appending(path: "a.hazfelmero")
        try craft([try projectItem()], files: 2, to: file)
        expectFailure(file, .damaged, in: work)
    }

    @Test func truncated() throws {
        let source = try sampleFolder(), work = try temporary()
        try put(noise(5 << 20), "nagy.bin", in: source)
        let file = work.appending(path: "a.hazfelmero")
        try ProjectArchive.write(folder: source, to: file, includePhotos: true)
        let data = try Data(contentsOf: file)
        for n in [0, 3, 40, data.count / 2, data.count - 200, data.count - 1] {
            let cut = work.appending(path: "cut-\(n)")
            try data.prefix(n).write(to: cut)
            let into = work.appending(path: "ki-\(n)")
            do {
                _ = try ProjectArchive.read(cut, into: into)
                // Ha csak a záró jel hiányzik, a tartalomnak akkor is teljesnek kell lennie.
                #expect(try contents(into)["nagy.bin"] == contents(source)["nagy.bin"], "\(n)")
                #expect(n >= data.count - 200, "\(n)")
            } catch {
                #expect(error is ProjectArchive.Failure, "\(n): \(error)")
                #expect(!fm.fileExists(atPath: into.path))
            }
        }
    }

    @Test func notAnArchive() throws {
        let work = try temporary()
        for (i, data) in [Data("Ez csak szöveg, nem archívum.".utf8), noise(10_000)].enumerated() {
            let file = work.appending(path: "a\(i)")
            try data.write(to: file)
            expectFailure(file, .notArchive, in: work)
        }
    }

    @Test func existingDestinationIsUntouched() throws {
        let source = try sampleFolder()
        let work = try temporary(), file = work.appending(path: "a.hazfelmero")
        try ProjectArchive.write(folder: source, to: file, includePhotos: true)
        #expect(throws: (any Error).self) { _ = try ProjectArchive.read(file, into: source) }
        #expect(fm.fileExists(atPath: source.appending(path: "project.json").path))
    }
}
