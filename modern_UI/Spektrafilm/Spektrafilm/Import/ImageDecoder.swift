// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
// Applies only to FrameMatter contributions; upstream notices are retained. See COPYRIGHT.txt.

//  ImageDecoder.swift — RAW and flat-file decode through Core Image: one
//  decode for the engine, one for the eye, and the frame the engine is handed.
//
//  Why the client decodes at all: the engine's own RAW path is LibRaw with
//  dcraw's generic camera matrix (HANDOFF-CAMERA-MATRIX §1). Apple's RAW
//  engine is the product decode (HANDOFF-DECODE-AB §3): it is native, supports
//  ProRAW, and — the actual reason — white balance becomes a client decision
//  with a real UI (temperature, tint, pick-neutral) instead of a hardcoded
//  `as_shot`.
//
//  **A RAW is decoded twice, and the two must not be confused.**
//
//  - `linear` is what the engine develops: every stage of Apple's tone
//    rendering switched off, so the film model receives sensor response. Those
//    settings are not tuning. It reaches the engine as float32 linear ProPhoto
//    RGB (`engineFrame`), rendered straight into a buffer the engine borrows.
//  - `display` is what the canvas shows as the *original* — before a develop,
//    under Space, and on the left of the before/after split: Apple's default
//    rendering, the picture a RAW viewer would show. It never reaches the
//    engine.
//
//  They differ in *look* only. Geometry is the same in both — lens correction
//  off, same orientation, same scale — because the split samples the two
//  through one crop and has to line up pixel for pixel. Apple's default turns
//  lens correction on where the camera supports it (the Z7 II does), and that
//  keeps the extent while moving everything inside it: a "default" original
//  would be the right size and quietly misregistered against the print.
//  White balance follows the user's in both, so the comparison is the film,
//  not the neutral point.
//
//  Two measured facts from the previous session that this file preserves:
//   - `CIContext.render` into a Metal texture needs `.shaderWrite` in the
//     usage or it silently writes nothing (see `makePreviewTexture`).
//   - Do NOT `matchedToWorkingSpace` the RAW output: with boostAmount = 0 the
//     values are already scene-linear; the remap darkened by ~45 %.

import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import Metal
import UniformTypeIdentifiers

/// Project-local Vision results only. Never retain the decode, its CI graph,
/// a rendered preview or the exposure chosen by the engine.
final class FaceEvidenceCache {
    private final class Entry {
        let evidence: FrameFaceDetector.Evidence
        init(_ evidence: FrameFaceDetector.Evidence) { self.evidence = evidence }
    }

    private let entries = NSCache<NSString, Entry>()
    init() { entries.countLimit = 128 }

    func evidence(for decode: DecodeKey, source: String, domain: String, extent: CGRect,
                  detect: () throws -> FrameFaceDetector.Evidence) throws -> FrameFaceDetector.Evidence {
        let path = decode.url.standardizedFileURL.path
        // A pair also depends on two external files. A path alone cannot
        // distinguish a replaced source when the file fingerprint is unavailable.
        guard !HalfFramePair.isPair(decode.url), source != path else { return try detect() }
        let key = CacheKey.encodedConfiguration([path, source, CacheKey.decodeConfiguration(decode.settings),
                                                 domain, NSStringFromRect(extent.integral)]) as NSString
        if let cached = entries.object(forKey: key) { return cached.evidence }
        let result = try detect()
        try Task.checkCancellation()
        entries.setObject(Entry(result), forKey: key)
        return result
    }
}

/// A class-backed identity for ownership tests and debug lifetime checks.
final class DecodeLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var faces: [String: FrameFaceDetector.Evidence] = [:]
    private var encodedFaces: [String: String] = [:]
    private var shared: (cache: FaceEvidenceCache, decode: DecodeKey, source: String)?

    /// Bind before publishing the decode. The adopted key includes the camera's
    /// as-shot values, which may not have been known when the load started.
    func shareFaceEvidence(in cache: FaceEvidenceCache, for key: DecodeKey, source: String) {
        lock.withLock { shared = (cache, key, source) }
    }

    private func detectFaces(display: CIImage, key: String) throws -> FrameFaceDetector.Evidence {
        func detect() throws -> FrameFaceDetector.Evidence {
            try FrameFaceDetector.evidence(display: display, checkpoint: Task.checkCancellation)
        }
        guard let shared else { return try detect() }
        return try shared.cache.evidence(for: shared.decode, source: shared.source, domain: key,
                                         extent: display.extent, detect: detect)
    }

    func faceEvidence(display: CIImage, key: String, frameExtent: CGRect? = nil) throws -> String {
        try Task.checkCancellation()
        let size = try frameExtent.map { try FrameFaceDetector.sourceSize($0.integral) }
        let cacheKey = size.map { key + ";\($0.width)x\($0.height)" } ?? key
        return try lock.withLock {
            try Task.checkCancellation()
            if let cached = encodedFaces[cacheKey] { return cached }
            // Vision always sees the same display decode for this crop. Its boxes
            // are normalized. Only the wire dimensions depend on the engine tier.
            let original = try faces[key] ?? detectFaces(display: display, key: key)
            faces[key] = original
            let evidence = size.map {
                FrameFaceDetector.Evidence(width: $0.width, height: $0.height, faces: original.faces)
            } ?? original
            let value = String(decoding: try JSONEncoder().encode(evidence), as: UTF8.self)
            encodedFaces[cacheKey] = value
            return value
        }
    }
}

