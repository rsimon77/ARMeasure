import FloorPlanKit
import Foundation
import Observation
#if os(iOS)
import UIKit
#endif

/// A 3D-modell építése: egyszerre egy feladat, az egész appban közös, a nézet elhagyása után is fut.
@MainActor @Observable
final class ModelBuildController {
    static let shared = ModelBuildController()

    struct Job {
        let room: UUID
        var progress = 0.0, step = "Előkészítés", cancelling = false
    }
    private(set) var job: Job?
    /// Az utolsó sikertelen vagy megszakított építés magyarázata szobánként.
    private(set) var messages: [UUID: String] = [:]

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var reason: String?
    @ObservationIgnored private var memoryWarnings = 0

    private init() {
        #if os(iOS)
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.abort("Megszakadt, mert az app háttérbe került. Indítsd újra (elölről kezdi), és hagyd nyitva az appot.")
            }
        }
        center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.memoryWarning() }
        }
        #endif
    }

    @ObservationIgnored private var activity: (any NSObjectProtocol)?
    /// Számítás közben az eszköz nem alhat el.
    private func keepAwake(_ on: Bool) {
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = on
        #else
        if on, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "3D-modell készítése")
        } else if !on, let a = activity {
            ProcessInfo.processInfo.endActivity(a); activity = nil
        }
        #endif
    }

    private func memoryWarning() {
        guard job != nil else { return }
        memoryWarnings += 1
        if memoryWarnings >= 3 { abort("Elfogyott a memória. Zárj be más appokat, vagy válaszd a „Gyors” minőséget.") }
    }

    func start(folder: URL, room: Room, capture: URL?, quality: ReconstructionQuality, scale: Double) {
        guard job == nil else { return }
        let id = room.id
        job = Job(room: id); messages[id] = nil; reason = nil; memoryWarnings = 0
        keepAwake(true)
        let k = ModelFiles.scale(folder, fallback: scale)
        let report: @Sendable (Double, String) -> Void = { [weak self] p, s in
            Task { @MainActor [weak self] in self?.report(id, p, s) }
        }
        let work = Task.detached(priority: .utility) {
            let frames = ModelFiles.frames(folder)
            guard !frames.isEmpty else { throw BuildError("Nincsenek mentett képek ehhez a szobához.") }
            // A modell kb. néhány száz MB-ot foglal munka közben.
            if let free = ModelFiles.freeSpace(folder), free < 500_000_000 { throw BuildError("Kevés a szabad hely (500 MB alatt).") }
            let mesh = try Reconstruction.run(folder: folder, frames: frames, quality: quality) { report($0 * 0.96, $1) }
            try Task.checkCancellation()
            guard !mesh.positions.isEmpty else { throw BuildError("A képekből nem sikerült modellt építeni.") }
            report(0.96, "Mentés")
            try mesh.encoded().write(to: folder.appending(path: ModelFiles.model), options: .atomic)
            report(0.98, "Tárgyak felismerése")
            let bottoms = ModelFiles.bottoms(room.furniture, capture: capture, scale: k)
            let names = await ObjectNamer.names(room.furniture, bottoms: bottoms, floor: WalkGeometry.floor(mesh.positions, normals: mesh.normals) * Float(k),
                                                frames: frames, folder: folder, scale: k)
            try? JSONEncoder().encode(names).write(to: folder.appending(path: ModelFiles.names), options: .atomic)
        }
        task = Task {
            do {
                try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            } catch {
                messages[id] = reason ?? (error is CancellationError ? nil : error.localizedDescription)
            }
            job = nil; task = nil
            keepAwake(false)
        }
    }

    private func report(_ room: UUID, _ progress: Double, _ step: String) {
        guard var next = job, next.room == room, !next.cancelling else { return }
        next.progress = max(next.progress, min(1, progress))
        next.step = step
        job = next
        // A szkennelő képernyő bezárása visszaállíthatja az ébren tartást.
        keepAwake(true)
    }

    private func abort(_ why: String) {
        guard job != nil, job?.cancelling == false else { return }
        reason = why
        cancel()
    }

    func cancel(room: UUID? = nil) {
        guard let job, room == nil || job.room == room else { return }
        self.job?.cancelling = true
        self.job?.step = "Leállítás…"
        task?.cancel()
    }
}

struct BuildError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}
