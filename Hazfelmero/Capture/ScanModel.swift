import ARKit
import FloorPlanKit
import Observation
import RoomPlan

/// A RoomPlan visszahívásait továbbítja a fő szálra. (A RoomCaptureViewDelegate NSCoding-ot is megkövetel.)
final class CaptureDelegate: NSObject, NSCoding, RoomCaptureViewDelegate, RoomCaptureSessionDelegate {
    weak var model: ScanModel?
    override init() { super.init() }
    required init?(coder: NSCoder) { nil }
    func encode(with coder: NSCoder) {}

    func captureView(shouldPresent data: CapturedRoomData, error: (any Error)?) -> Bool { true }
    func captureView(didPresent result: CapturedRoom, error: (any Error)?) {
        Task { @MainActor [model] in model?.processed(result, error: error) }
    }
    func captureSession(_ session: RoomCaptureSession, didProvide instruction: RoomCaptureSession.Instruction) {
        Task { @MainActor [model] in model?.instruction = RoomPlanNames.instruction(instruction) }
    }
    func captureSession(_ session: RoomCaptureSession, didEndWith data: CapturedRoomData, error: (any Error)?) {
        guard let error else { return }
        Task { @MainActor [model] in model?.sessionFailed(error) }
    }
}

@MainActor @Observable
final class ScanModel {
    enum Phase { case loading, start, relocalizing, scanning, processing, review, failed }
    struct Result {
        var room: Room
        var captured: CapturedRoom
        var hasDepth: Bool
        var points: ScanPoints
    }

    private(set) var phase = Phase.loading
    private(set) var result: Result?
    var name = ""
    /// A mentéskor elfogadandó felismert részletek.
    var selected: Set<UUID> = []
    var instruction: String?
    var trackingHint = "Irányítsd a kamerát egy korábban már szkennelt helyre."
    private(set) var failure = ""
    var warning: String?
    private(set) var saving = false
    private(set) var isNewPlacement = false
    var closeRequested = false

    let sampler = DepthSampler()
    let recorder = KeyframeRecorder()
    @ObservationIgnored let arSession = ARSession()
    @ObservationIgnored private let delegate = CaptureDelegate()
    @ObservationIgnored private(set) lazy var captureView: RoomCaptureView = {
        let v = RoomCaptureView(frame: .zero, arSession: arSession)
        delegate.model = self
        v.delegate = delegate
        v.captureSession.delegate = delegate
        return v
    }()

    @ObservationIgnored private var store: ProjectStore!
    @ObservationIgnored private var projectID = UUID()
    @ObservationIgnored private var levelID = UUID()
    @ObservationIgnored private var origin = ScanOrigin()
    @ObservationIgnored private var originSaved = false
    @ObservationIgnored private var trackingLost = false
    @ObservationIgnored private var running = false
    @ObservationIgnored private var captureError: Error?
    @ObservationIgnored private var relocalization: Task<Void, Never>?

    private var project: Project? { store.project(projectID) }
    private var level: Level? { project?.levels.first { $0.id == levelID } }

    /// A legutóbbi kezdőpont mentett AR-térképe, ha van.
    private var savedMap: (origin: ScanOrigin, url: URL)? {
        guard let o = project?.origins.last else { return nil }
        let url = store.worldMapURL(project: projectID, origin: o.id)
        return FileManager.default.fileExists(atPath: url.path) ? (o, url) : nil
    }

    func begin(store: ProjectStore, projectID: UUID, levelID: UUID) {
        guard phase == .loading else { return }
        self.store = store; self.projectID = projectID; self.levelID = levelID
        if savedMap == nil { newOrigin() } else { phase = .start }
    }

    // MARK: Kezdőpont

    func newOrigin() {
        relocalization?.cancel()
        // Sikertelen folytatás vagy elveszett követés után tiszta koordináta-rendszer kell.
        if phase == .relocalizing || trackingLost {
            arSession.run(ARWorldTrackingConfiguration(), options: [.resetTracking, .removeExistingAnchors])
        }
        origin = ScanOrigin(); originSaved = false; trackingLost = false
        startScan()
    }

