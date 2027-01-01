import ARKit
import CoreImage
import FloorPlanKit
import Observation
import os

/// Szkennelés közben kulcskockákat ment a 3D-modellhez. Az ARSession-t csak olvassa (mint a DepthSampler),
/// és ARFrame-et vagy annak képpufferét sosem tartja meg.
@MainActor @Observable
final class KeyframeRecorder {
    static let key = "szkenneles.modell3d"
    private static let limit = 500
    private static let minFree: Int64 = 1_000_000_000

    private(set) var count = 0
    private(set) var hint = "Haladj lassan körbe"
    /// Ha nem nil, a képmentés leállt vagy lassult, és ez az oka.
    private(set) var problem: String?

    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var writer: KeyframeWriter?
    @ObservationIgnored private var poses: [simd_float4x4] = []
    @ObservationIgnored private var last: (time: TimeInterval, transform: simd_float4x4)?
    @ObservationIgnored private var candidate: Candidate?
    @ObservationIgnored private var nextIndex = 0
    @ObservationIgnored private var lastCommit: TimeInterval = 0
    @ObservationIgnored private var full = false
    @ObservationIgnored private var yawBins = Set<Int>()
    @ObservationIgnored private var sawFloor = false
    @ObservationIgnored private var sawCeiling = false

    private struct Candidate {
        var buffer: CVPixelBuffer, camera: CameraView, depth: DepthImage
        var pose: simd_float4x4, sharpness: Float, since: TimeInterval
    }