struct DecodedImage: @unchecked Sendable {
    /// What the engine develops: scene-linear, Apple's tone rendering off.
    /// The only image `engineFrame` and the neutral picker read.
    let linear: CIImage
    /// What the canvas shows as the original: Apple's default rendering of the
    /// same frame, same geometry. For a flat file the two are one image.
    let display: CIImage
    let faceDisplay: CIImage
    let pairMeterInputs: [HalfFramePair.Side: PairMeterInput]
    let pixelSize: CGSize
    let isRAW: Bool
    /// Whether this file carries the lens correction Core Image would apply —
    /// `CIRAWFilter.isLensCorrectionSupported`. False for every flat file and
    /// for a RAW whose maker did not write one, and it is what decides whether
    /// the Lens Correction row is selectable at all (PRD).
    let lensCorrectionSupported: Bool
    let sourceURL: URL
    /// The source file's EXIF dictionary, kept outside the render pipeline.
    /// Used by typed shooting data and legacy writers. Finished exports read
    /// a broader ExportMetadata snapshot from sourceURL. The engine only sees
    /// that makes pixels is the handful of typed shooting values the date
    /// back and the film edge print (`ShootingData`, RFC-033, answer E10).
    let sourceEXIF: [CFString: Any]?
    /// As-shot values reported by the RAW filter (nil for flat files).
    let asShotTemperature: Double?
    let asShotTint: Double?
    let lifetime: DecodeLifetime

    init(linear: CIImage, display: CIImage, pixelSize: CGSize, isRAW: Bool,
         lensCorrectionSupported: Bool = false,
         sourceURL: URL, sourceEXIF: [CFString: Any]? = nil,
         asShotTemperature: Double?, asShotTint: Double?,
         lifetime: DecodeLifetime = DecodeLifetime(), faceDisplay: CIImage? = nil,
         pairMeterInputs: [HalfFramePair.Side: PairMeterInput] = [:]) {
        self.linear = linear
        self.display = display
        self.faceDisplay = faceDisplay ?? display
        self.pairMeterInputs = pairMeterInputs
        self.pixelSize = pixelSize
        self.isRAW = isRAW
        self.lensCorrectionSupported = lensCorrectionSupported
        self.sourceURL = sourceURL
        self.sourceEXIF = sourceEXIF
        self.asShotTemperature = asShotTemperature
        self.asShotTint = asShotTint
        self.lifetime = lifetime
    }

    var megapixels: Double { pixelSize.width * pixelSize.height / 1e6 }
}

/// One frame in the engine's input format — tightly packed float32 RGBA,
/// linear ProPhoto, top row first — in a shared `MTLBuffer` on the engine's
/// device. `spk_open_device` borrows it for the length of the call and keeps
/// nothing, so this can be dropped the moment `open` returns; at 45 MP it is
/// 727 MB, and holding it through the solve and the first render would be
/// the peak-memory regression this type exists to avoid.
///
/// `@unchecked Sendable` because `MTLBuffer` is not `Sendable` and a buffer is
/// exactly what this carries — the same compromise `RenderOutcome` makes. It
/// is written once, by `ImageDecoder.engineFrame`, before it crosses anything.
struct EngineFrame: @unchecked Sendable {
    let buffer: MTLBuffer
    let width: Int
    let height: Int
    let channels: Int
    var facesJSON: String? = nil
}

/// Canonical source framing, before a pair's placement; recipes, not an additional RAW filter.
struct PairMeterInput: @unchecked Sendable {
    let linear: CIImage
    let display: CIImage
    let lifetime: DecodeLifetime
}