    func resume() {
        guard let saved = savedMap else { newOrigin(); return }
        do {
            let data = try Data(contentsOf: saved.url)
            guard let map = try NSKeyedUnarchiver.unarchivedObject(ofClass: ARWorldMap.self, from: data) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let config = ARWorldTrackingConfiguration()
            config.initialWorldMap = map
            arSession.run(config, options: [.resetTracking, .removeExistingAnchors])
        } catch {
            warning = "A mentett térkép nem olvasható be. Válaszd az „Új kezdőpont” lehetőséget."
            return
        }
        origin = saved.origin; originSaved = true
        phase = .relocalizing
        relocalization = Task {
            var wasLimited = false, normal = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let state = arSession.currentFrame?.camera.trackingState else { continue }
                if case .limited(.relocalizing) = state {
                    trackingHint = "Hely keresése… Mutasd ugyanazt a falat, bútort, mint korábban."
                }
                if case .normal = state {
                    normal += 1
                    if wasLimited, normal >= 5 { break }
                } else {
                    wasLimited = true; normal = 0
                }
            }
            if !Task.isCancelled { startScan() }
        }
    }

    // MARK: Szkennelés

    func startScan() {
        // Elveszett követés után az eddigi koordináta-rendszer nem használható tovább.
        if trackingLost { newOrigin(); return }
        result = nil; instruction = nil; captureError = nil
        phase = .scanning
        Task {
            await sampler.reset()
            guard phase == .scanning else { return }
            var config = RoomCaptureSession.Configuration()
            config.isCoachingEnabled = false
            captureView.captureSession.run(configuration: config)
            running = true
            sampler.start(session: arSession)
            recorder.start(session: arSession, projectDirectory: store.directory(projectID), scale: store.settings.calibration.scale)
        }
    }

    func finishScan() {
        guard phase == .scanning, running else { return }
        phase = .processing
        stopCapture()
        watchProcessing()
    }

    private func stopCapture() {
        sampler.stop(); recorder.stop()
        if running { captureView.captureSession.stop(pauseARSession: false); running = false }
    }

    private func watchProcessing() {
        Task {
            try? await Task.sleep(for: .seconds(60))
            if phase == .processing, result == nil { fail(captureError.map(RoomPlanNames.error) ?? "A feldolgozás nem fejeződött be.") }
        }
    }

    func sessionFailed(_ error: Error) {
        captureError = error
        if (error as? RoomCaptureSession.CaptureError) == .worldTrackingFailure { trackingLost = true }
        guard phase == .scanning else { return }
        phase = .processing
        sampler.stop(); recorder.stop(); running = false
        watchProcessing()
    }

    func processed(_ captured: CapturedRoom, error: Error?) {
        guard phase == .processing || phase == .scanning else { return }
        phase = .processing
        sampler.stop(); recorder.stop(); running = false
        let error = error ?? captureError
        let number = (project?.levels.reduce(0) { $0 + $1.rooms.count } ?? 0) + 1
        let suggestion = captured.sections.lazy.compactMap { RoomPlanNames.section($0.label) }.first ?? "Szoba \(number)"
        let scale = store.settings.calibration.scale
        Task {
            let cloud = await sampler.cloud()
            do {
                var (room, hasDepth, points) = try await Self.build(captured, cloud: cloud, name: suggestion, scale: scale)
                guard phase == .processing else { return }
                place(&room)
                room.captureFile = "szoba-\(room.id.uuidString).json"
                name = suggestion
                selected = Set((room.suggestions ?? []).filter(\.isCertain).map(\.id))
                result = Result(room: room, captured: captured, hasDepth: hasDepth, points: points)
                phase = .review
                if let error { warning = RoomPlanNames.error(error) + " Ellenőrizd az eredményt." }
            } catch let assembly {
                fail(error.map(RoomPlanNames.error) ?? assembly.localizedDescription)
            }
        }
    }

    /// Összeállítás, LiDAR-finomítás, kalibrálás és részletkeresés a fő szálon kívül.
    private nonisolated static func build(_ captured: CapturedRoom, cloud: PointCloud, name: String,
                                          scale: Double) async throws -> (Room, Bool, ScanPoints) {
        try await Task.detached(priority: .userInitiated) {
            let (assembled, roughFloor) = try RoomAssembler.assemble(RawRoom(captured), name: name)
            let floor = cloud.refinedFloor(near: roughFloor)
            let points = cloud.wallPoints
            var room = WallRefiner.refine(assembled, points: points, floorY: floor ?? roughFloor)
            if let floor, let ceiling = cloud.refinedCeiling(near: floor + assembled.height),
               abs(ceiling - floor - assembled.height) < 0.10 {
                room.height = ceiling - floor
            }
            room.scale(by: scale)
            let saved = ScanPoints(raw: points, floorY: floor ?? roughFloor, scale: scale)
            let found = DetailDetector.detect(room, points: saved)
            room.suggestions = found.isEmpty ? nil : found
            return (room, points.count >= 150, saved)
        }.value
    }

    /// Új kezdőpontnál a szoba a szint meglévő szobái mellé kerül (1 m hézaggal), majd kézzel igazítható.
    private func place(_ room: inout Room) {
        isNewPlacement = false
        if !originSaved {
            origin.placement = Rigid2()
            let existing = (level?.rooms ?? []).flatMap { r in r.corners.map(r.placement.apply) }
            if !existing.isEmpty {
                let old = Bounds2(existing), new = Bounds2(room.corners)
                origin.placement.offset = Vec2(old.max.x + 1 - new.min.x, old.min.y - new.min.y)
                isNewPlacement = true
            }
        }
        room.originID = origin.id
        room.placement = origin.placement
    }

    private func fail(_ message: String) {
        failure = message
        phase = .failed
    }

    // MARK: Mentés

    func save(thenClose: Bool) {
        guard var room = result?.room, let captured = result?.captured, let points = result?.points, !saving else { return }
        saving = true
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { room.name = trimmed }
        var rejected = 0
        for s in room.suggestions ?? [] where selected.contains(s.id) {
            if !room.accept(s) { rejected += 1 }
        }
        let addedOrigin = originSaved ? nil : origin
        store.update(projectID) { p in
            guard let l = p.levels.firstIndex(where: { $0.id == levelID }) else { return }
            if let addedOrigin { p.origins.append(addedOrigin) }
            p.levels[l].rooms.append(room)
        }
        guard store.room(project: projectID, room: room.id) != nil else {
            saving = false
            warning = "A szoba nem menthető: az ingatlan vagy a szint már nem létezik."
            return
        }
        originSaved = true
        recorder.adopt(roomID: room.id)
        var problems: [String] = []
        if rejected > 0 { problems.append("\(rejected) részlet nem illeszthető a kontúrba; a szobánál továbbra is megtalálod.") }
        if !points.points.isEmpty {
            let file = "pontok-\(room.id.uuidString).bin"
            do {
                try points.encoded().write(to: store.captureURL(project: projectID, file: file), options: .atomic)
                store.updateRoom(project: projectID, room: room.id) { $0.pointsFile = file }
            } catch { problems.append("A LiDAR-pontok nem menthetők: \(error.localizedDescription)") }
        }
        if let m = store.errorMessage { problems.append(m) }
        do {
            let url = store.captureURL(project: projectID, file: room.captureFile ?? "szoba-\(room.id.uuidString).json")
            try JSONEncoder().encode(captured).write(to: url, options: .atomic)
        } catch { problems.append("A nyers RoomPlan-adat nem menthető: \(error.localizedDescription)") }
        let mapURL = store.worldMapURL(project: projectID, origin: origin.id)
        let lost = trackingLost
        Task {
            if !lost, let e = await saveWorldMap(to: mapURL) {
                problems.append("Az AR-térkép nem menthető (\(e)), ezért innen később nem lehet folytatni.")
            }
            saving = false
            result = nil
            if thenClose {
                if problems.isEmpty { closeRequested = true } else { warning = problems.joined(separator: "\n"); phase = .loading }
            } else {
                if !problems.isEmpty { warning = problems.joined(separator: "\n") }
                startScan()
            }
        }
    }

    private func saveWorldMap(to url: URL) async -> String? {
        await withCheckedContinuation { continuation in
            arSession.getCurrentWorldMap { map, error in
                do {
                    guard let map else { throw error ?? CocoaError(.fileWriteUnknown) }
                    try NSKeyedArchiver.archivedData(withRootObject: map, requiringSecureCoding: true)
                        .write(to: url, options: .atomic)
                    continuation.resume(returning: nil)
                } catch { continuation.resume(returning: error.localizedDescription) }
            }
        }
    }

    /// Bezáráskor mindent leállít.
    func shutdown() {
        relocalization?.cancel()
        sampler.stop()
        recorder.discard()
        phase = .loading
        if running { captureView.captureSession.stop(pauseARSession: true); running = false }
        arSession.pause()
    }
}