    /// Új szkennelés: az előző, el nem mentett képek törlődnek.
    func start(session: ARSession, projectDirectory: URL, scale: Double) {
        discard()
        Self.removeAbandoned(projectDirectory)
        let folder = projectDirectory.appending(path: ModelFiles.temporaryPrefix + UUID().uuidString, directoryHint: .isDirectory)
        writer = KeyframeWriter(folder: folder, scale: scale)
        poses = []; count = 0; nextIndex = 0; full = false; problem = nil; yawBins = []; sawFloor = false; sawCeiling = false
        hint = "Haladj lassan körbe"
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick(session)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// A felvétel vége; a függőben lévő kép még elmentődik.
    func stop() {
        loop?.cancel(); loop = nil; last = nil
        commit()
    }

    /// Mentéskor: az ideiglenes mappa a szoba azonosítóját kapja. Az írási sor végén fut le.
    func adopt(roomID: UUID) {
        stop()
        writer?.finish(as: "modell-\(roomID.uuidString)")
        writer = nil
    }

    func discard() {
        loop?.cancel(); loop = nil; candidate = nil; last = nil
        writer?.remove()
        writer = nil
        count = 0
    }

    /// Korábbi, félbemaradt szkennelések (pl. az app leállása után) mappáinak törlése.
    /// Az írási sorban fut, így a még függő átnevezés megelőzi.
    nonisolated static func removeAbandoned(_ projectDirectory: URL) {
        KeyframeWriter.queue.async { delete(temporaryUnder: projectDirectory) }
    }

    private nonisolated static func delete(temporaryUnder projectDirectory: URL) {
        let fm = FileManager.default
        // A többi projektben maradt ideiglenes mappákat is törli.
        let projects = (try? fm.contentsOfDirectory(at: projectDirectory.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []
        for p in projects {
            let items = (try? fm.contentsOfDirectory(at: p, includingPropertiesForKeys: nil)) ?? []
            for u in items where u.lastPathComponent.hasPrefix(ModelFiles.temporaryPrefix) { try? fm.removeItem(at: u) }
        }
    }

    private func tick(_ session: ARSession) {
        guard UserDefaults.standard.bool(forKey: Self.key), let writer else { candidate = nil; return }
        if let m = writer.failure { problem = m; return }
        let heat = ProcessInfo.processInfo.thermalState
        if heat == .critical { problem = "A telefon nagyon meleg: a képmentés szünetel."; return }
        guard let frame = session.currentFrame, frame.timestamp != last?.time else { return }
        let pose = frame.camera.transform, previous = last
        last = (frame.timestamp, pose)
        guard case .normal = frame.camera.trackingState, let previous else { return }
        let dt = Float(frame.timestamp - previous.time), delta = poseDelta(previous.transform, pose)
        let slow = dt > 0 && delta.distance / dt < 0.35 && delta.degrees / dt < 35

        // A várakozó jelölt: 0,5 mp-ig a legélesebb változatot tartjuk meg.
        if let c = candidate, frame.timestamp - c.since > 0.5 || novelty(pose, to: [c.pose]) > 0.6 { commit() }
        guard slow else { return }
        if heat == .serious {
            problem = "A telefon melegszik: ritkábban mentünk képet."
            if candidate == nil, frame.timestamp - lastCommit < 1.5 { return }
        } else { problem = nil }
        if candidate == nil {
            guard novelty(pose, to: poses) >= 1, writer.pending < 3 else { return }
            if full { problem = "Elég kép gyűlt össze (\(Self.limit))."; if redundant(than: pose) == nil { return } }
        }
        guard let sharpness = Self.sharpness(frame.capturedImage), sharpness > (candidate?.sharpness ?? -1),
              let snapshot = DepthSnapshot(frame), let copy = Self.copy(frame.capturedImage) else { return }
        let k = frame.camera.intrinsics, size = frame.camera.imageResolution
        let camera = CameraView(pose: pose, fx: k[0][0], fy: k[1][1], cx: k[2][0], cy: k[2][1],
                                width: Int(size.width), height: Int(size.height))
        let depth = DepthImage(width: snapshot.width, height: snapshot.height, depth: snapshot.depth, confidence: snapshot.confidence)
        candidate = Candidate(buffer: copy, camera: camera, depth: depth, pose: pose, sharpness: sharpness,
                              since: candidate?.since ?? frame.timestamp)
    }

    /// 1 fölött új nézőpont: kb. 20 cm elmozdulás vagy 12° elfordulás minden eddigi képtől.
    private func novelty(_ pose: simd_float4x4, to others: [simd_float4x4]) -> Float {
        others.reduce(Float.greatestFiniteMagnitude) { best, other in
            let d = poseDelta(other, pose)
            return min(best, max(d.distance / 0.20, d.degrees / 12))
        }
    }

    /// Betelt tárnál: a leginkább fölösleges kép, ha az új nála egyedibb.
    private func redundant(than pose: simd_float4x4) -> Int? {
        var worst: (index: Int, value: Float)?
        for i in poses.indices {
            var others = poses; others.remove(at: i)
            let v = novelty(poses[i], to: others)
            if v < worst?.value ?? .greatestFiniteMagnitude { worst = (i, v) }
        }
        guard let worst, novelty(pose, to: poses) > worst.value * 1.3 else { return nil }
        return worst.index
    }

    private func commit() {
        guard let c = candidate, let writer else { candidate = nil; return }
        candidate = nil
        if count % 10 == 0, let free = ModelFiles.freeSpace(writer.parent), free < Self.minFree {
            problem = "Kevés a szabad hely (1 GB alatt): a képmentés leállt. A szkennelés mehet tovább."
            writer.failure = problem
            return
        }
        var replace: Int?
        if poses.count >= Self.limit {
            guard let i = redundant(than: c.pose) else { return }
            replace = i
            poses[i] = c.pose
        } else {
            poses.append(c.pose)
        }
        full = poses.count >= Self.limit
        lastCommit = last?.time ?? 0
        writer.add(index: nextIndex, replacing: replace, buffer: c.buffer, camera: c.camera, depth: c.depth)
        nextIndex += 1
        count = poses.count
        updateCoverage(c.pose)
    }

    private func updateCoverage(_ pose: simd_float4x4) {
        let forward = -SIMD3(pose.columns.2.x, pose.columns.2.y, pose.columns.2.z)
        let pitch = asin(max(-1, min(1, forward.y))) * 180 / .pi
        yawBins.insert(Int((atan2(forward.z, forward.x) + .pi) / (2 * .pi) * 8) % 8)
        if pitch < -30 { sawFloor = true }
        if pitch > 20 { sawCeiling = true }
        hint = if count < 30 { "Haladj lassan körbe" }
            else if yawBins.count < 7 { "Fordulj körbe: még nem láttunk minden irányt" }
            else if !sawFloor { "Nézz le a padlóra is" }
            else if !sawCeiling { "Nézz fel a mennyezet felé is" }
            else if count < 100 { "Menj közelebb a részletekhez, több szögből" }
            else { "Jó a lefedettség" }
    }

    /// Élesség: a világosságsík Laplace-szórásnégyzete ritkított mintán.
    private static func sharpness(_ buffer: CVPixelBuffer) -> Float? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let w = CVPixelBufferGetWidthOfPlane(buffer, 0), h = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        var sum: Float = 0, square: Float = 0, n: Float = 0
        for y in stride(from: 8, to: h - 8, by: 8) {
            for x in stride(from: 8, to: w - 8, by: 8) {
                let p = base + y * row + x
                let l = Float(4 * Int(p[0]) - Int(p[-2]) - Int(p[2]) - Int(p[-2 * row]) - Int(p[2 * row]))
                sum += l; square += l * l; n += 1
            }
        }
        return n > 0 ? square / n - (sum / n) * (sum / n) : nil
    }

    private static func copy(_ source: CVPixelBuffer) -> CVPixelBuffer? {
        var out: CVPixelBuffer?
        CVPixelBufferCreate(nil, CVPixelBufferGetWidth(source), CVPixelBufferGetHeight(source), CVPixelBufferGetPixelFormatType(source),
                            [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary, &out)
        guard let out else { return nil }
        CVBufferPropagateAttachments(source, out)
        CVPixelBufferLockBaseAddress(source, .readOnly); CVPixelBufferLockBaseAddress(out, [])
        defer { CVPixelBufferUnlockBaseAddress(out, []); CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        for plane in 0..<CVPixelBufferGetPlaneCount(source) {
            guard let from = CVPixelBufferGetBaseAddressOfPlane(source, plane),
                  let to = CVPixelBufferGetBaseAddressOfPlane(out, plane) else { return nil }
            let a = CVPixelBufferGetBytesPerRowOfPlane(source, plane), b = CVPixelBufferGetBytesPerRowOfPlane(out, plane)
            for y in 0..<CVPixelBufferGetHeightOfPlane(source, plane) { memcpy(to + y * b, from + y * a, min(a, b)) }
        }
        return out
    }
}

/// Soros háttérsor a HEIC-kódoláshoz és a fájlokhoz; a sorrend miatt az átnevezés mindig az utolsó kép után fut.
private final class KeyframeWriter: @unchecked Sendable {
    let parent: URL
    private let folder: URL, scale: Double
    /// Közös minden felvételre, hogy a fájlműveletek sorrendje megmaradjon.
    static let queue = DispatchQueue(label: "kulcskocka", qos: .utility)
    private let context = CIContext()
    private let state = OSAllocatedUnfairLock(initialState: (pending: 0, failure: String?.none, dead: false))
    private var frames: [Keyframe] = []

    init(folder: URL, scale: Double) {
        self.folder = folder; self.scale = scale; parent = folder.deletingLastPathComponent()
    }

    var pending: Int { state.withLock { $0.pending } }
    var failure: String? {
        get { state.withLock { $0.failure } }
        set { state.withLock { $0.failure = newValue } }
    }

    func add(index: Int, replacing: Int?, buffer: CVPixelBuffer, camera: CameraView, depth: DepthImage) {
        state.withLock { $0.pending += 1 }
        nonisolated(unsafe) let buffer = buffer
        Self.queue.async { [self] in
            defer { state.withLock { $0.pending -= 1 } }
            guard !state.withLock({ $0.dead }) else { return }
            autoreleasepool {
                do {
                    if frames.isEmpty {
                        try ModelFiles.create(folder)
                        try JSONEncoder().encode(ModelFiles.Info(scale: scale)).write(to: folder.appending(path: ModelFiles.info))
                    }
                    var image = CIImage(cvPixelBuffer: buffer), view = camera
                    if camera.width > 1920 {
                        let k = 1920 / CGFloat(camera.width)
                        image = image.transformed(by: CGAffineTransform(scaleX: k, y: k))
                        view = camera.scaled(width: 1920, height: Int((CGFloat(camera.height) * k).rounded()))
                    }
                    let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
                    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                          let heic = context.heifRepresentation(of: image, format: .RGBA8, colorSpace: space, options: [quality: 0.82])
                    else { throw CocoaError(.fileWriteUnknown) }
                    let frame = Keyframe(camera: view, image: "kep-\(index).heic", depth: "melyseg-\(index).bin")
                    try heic.write(to: folder.appending(path: frame.image), options: .atomic)
                    try depth.encoded().write(to: folder.appending(path: frame.depth), options: .atomic)
                    if let replacing, frames.indices.contains(replacing) {
                        for f in [frames[replacing].image, frames[replacing].depth] { try? FileManager.default.removeItem(at: folder.appending(path: f)) }
                        frames[replacing] = frame
                    } else {
                        frames.append(frame)
                    }
                    try JSONEncoder().encode(frames).write(to: folder.appending(path: ModelFiles.list), options: .atomic)
                } catch {
                    failure = "A kép nem menthető: \(error.localizedDescription)"
                }
            }
        }
    }

    func finish(as name: String) {
        Self.queue.async { [self] in
            guard FileManager.default.fileExists(atPath: folder.path) else { return }
            try? FileManager.default.moveItem(at: folder, to: parent.appending(path: name, directoryHint: .isDirectory))
        }
    }

    func remove() {
        state.withLock { $0.dead = true }
        Self.queue.async { [self] in try? FileManager.default.removeItem(at: folder) }
    }
}