enum ImageDecoder {
    /// Keep blocking preparation off the main actor at the caller's chosen
    /// priority. Cancellation belongs to the owner (develop or preset worker),
    /// not to any one caller waiting for the shared develop.
    static func prepare<T: Sendable>(priority: TaskPriority = .userInitiated,
                                     _ work: @escaping @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()
        let task = Task.detached(priority: priority) {
            try Task.checkCancellation()
            return try work()
        }
        return try await withTaskCancellationHandler {
            let result = try await task.value
            try Task.checkCancellation()
            return result
        } onCancel: {
            task.cancel()
        }
    }

    static let rawExtensions: Set<String> =
        ["nef", "arw", "dng", "cr2", "cr3", "raf", "rw2", "orf", "pef", "srw", "3fr", "iiq"]
    static let flatExtensions: Set<String> = ["tif", "tiff", "png", "jpg", "jpeg", "heic", "exr"]
    static var openable: Set<String> { rawExtensions.union(flatExtensions) }

    enum Failure: Error, LocalizedError {
        case unsupported(URL), rawFilterUnavailable(URL), noColorSpace, emptyFrame, inputTone, noFrameBuffer(Int)
        var errorDescription: String? {
            switch self {
            case .unsupported(let u): "cannot decode \(u.lastPathComponent)"
            case .rawFilterUnavailable(let u): "no RAW decoder for \(u.lastPathComponent)"
            case .inputTone: "could not apply manual input tone"
            case .noColorSpace: "could not construct the working colour space"
            case .emptyFrame: "the decoded frame has no pixels"
            case .noFrameBuffer(let bytes): "could not allocate \(bytes / 1_000_000) MB for the frame"
            }
        }
    }

    /// Linear ProPhoto RGB, constructed: Core Graphics ships ROMM at gamma
    /// 1.8 and linear variants of sRGB/P3, but no linear ROMM. Published
    /// ROMM primaries against D50, column-major as `CGColorSpace` wants.
    nonisolated(unsafe) static let linearProPhoto: CGColorSpace? = {
        let d50: [CGFloat] = [0.9642, 1.0000, 0.8249]
        let black: [CGFloat] = [0, 0, 0]
        let gamma: [CGFloat] = [1, 1, 1]
        let primaries: [CGFloat] = [
            0.7976749, 0.2880402, 0.0000000,
            0.1351917, 0.7118741, 0.0000000,
            0.0313534, 0.0000857, 0.8252100,
        ]
        return d50.withUnsafeBufferPointer { wp in
            black.withUnsafeBufferPointer { bp in
                gamma.withUnsafeBufferPointer { gp in
                    primaries.withUnsafeBufferPointer { mp in
                        CGColorSpace(calibratedRGBWhitePoint: wp.baseAddress!, blackPoint: bp.baseAddress,
                                     gamma: gp.baseAddress!, matrix: mp.baseAddress)
                    }
                }
            }
        }
    }()

    nonisolated(unsafe) static let displayP3 = CGColorSpace(name: CGColorSpace.displayP3)!
    nonisolated(unsafe) static let linearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
    /// The **working space**, as Core Graphics names it: ROMM RGB, γ1.8, D50 —
    /// the same space `spk_open`'s convention and `ImageDecoder.linearProPhoto`
    /// describe, at its own transfer function rather than linear.
    ///
    /// RFC-018 §2.1. The canvas's before/after texture is rendered into this,
    /// not into Display P3: the print it is compared against is in the working
    /// space, and a split comparing P3 against ProPhoto is comparing two
    /// colour spaces rather than two renderings.
    nonisolated(unsafe) static let workingSpace = CGColorSpace(name: CGColorSpace.rommrgb)

    /// One context for the whole app: Core Image contexts are expensive and
    /// cache compiled kernels.
    nonisolated(unsafe) static let context: CIContext = {
        let device = MTLCreateSystemDefaultDevice()!
        return CIContext(mtlDevice: device, options: [
            .workingColorSpace: linearP3,
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
            .highQualityDownsample: true,
        ])
    }()

    // MARK: decode

    static func decode(_ url: URL, settings: DecodeSettings, directPair: Bool = false,
                       checkpoint: () throws -> Void = {}) throws -> DecodedImage {
        // A half-frame pair decodes as its two frames on one piece of film.
        if HalfFramePair.isPair(url) {
            return try PairComposer.decode(url, directInput: directPair ? settings.manualInput : nil, checkpoint: checkpoint)
        }
        let sourceEXIF = sourceEXIF(from: url)
        let source: DecodedImage
        if rawExtensions.contains(url.pathExtension.lowercased()) {
            do {
                source = try decodeRAW(url, settings: settings, sourceEXIF: sourceEXIF, checkpoint: checkpoint)
            } catch Failure.rawFilterUnavailable, Failure.unsupported {
                try checkpoint()
                source = try LibRawFallback.decode(url, settings: settings, sourceEXIF: sourceEXIF)
                try checkpoint()
            }
        } else {
            source = try decodeFlat(url, perspective: settings.perspective, sourceEXIF: sourceEXIF, checkpoint: checkpoint)
        }
        if !settings.manualInput.isNeutral {
            return try source.adjustingInput(settings.manualInput)
        }
        return source.balanced(settings.inputBalance)
    }

