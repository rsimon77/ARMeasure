import CoreGraphics
import Foundation
import ImageIO
import simd

struct ReconstructionError: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

/// Little-endian bináris írás/olvasás; az olvasó a foglalás előtt ellenőrzi a hosszt.
extension Data {
    mutating func append<T: BitwiseCopyable>(le a: [T]) { a.withUnsafeBytes { append(contentsOf: $0) } }
}
struct BinaryReader {
    private let data: Data
    private var offset = 0
    init(_ data: Data) { self.data = data }
    var remaining: Int { data.count - offset }
    mutating func array<T: BitwiseCopyable & Numeric>(_ n: Int) -> [T]? {
        let size = MemoryLayout<T>.stride
        guard n >= 0, n <= remaining / size else { return nil }
        let a = [T](unsafeUninitializedCapacity: n) { buffer, count in
            data.withUnsafeBytes { raw in
                if n > 0 { UnsafeMutableRawPointer(buffer.baseAddress!).copyMemory(from: raw.baseAddress! + offset, byteCount: n * size) }
            }
            count = n
        }
        offset += n * size
        return a
    }
}

/// Párhuzamos ciklus; a hívó felel azért, hogy az egyes körök ne írjanak ugyanoda.
func parallel(_ n: Int, _ body: (Int) -> Void) {
    withoutActuallyEscaping(body) { b in
        nonisolated(unsafe) let f = b
        DispatchQueue.concurrentPerform(iterations: n) { i in autoreleasepool { f(i) } }
    }
}

/// Nagyjából egyforma szeletekre bontott párhuzamos ciklus.
func parallelRange(_ n: Int, _ body: (Range<Int>) -> Void) {
    let k = min(n, 64)
    guard k > 0 else { return }
    parallel(k) { body($0 * n / k ..< ($0 + 1) * n / k) }
}

func checkCancel() throws { if Task.isCancelled { throw CancellationError() } }

/// Megosztott írható puffer a párhuzamos ciklusokhoz.
final class Buffer<T>: @unchecked Sendable {
    let p: UnsafeMutablePointer<T>
    let count: Int
    init(_ count: Int, _ value: T) {
        self.count = count
        p = .allocate(capacity: max(1, count))
        p.initialize(repeating: value, count: max(1, count))
    }
    deinit { p.deinitialize(count: max(1, count)); p.deallocate() }
    subscript(i: Int) -> T { get { p[i] } set { p[i] = newValue } }
}

/// RGBX kép a memóriában (a bal felső sarokból soronként).
struct Bitmap: @unchecked Sendable {
    let width: Int, height: Int
    let pixels: Buffer<UInt8>

    static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    static let info = CGImageAlphaInfo.noneSkipLast.rawValue

    init(width: Int, height: Int) {
        self.width = width; self.height = height
        pixels = Buffer(width * height * 4, 128)
    }
    init?(image: CGImage, width: Int, height: Int) {
        self.init(width: width, height: height)
        guard let c = CGContext(data: pixels.p, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: Bitmap.space, bitmapInfo: Bitmap.info) else { return nil }
        c.interpolationQuality = .medium
        c.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    static func load(_ url: URL) -> CGImage? {
        guard let s = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateImageAtIndex(s, 0, nil)
    }
    /// Bilineáris mintavétel; (x, y) folytonos pixelkoordináta (a pixel közepe +0,5).
    @inline(__always) func sample(_ x: Float, _ y: Float) -> SIMD3<Float> {
        let fx = min(max(x - 0.5, 0), Float(width - 1)), fy = min(max(y - 0.5, 0), Float(height - 1))
        let x0 = Int(fx), y0 = Int(fy), x1 = min(x0 + 1, width - 1), y1 = min(y0 + 1, height - 1)
        let ax = fx - Float(x0), ay = fy - Float(y0)
        @inline(__always) func at(_ x: Int, _ y: Int) -> SIMD3<Float> {
            let q = pixels.p + (y * width + x) * 4
            return SIMD3(Float(q[0]), Float(q[1]), Float(q[2]))
        }
        let a = at(x0, y0) + (at(x1, y0) - at(x0, y0)) * ax
        let b = at(x0, y1) + (at(x1, y1) - at(x0, y1)) * ax
        return a + (b - a) * ay
    }
    func jpeg(quality: Double) -> Data? {
        guard let provider = CGDataProvider(dataInfo: Unmanaged.passRetained(pixels).toOpaque(), data: pixels.p, size: pixels.count,
                                            releaseData: { info, _, _ in Unmanaged<Buffer<UInt8>>.fromOpaque(info!).release() }),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: Bitmap.space, bitmapInfo: CGBitmapInfo(rawValue: Bitmap.info), provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        let out = NSMutableData()
        guard let d = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(d) ? out as Data : nil
    }
}

/// Kamera a számításokhoz: világ → kamera, ahol +z a nézési irány és +y lefelé mutat (mint a pixelek).
struct Projector: Sendable {
    let r0: SIMD3<Float>, r1: SIMD3<Float>, r2: SIMD3<Float>, center: SIMD3<Float>
    let fx: Float, fy: Float, cx: Float, cy: Float, width: Int, height: Int
    init(_ v: CameraView, transform t: simd_float4x4) {
        r0 = SIMD3(t[0].x, t[0].y, t[0].z)
        r1 = -SIMD3(t[1].x, t[1].y, t[1].z)
        r2 = -SIMD3(t[2].x, t[2].y, t[2].z)
        center = SIMD3(t[3].x, t[3].y, t[3].z)
        fx = v.fx; fy = v.fy; cx = v.cx; cy = v.cy; width = v.width; height = v.height
    }
    @inline(__always) func camera(_ w: SIMD3<Float>) -> SIMD3<Float> {
        let d = w - center
        return SIMD3(simd_dot(d, r0), simd_dot(d, r1), simd_dot(d, r2))
    }
    @inline(__always) func pixel(_ c: SIMD3<Float>) -> SIMD2<Float> { SIMD2(fx * c.x / c.z + cx, fy * c.y / c.z + cy) }
    @inline(__always) func world(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> {
        center + r0 * ((x - cx) / fx * z) + r1 * ((y - cy) / fy * z) + r2 * z
    }
}