    /// Read metadata once at the door. A side channel, with one exception:
    /// RFC-033 (answer E10) replaced "no metadata makes pixels" with "typed
    /// fields only". `ShootingData` resolves the capture date, shutter,
    /// aperture, mode, compensation and 35 mm focal length into the date
    /// back's text and the gate's f-number; nothing else crosses into the
    /// engine, and a field the file lacks is left out, never invented.
    static func sourceEXIF(from url: URL) -> [CFString: Any]? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        else { return nil }
        return exif
    }

    /// Which of the two RAW decodes a filter is for. See the file header.
    enum RAWLook { case linear, display }

    /// A `CIRAWFilter` configured for one of the two decodes. Separate
    /// instances, not one filter read twice: a filter is mutable, and a decode
    /// whose settings could change under an image already handed out is the
    /// kind of sharing this split exists to rule out.
    /// Build one of the two independent RAW looks and report the camera's
    /// white balance before any user override is applied. The values have to
    /// come from this filter itself: constructing a third probe filter costs
    /// another RAW allocation, while an overridden filter no longer exposes
    /// the as-shot pair after the switch below.
    static func rawFilter(_ url: URL, look: RAWLook, settings: DecodeSettings) throws
        -> (filter: CIRAWFilter, asShotTemperature: Double, asShotTint: Double) {
        guard let filter = CIRAWFilter(imageURL: url) else { throw Failure.rawFilterUnavailable(url) }
        let asShotTemperature = Double(filter.neutralTemperature)
        let asShotTint = Double(filter.neutralTint)
        // Geometry: identical in both, or the before/after split compares two
        // registrations of the frame rather than two renderings of it. That is
        // why the user's switch is read **here**, once, and not per look.
        filter.isLensCorrectionEnabled = settings.lensCorrection && filter.isLensCorrectionSupported
        filter.isDraftModeEnabled = false
        if settings.rawInterpretation == .shadowNeutralV1 { filter.shadowBias = 0 }
        if look == .linear {
            // Apple's tone rendering, off: the film model wants sensor response.
            filter.boostAmount = 0
            filter.boostShadowAmount = 0
            filter.isGamutMappingEnabled = false
            filter.localToneMapAmount = 0
            filter.extendedDynamicRangeAmount = 0
        }
        switch settings.whiteBalance {
        case .asShot: break
        default:
            filter.neutralTemperature = Float(settings.temperature)
            filter.neutralTint = Float(settings.tint)
        }
        return (filter, asShotTemperature, asShotTint)
    }

    private static func decodeRAW(_ url: URL, settings: DecodeSettings,
                                  sourceEXIF: [CFString: Any]?,
                                  checkpoint: () throws -> Void) throws -> DecodedImage {
        // A checkpoint before each filter and before each `outputImage` read
        // (which is where the demosaic actually happens) is what makes a
        // superseded decode cost at most one filter.
        try checkpoint()
        let linearResult = try rawFilter(url, look: .linear, settings: settings)
        try checkpoint()
        guard let linear = linearResult.filter.outputImage else { throw Failure.unsupported(url) }
        try checkpoint()
        let displayResult = try rawFilter(url, look: .display, settings: settings)
        let asShotT = displayResult.asShotTemperature
        let asShotTint = displayResult.asShotTint
        try checkpoint()
        guard let display = displayResult.filter.outputImage else { throw Failure.unsupported(url) }
        return DecodedImage(linear: try settings.perspective.applying(to: linear),
                            display: try settings.perspective.applying(to: display), pixelSize: linear.extent.size,
                            isRAW: true,
                            lensCorrectionSupported: displayResult.filter.isLensCorrectionSupported,
                            sourceURL: url,
                            sourceEXIF: sourceEXIF,
                            asShotTemperature: asShotT, asShotTint: asShotTint)
    }

    private static func decodeFlat(_ url: URL, perspective: RawPerspective, sourceEXIF: [CFString: Any]?,
                                   checkpoint: () throws -> Void) throws -> DecodedImage {
        try checkpoint()
        guard let ci = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else {
            throw Failure.unsupported(url)
        }
        // Untagged files: Core Image assumes sRGB for 8-bit, which matches
        // the service's own default; float/16-bit untagged TIFFs are the
        // engine's linear ProPhoto convention.
        var image = ci
        if ci.colorSpace == nil, let src = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            let isFloat = props[kCGImagePropertyIsFloat] as? Bool ?? false
            let depth = props[kCGImagePropertyDepth] as? Int ?? 8
            if (isFloat || depth >= 16), let pp = linearProPhoto {
                image = ci.matchedToWorkingSpace(from: pp) ?? ci
            }
        }
        // Apply once in upright pixels. The scene and display share the same
        // projection, including for EXIF-rotated JPEG and HEIC photographs.
        image = try perspective.applying(to: image)
        return DecodedImage(linear: image, display: image, pixelSize: image.extent.size,
                            isRAW: false, sourceURL: url, sourceEXIF: sourceEXIF,
                            asShotTemperature: nil, asShotTint: nil)
    }

    // MARK: the engine's frame

    /// The frame the engine develops: `decoded.linear` rendered at full
    /// resolution into float32 RGBA **linear ProPhoto**, top row first, in a
    /// shared `MTLBuffer` on `device` that `spk_open_device` borrows.
    ///
    /// This replaces a round trip through a file. The decode used to be
    /// written to a 364 MB half-float TIFF and read back by the same process:
    /// 6.4–7.1 s at 45 MP, against **~230 ms** for this render, measured one
    /// variant per fresh process (HANDOFF-OPEN-PATH §3.4's rule). The file was
    /// also the *less* faithful path — a half-float quantization and a
    /// ProPhoto → P3 → ProPhoto trip — by up to 5.9e-4.
    ///
    /// Three details are load-bearing:
    ///
    /// - **`toBitmap`, into the buffer's own memory.** Rendering here is
    ///   bit-identical to rendering into a `[Float]` (1.4 M samples, 0 Δ) and
    ///   costs the engine no copy. Core Image's `render(_:to:)` into an
    ///   `MTLTexture` over the same buffer is ~40 ms faster and *not*
    ///   identical (2.5e-4), and it needs a vertical flip — which is how this
    ///   app once developed a correct, upside-down photograph (below).
    /// - **No vertical flip.** `render(_:toBitmap:...)` writes top row first,
    ///   unlike `render(_:to:)` into a texture (`makePreviewTexture` needs
    ///   one). Adding a flip on the strength of "Core Image's origin is
    ///   bottom-left" produced an upside-down print that survived a 27-case
    ///   parity suite, because that suite hands the engine an array and never
    ///   comes through here. `testTheEngineFrameIsTopRowFirst` pins it.
    /// - **Linear ProPhoto is requested as the destination**, the space
    ///   `io.input_color_space` names. Asking for the working space instead
    ///   would apply a conversion the engine then applies again.
    ///
    /// Four channels because `.RGBAf` is the only float format Core Image
    /// renders; the engine drops the alpha on the GPU (`spk_take_rgb`, which
    /// is also the copy that ends the borrow).
    static func engineFrame(from decoded: DecodedImage, device: MTLDevice) throws -> EngineFrame {
        try engineFrame(from: decoded.linear, device: device)
    }

    static func engineFrame(from image: CIImage, device: MTLDevice, facesJSON: String? = nil) throws -> EngineFrame {
        try Task.checkCancellation()
        guard let space = linearProPhoto else { throw Failure.noColorSpace }
        // Checked before the `Int` conversion, which traps on infinity.
        guard !image.extent.isInfinite, !image.extent.isEmpty else { throw Failure.emptyFrame }
        let extent = image.extent.integral
        let width = Int(extent.width), height = Int(extent.height)
        let placed = image.transformed(by: .init(translationX: -extent.origin.x, y: -extent.origin.y))
        guard let buffer = device.makeBuffer(length: width * height * 16, options: .storageModeShared) else {
            throw Failure.noFrameBuffer(width * height * 16)
        }
        // In a pool of its own, because `contents()` returns an inner pointer
        // and the call *autoreleases the buffer* to keep it valid — so without
        // this the 727 MB frame outlives every owner that drops it, until
        // whatever pool the calling thread drains next. The engine keeps
        // nothing (`testTheEngineKeepsNothingOfTheCallersBuffer` saw the buffer
        // alive after `open`, and this was the only holder).
        autoreleasepool {
            context.render(placed, toBitmap: buffer.contents(), rowBytes: width * 16,
                           bounds: CGRect(x: 0, y: 0, width: width, height: height),
                           format: .RGBAf, colorSpace: space)
        }
        return EngineFrame(buffer: buffer, width: width, height: height, channels: 4, facesJSON: facesJSON)
    }

    // This runs on the preset worker, never on the main engine's actor or queue.
    static func presetLinearImage(_ source: EngineFrame, factor: CGFloat) -> CIImage? {
        guard source.channels == 3, factor.isFinite, factor > 0,
              source.width > 0, source.height > 0,
              source.buffer.length >= source.width * source.height * 12 else { return nil }
        // Leave at least 1.6× for Core Image's final high-quality resample.
        // Rounding all the way down to the nearest tier softens fine detail.
        var step = 1
        while step < 16 && CGFloat(step * 2) * factor <= 1 / 1.6 { step *= 2 }
        guard step >= 2, source.width % step == 0, source.height % step == 0,
              let space = linearProPhoto else { return nil }
        let w = source.width / step, h = source.height / step
        let device = source.buffer.device
        guard let library = try? device.makeDefaultLibrary(bundle: Bundle(for: Renderer.self)),
              let kernel = library.makeFunction(name: "presetLinearBlocks"),
              let pipeline = try? device.makeComputePipelineState(function: kernel),
              let output = device.makeBuffer(length: w * h * 16, options: .storageModeShared),
              let queue = device.makeCommandQueue(), let command = queue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else { return nil }
        var layout = SIMD2(UInt32(source.width), UInt32(step))
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(source.buffer, offset: 0, index: 0)
        encoder.setBuffer(output, offset: 0, index: 1)
        encoder.setBytes(&layout, length: MemoryLayout.size(ofValue: layout), index: 2)
        encoder.dispatchThreads(MTLSize(width: w, height: h, depth: 1),
            threadsPerThreadgroup: MTLSize(width: pipeline.threadExecutionWidth, height: 4, depth: 1))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { return nil }
        // The CI recipe can outlive this scope. Its Data owns a reference to
        // just the reduced buffer, never the complete engine source.
        let bytes = Data(bytesNoCopy: output.contents(), count: output.length,
                         deallocator: .custom { [output] _, _ in withExtendedLifetime(output) {} })
        let scale = factor * CGFloat(step)
        return CIImage(bitmapData: bytes, bytesPerRow: w * 16, size: CGSize(width: w, height: h),
                       format: .RGBAf, colorSpace: space).transformed(by: .init(scaleX: scale, y: scale))
    }

    // MARK: display preview

    /// Render the *display* decode into a **working-space** texture for the
    /// canvas: the picture shown before a develop, and the original the split
    /// and Space compare the print against. Never the engine's input.
    ///
    /// ROMM rather than Display P3 since RFC-018 §3: the print beside it is in
    /// the working space, so a preview rendered into P3 would put the two
    /// halves of the before/after split in different colour spaces and the
    /// comparison would be measuring the conversion rather than the grade.
    /// The canvas converts it, along with everything else, in the output
    /// transform — one conversion, at the end, per destination.
    static func makePreviewTexture(_ decoded: DecodedImage, device: MTLDevice, maxEdge: Int,
                                   storageMode: MTLStorageMode = .private,
                                   checkpoint: () throws -> Void = {}) rethrows -> MTLTexture? {
        let extent = decoded.display.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        let scale = min(1.0, Double(maxEdge) / Double(max(extent.width, extent.height)))
        var scaled = scale < 1 ? decoded.display.transformed(by: .init(scaleX: scale, y: scale)) : decoded.display
        scaled = scaled.transformed(by: .init(translationX: -scaled.extent.origin.x, y: -scaled.extent.origin.y))
        let target = scaled.extent.integral
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Unorm,
                                                          width: Int(target.width), height: Int(target.height), mipmapped: false)
        d.usage = [.shaderRead, .renderTarget, .shaderWrite]   // .shaderWrite is load-bearing
        d.storageMode = storageMode
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        guard let queue = device.makeCommandQueue(), let cb = queue.makeCommandBuffer() else { return nil }
        // Core Image's origin is bottom-left; Metal's is top-left. Render with
        // a vertical flip so the texture's row 0 is the image's top row —
        // the canvas shader samples with (0,0) at the top.
        let flipped = scaled.transformed(by: CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: 0, y: -target.height))
        // The working space, and a fallback to Display P3 only if Core
        // Graphics will not vend ROMM — which would put the original back in
        // the wrong space, so it is worth a loud line if it ever happens.
        let space = workingSpace ?? displayP3
        // A checkpoint before the render and before the commit: a superseded
        // preview then costs the render it has already enqueued, not the wait.
        try checkpoint()
        context.render(flipped, to: tex, commandBuffer: cb,
                       bounds: CGRect(origin: .zero, size: target.size), colorSpace: space)
        try checkpoint()
        cb.commit()
        cb.waitUntilCompleted()
        return tex
    }

    /// The checkpoint-free form, for the call sites that predate the frame
    /// pipeline (the test suites): a plain non-throwing
    /// function, so none of them needs a `try`. Swift treats a call that uses
    /// a defaulted throwing closure parameter as potentially throwing, which
    /// would force a `try` on every 3-arg call site — so this overload exists
    /// to keep those sites exactly as they are.
    static func makePreviewTexture(_ decoded: DecodedImage, device: MTLDevice,
                                   maxEdge: Int) -> MTLTexture? {
        makePreviewTexture(decoded, device: device, maxEdge: maxEdge, checkpoint: {})
    }

    /// The checkpoint-free form when the caller also chooses storage.
    static func makePreviewTexture(_ decoded: DecodedImage, device: MTLDevice,
                                   maxEdge: Int,
                                   storageMode: MTLStorageMode) -> MTLTexture? {
        makePreviewTexture(decoded, device: device, maxEdge: maxEdge,
                           storageMode: storageMode, checkpoint: {})
    }

    /// Value at a point (0…1 normalised, top-left origin) of the *linear*
    /// decode — working-space RGB, sensor response. Used by the neutral
    /// picker, which needs the scene's values, not Apple's rendering of them.
    static func sampleLinear(_ decoded: DecodedImage, at p: CGPoint, radius: Int = 4) -> SIMD3<Double>? {
        let e = decoded.linear.extent
        let x = e.origin.x + p.x.clamped(to: 0...1) * e.width
        let y = e.origin.y + (1 - p.y.clamped(to: 0...1)) * e.height
        let r = CGFloat(radius)
        let rect = CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r).intersection(e)
        guard !rect.isEmpty else { return nil }
        let avg = CIFilter.areaAverage()
        avg.inputImage = decoded.linear
        avg.extent = rect
        guard let out = avg.outputImage else { return nil }
        var px = [Float](repeating: 0, count: 4)
        context.render(out, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBAf, colorSpace: linearP3)
        guard px[3] > 0.98 else { return nil }
        return SIMD3(Double(px[0]), Double(px[1]), Double(px[2]))
    }

    // Sample the ungraded linear image. Undo the current correction for a
    // repeatable estimate, even when Auto is pressed a second time.
    static func estimateBalance(_ decoded: DecodedImage, current: BalanceShift,
                                point: CGPoint? = nil) -> BalanceShift? {
        let gains = current.linearGains
        if let point {
            guard let rgb = sampleLinear(decoded, at: point) else { return nil }
            return BalanceShift.neutralizing(rgb / gains)
        }
        let bounds = decoded.linear.extent
        guard !bounds.isEmpty, !bounds.isInfinite else { return nil }
        let scale = min(1, 160 / max(bounds.width, bounds.height))
        let w = max(1, Int(bounds.width * scale)), h = max(1, Int(bounds.height * scale))
        let preview = decoded.linear.transformed(by: .init(translationX: -bounds.minX, y: -bounds.minY))
            .transformed(by: .init(scaleX: scale, y: scale))
        var pixels = [SIMD4<Float>](repeating: .zero, count: w * h)
        pixels.withUnsafeMutableBytes { bytes in
            context.render(preview, toBitmap: bytes.baseAddress!, rowBytes: w * 16,
                           bounds: CGRect(x: 0, y: 0, width: w, height: h),
                           format: .RGBAf, colorSpace: linearP3)
        }
        // Median log ratios reject isolated coloured objects and specular
        // highlights. Skip deep shadows, clipped channels and vivid colours.
        var warmth = [Double](), tint = [Double]()
        for pixel in pixels where pixel.w > 0.98 {
            let rgb = SIMD3<Double>(Double(pixel.x), Double(pixel.y), Double(pixel.z)) / gains
            let low = min(rgb.x, rgb.y, rgb.z), high = max(rgb.x, rgb.y, rgb.z)
            guard low > 0.008, high < 0.94, low > 0.52 * high,
                  let shift = BalanceShift.neutralizing(rgb) else { continue }
            warmth.append(shift.warmth)
            tint.append(shift.tint)
        }
        guard warmth.count >= max(1, pixels.count / 100) else { return nil }
        let middle = warmth.count / 2
        return BalanceShift(warmth: warmth.sorted()[middle], tint: tint.sorted()[middle])
    }
}

extension BalanceShift {
    // Log-channel gains in the decoder's extended linear Display P3 space.
    // Preserve the Y of a neutral input. No clipping before film exposure.
    var linearGains: SIMD3<Double> {
        let t = warmth.clamped(to: -100...100) / 100
        let g = tint.clamped(to: -100...100) / 100
        let v = SIMD3<Double>(exp2(t), exp2(-g), exp2(-t))
        return v / (0.228975 * v.x + 0.691739 * v.y + 0.079286 * v.z)
    }

    static func neutralizing(_ rgb: SIMD3<Double>) -> BalanceShift? {
        guard rgb.x.isFinite, rgb.y.isFinite, rgb.z.isFinite,
              min(rgb.x, rgb.y, rgb.z) > 0.001, max(rgb.x, rgb.y, rgb.z) < 0.999 else { return nil }
        let t = 50 * log2(rgb.z / rgb.x)
        let g = 100 * log2(rgb.y / sqrt(rgb.x * rgb.z))
        guard abs(t) <= 100, abs(g) <= 100 else { return nil }
        return BalanceShift(warmth: t, tint: g)
    }
}

extension DecodedImage {
    // Compile once for Core Image's extended linear Display P3 working space.
    private static let inputKernel = Result<CIColorKernel, Error> {
        let kernels = try CIKernel.kernels(withMetalString: """
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        [[stitchable]] float4 directInput(coreimage::sample_t pixel, float4 tone, float saturation) {
            float3 rgb = pixel.rgb / max(pixel.a, 1e-6f);
            const float y = dot(rgb, float3(0.228975f, 0.691739f, 0.079286f));
            // Adjust log luminance around 18% grey. Each mapping has positive slope
            // even at the slider limits. Preserve headroom and ratios across channels.
            if (y > 1e-8f && any(tone != 0.0f)) {
                float x = log2(y / 0.18f);
                float contrast = tone.x * 5.0f * tanh(x / 5.0f);
                x += contrast;
                float middle = tone.y / (1.0f + x*x/9.0f);
                x += middle;
                float zones = tone.z * smoothstep(0.0f, 4.0f, x)
                            + tone.w * smoothstep(0.0f, 4.0f, -x);
                rgb *= exp2(contrast + middle + zones);
            }
            if (saturation != 0.0f) {
                float light = dot(rgb, float3(0.228975f, 0.691739f, 0.079286f));
                float low = min(rgb.r, min(rgb.g, rgb.b));
                float room = clamp(low / max(light, 1e-8f), 0.0f, 1.0f);
                rgb += (rgb - light) * (saturation > 0.0f ? saturation * room : saturation);
            }
            return float4(rgb * pixel.a, pixel.a);
        }
        """)
        guard let kernel = kernels.first as? CIColorKernel else { throw ImageDecoder.Failure.inputTone }
        return kernel
    }

    func adjustingInput(_ input: ManualInput) throws -> DecodedImage {
        let base = balanced(input.balance, exposure: input.exposure)
        guard input.hasToneOrSaturation else { return base }
        let kernel = try Self.inputKernel.get()
        let tone = CIVector(x: input.contrast.clamped(to: -50...50) / 100,
                            y: input.brightness.clamped(to: -50...50) / 50,
                            z: input.highlights.clamped(to: -100...100) / 50,
                            w: input.shadows.clamped(to: -100...100) / 50)
        let saturation = input.saturation.clamped(to: -100...100) / 100
        return try base.mappingInput { image in
            guard let adjusted = kernel.apply(extent: image.extent, arguments: [image, tone, saturation])
            else { throw ImageDecoder.Failure.inputTone }
            return adjusted
        }
    }

    func balanced(_ shift: BalanceShift, exposure: Double = 0) -> DecodedImage {
        guard !shift.isNeutral || exposure != 0 else { return self }
        let gain = shift.linearGains * exp2(exposure.clamped(to: -5...5))
        func corrected(_ image: CIImage) -> CIImage {
            image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: gain.x, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: gain.y, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: gain.z, w: 0)
            ])
        }
        return mappingInput(corrected)
    }

    private func mappingInput(_ corrected: (CIImage) throws -> CIImage) rethrows -> DecodedImage {
        try DecodedImage(linear: corrected(linear), display: corrected(display),
                            pixelSize: pixelSize, isRAW: isRAW,
                            lensCorrectionSupported: lensCorrectionSupported,
                            sourceURL: sourceURL, sourceEXIF: sourceEXIF,
                            asShotTemperature: asShotTemperature, asShotTint: asShotTint,
                            lifetime: lifetime, faceDisplay: corrected(faceDisplay))
    }
}
