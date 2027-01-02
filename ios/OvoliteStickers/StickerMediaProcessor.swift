import CoreGraphics
import Foundation
import ImageIO
import Messages
import UniformTypeIdentifiers

/// Prepares crisp, large iMessage-compliant `MSSticker` files (`<= 500 KB`) inside
/// the extension's private cache while NEVER modifying cloud or main-app lossless GIFs.
///
/// Why v2?
/// Apple renders `MSSticker` according to pixel dimensions at `@3x`
/// (`300px` = 100pt, `408px` = 136pt, `618px` = Large 206pt), with a hard 500 KB cap.
/// v1 compressed large GIFs down to 140–300px GIFs, making them tiny and blurry.
/// v2 encodes opaque animations as hardware `public.heics` (24-bit color, 4x–6x smaller
/// than GIF) and transparent animations as animated `APNG` first, fitting crisp
/// `512–618 px` stickers comfortably inside 495 KB.
final class StickerMediaProcessor {
    static let shared = StickerMediaProcessor()

    /// Apple's hard limit for `MSSticker` is 500 KB (512,000 bytes).
    /// Keep a small safety margin below 500 KB.
    static let maxStickerBytes: Int = 495 * 1024
    static let minComfortEdge: Int = 480
    static let largeStickerEdge: Int = 618
    static let maxUpscaleFactor: CGFloat = 2.4

    private static let heicsTypeIdentifier: CFString = "public.heics" as CFString
    private static let prunedLegacyKey = "ovolite_pruned_legacy_stk_v1"

    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.memesync.ovolite.sticker-builder-v2"
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .userInitiated
        return q
    }()

    private init() {
        pruneLegacyV1CachesOnce()
    }

    private var stickerCacheDir: URL {
        let dir = ExtensionVault.shared.cacheRootURL.appendingPathComponent("stickers", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Removes blurry v1 `*_stk.gif` / `*_stk.png` files once after upgrading to v2.
    private func pruneLegacyV1CachesOnce() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.prunedLegacyKey) else { return }
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: stickerCacheDir, includingPropertiesForKeys: nil) {
            for url in files {
                let name = url.lastPathComponent
                if name.hasSuffix("_stk.gif") || name.hasSuffix("_stk.png") {
                    try? fm.removeItem(at: url)
                }
            }
        }
        defaults.set(true, forKey: Self.prunedLegacyKey)
    }

    func cachedStickerFileURL(for item: StickerMemeItem) -> URL? {
        let fm = FileManager.default
        let candidates = [
            stickerCacheDir.appendingPathComponent("\(item.sha256)_stk_v2.heics"),
            stickerCacheDir.appendingPathComponent("\(item.sha256)_stk_v2.png"),
            stickerCacheDir.appendingPathComponent("\(item.sha256)_stk_v2.gif"),
        ]
        for url in candidates {
            let size = fileSize(url)
            if fm.fileExists(atPath: url.path), size > 0, size <= Self.maxStickerBytes {
                return url
            }
        }
        return nil
    }

    /// Returns a ready-to-use crisp `MSSticker` file URL (`<= 495 KB`) for [item],
    /// downloading the original GIF if needed.
    func prepareStickerURL(for item: StickerMemeItem) async throws -> URL {
        if let existing = cachedStickerFileURL(for: item) {
            return existing
        }

        let originalURL = try await SupabaseStickerClient.shared.ensureOriginalGif(for: item)
        let origSize = fileSize(originalURL)
        let dims = Self.sourceMaxEdge(of: originalURL)

        // Bypass re-encoding ONLY when the original GIF is already crisp (>= 480 px)
        // AND fits safely inside iMessage's 500 KB MSSticker cap.
        if origSize > 0, origSize <= Self.maxStickerBytes, dims >= Self.minComfortEdge {
            return originalURL
        }

        let heicsDest = stickerCacheDir.appendingPathComponent("\(item.sha256)_stk_v2.heics")
        let pngDest = stickerCacheDir.appendingPathComponent("\(item.sha256)_stk_v2.png")
        let gifDest = stickerCacheDir.appendingPathComponent("\(item.sha256)_stk_v2.gif")

        return try await withCheckedThrowingContinuation { continuation in
            queue.addOperation {
                if let built = Self.buildHighResSticker(
                    from: originalURL,
                    heicsDest: heicsDest,
                    pngDest: pngDest,
                    gifDest: gifDest
                ) {
                    continuation.resume(returning: built)
                } else {
                    continuation.resume(throwing: StickerClientError.httpError(422, "无法生成 ≤500KB 高清贴纸"))
                }
            }
        }
    }

    private func fileSize(_ url: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    }

    private static func diskFileSize(_ url: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? Int.max
    }

    private static func sourceMaxEdge(of url: URL) -> Int {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return 0
        }
        let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        return max(w, h)
    }

    private static func buildHighResSticker(
        from sourceURL: URL,
        heicsDest: URL,
        pngDest: URL,
        gifDest: URL
    ) -> URL? {
        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
            return nil
        }
        let totalFrames = CGImageSourceGetCount(source)
        guard totalFrames > 0 else { return nil }

        let canvasSize = readCanvasSize(source: source)
        guard canvasSize.width > 0 && canvasSize.height > 0 else { return nil }

        let hasAlpha = detectTransparency(source: source, totalFrames: totalFrames)

        // Single-frame GIF: try crisp PNG first, then HEICS fallback.
        if totalFrames == 1 {
            for edge in [largeStickerEdge, 512, 408] {
                let target = targetEvenSize(canvas: canvasSize, desiredMaxEdge: edge)
                if renderStaticPng(source: source, targetSize: target, hasAlpha: hasAlpha, destination: pngDest),
                   diskFileSize(pngDest) <= maxStickerBytes {
                    return pngDest
                }
            }
            try? FileManager.default.removeItem(at: pngDest)
            for (edge, q) in [(largeStickerEdge, 0.80), (512, 0.72), (408, 0.60)] {
                let target = targetEvenSize(canvas: canvasSize, desiredMaxEdge: edge)
                if renderHEICS(
                    source: source,
                    totalFrames: 1,
                    targetSize: target,
                    maxFrames: 1,
                    quality: q,
                    hasAlpha: hasAlpha,
                    destination: heicsDest
                ), diskFileSize(heicsDest) <= maxStickerBytes {
                    return heicsDest
                }
            }
            try? FileManager.default.removeItem(at: heicsDest)
            return nil
        }

        // Animated sticker with real transparency: try animated APNG first to keep crisp cutout alpha!
        if hasAlpha {
            let apngTiers: [(maxEdge: Int, maxFrames: Int)] = [
                (540, 18),
                (480, 14),
                (408, 12),
            ]
            for tier in apngTiers {
                let target = targetEvenSize(canvas: canvasSize, desiredMaxEdge: tier.maxEdge)
                if renderAnimatedAPNG(
                    source: source,
                    totalFrames: totalFrames,
                    targetSize: target,
                    maxFrames: tier.maxFrames,
                    destination: pngDest
                ) {
                    let bytes = diskFileSize(pngDest)
                    if bytes > 0 && bytes <= maxStickerBytes {
                        return pngDest
                    }
                }
            }
            try? FileManager.default.removeItem(at: pngDest)
        }

        // Primary high-res animated encoder: hardware HEICS (public.heics).
        let heicsTiers: [(maxEdge: Int, maxFrames: Int, quality: Double)] = [
            (618, 26, 0.78),
            (560, 22, 0.72),
            (512, 18, 0.65),
            (460, 16, 0.58),
            (408, 14, 0.52),
            (360, 12, 0.45),
        ]
        for tier in heicsTiers {
            let target = targetEvenSize(canvas: canvasSize, desiredMaxEdge: tier.maxEdge)
            if renderHEICS(
                source: source,
                totalFrames: totalFrames,
                targetSize: target,
                maxFrames: tier.maxFrames,
                quality: tier.quality,
                hasAlpha: hasAlpha,
                destination: heicsDest
            ) {
                let bytes = diskFileSize(heicsDest)
                if bytes > 0 && bytes <= maxStickerBytes {
                    return heicsDest
                }
            }
        }
        try? FileManager.default.removeItem(at: heicsDest)

        // Fallback animated GIF tiers (still far larger & sharper than legacy v1).
        let gifTiers: [(maxEdge: Int, maxFrames: Int)] = [
            (480, 18),
            (408, 14),
            (320, 12),
            (260, 10),
        ]
        for tier in gifTiers {
            let target = targetEvenSize(canvas: canvasSize, desiredMaxEdge: tier.maxEdge)
            if renderAnimatedGif(
                source: source,
                totalFrames: totalFrames,
                targetSize: target,
                maxFrames: tier.maxFrames,
                hasAlpha: hasAlpha,
                destination: gifDest
            ) {
                let bytes = diskFileSize(gifDest)
                if bytes > 0 && bytes <= maxStickerBytes {
                    return gifDest
                }
            }
        }
        try? FileManager.default.removeItem(at: gifDest)

        // Ultimate fallback: single crisp 540px PNG sticker.
        let fallbackSize = targetEvenSize(canvas: canvasSize, desiredMaxEdge: 540)
        if renderStaticPng(source: source, targetSize: fallbackSize, hasAlpha: hasAlpha, destination: pngDest),
           diskFileSize(pngDest) <= maxStickerBytes {
            return pngDest
        }
        try? FileManager.default.removeItem(at: pngDest)
        return nil
    }

    // MARK: - Sizing & Alpha Detection

    private static func readCanvasSize(source: CGImageSource) -> CGSize {
        if let containerProps = CGImageSourceCopyProperties(source, nil) as? [CFString: Any],
           let gifProps = containerProps[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
            let w = (gifProps[kCGImagePropertyGIFCanvasPixelWidth] as? NSNumber)?.doubleValue ?? 0
            let h = (gifProps[kCGImagePropertyGIFCanvasPixelHeight] as? NSNumber)?.doubleValue ?? 0
            if w > 0 && h > 0 {
                return CGSize(width: w, height: h)
            }
        }
        if let frameProps = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            let w = (frameProps[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
            let h = (frameProps[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
            if w > 0 && h > 0 {
                return CGSize(width: w, height: h)
            }
        }
        return .zero
    }

    /// Computes even pixel dimensions (required by hardware HEVC encoders),
    /// smoothly upscaling small GIFs up to `2.4x` max source edge so stickers look large & sharp.
    private static func targetEvenSize(canvas: CGSize, desiredMaxEdge: Int) -> CGSize {
        let maxSrc = max(canvas.width, canvas.height)
        guard maxSrc > 0 else { return CGSize(width: 512, height: 512) }

        let allowedMax = max(maxSrc, min(CGFloat(largeStickerEdge), maxSrc * maxUpscaleFactor))
        let targetMax = min(CGFloat(desiredMaxEdge), allowedMax)
        let scale = targetMax / maxSrc

        func toEven(_ value: CGFloat) -> CGFloat {
            let rounded = max(2, Int((value / 2.0).rounded()) * 2)
            return CGFloat(rounded)
        }

        return CGSize(width: toEven(canvas.width * scale), height: toEven(canvas.height * scale))
    }

    /// Samples up to 3 frames into a 32×32 RGBA bitmap to detect real cutout transparency.
    private static func detectTransparency(source: CGImageSource, totalFrames: Int) -> Bool {
        let probeIndices: [Int]
        if totalFrames <= 1 {
            probeIndices = [0]
        } else if totalFrames == 2 {
            probeIndices = [0, 1]
        } else {
            probeIndices = [0, totalFrames / 2, totalFrames - 1]
        }

        let side = 32
        let bytesPerRow = side * 4
        var buffer = [UInt8](repeating: 255, count: bytesPerRow * side)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        for idx in probeIndices {
            let hasAlpha = autoreleasepool { () -> Bool in
                guard let cgImg = CGImageSourceCreateImageAtIndex(source, idx, nil) else {
                    return false
                }
                let info = cgImg.alphaInfo
                if info == .none || info == .noneSkipFirst || info == .noneSkipLast {
                    return false
                }
                buffer.withUnsafeMutableBytes { raw in
                    guard let base = raw.baseAddress,
                          let ctx = CGContext(
                              data: base,
                              width: side,
                              height: side,
                              bitsPerComponent: 8,
                              bytesPerRow: bytesPerRow,
                              space: colorSpace,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                          ) else {
                        return
                    }
                    ctx.clear(CGRect(x: 0, y: 0, width: side, height: side))
                    ctx.draw(cgImg, in: CGRect(x: 0, y: 0, width: side, height: side))
                }
                for i in stride(from: 3, to: buffer.count, by: 4) {
                    if buffer[i] < 250 {
                        return true
                    }
                }
                return false
            }
            if hasAlpha { return true }
        }
        return false
    }

    private static func scaleImage(_ image: CGImage, to size: CGSize, hasAlpha: Bool) -> CGImage? {
        let w = max(2, Int(size.width))
        let h = max(2, Int(size.height))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo: UInt32 = hasAlpha
            ? CGImageAlphaInfo.premultipliedLast.rawValue
            : CGImageAlphaInfo.noneSkipLast.rawValue

        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.interpolationQuality = .high
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        if hasAlpha {
            ctx.clear(rect)
        } else {
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(rect)
        }
        ctx.draw(image, in: rect)
        return ctx.makeImage()
    }

    private static func sampledFrameIndices(totalFrames: Int, maxFrames: Int) -> (indices: [Int], durationScale: Double) {
        if totalFrames <= maxFrames {
            return (Array(0..<totalFrames), 1.0)
        }
        let step = Double(totalFrames) / Double(maxFrames)
        let indices = (0..<maxFrames).map { min(totalFrames - 1, Int(Double($0) * step)) }
        let scale = Double(totalFrames) / Double(max(1, indices.count))
        return (indices, scale)
    }

    // MARK: - Encoders

    private static func renderHEICS(
        source: CGImageSource,
        totalFrames: Int,
        targetSize: CGSize,
        maxFrames: Int,
        quality: Double,
        hasAlpha: Bool,
        destination: URL
    ) -> Bool {
        let sample = sampledFrameIndices(totalFrames: totalFrames, maxFrames: maxFrames)
        let tmpURL = destination.appendingPathExtension("tmp")
        try? FileManager.default.removeItem(at: tmpURL)

        guard let dest = CGImageDestinationCreateWithURL(
            tmpURL as CFURL,
            Self.heicsTypeIdentifier,
            sample.indices.count,
            nil
        ) else {
            return false
        }

        let topProps: [CFString: Any] = [
            kCGImagePropertyHEICSDictionary: [
                kCGImagePropertyHEICSLoopCount: 0,
            ],
        ]
        CGImageDestinationSetProperties(dest, topProps as CFDictionary)

        var added = 0
        for idx in sample.indices {
            autoreleasepool {
                guard let raw = CGImageSourceCreateImageAtIndex(source, idx, nil),
                      let frame = scaleImage(raw, to: targetSize, hasAlpha: hasAlpha) else {
                    return
                }
                let rawDelay = frameDelay(source: source, index: idx)
                let adjustedDelay = max(0.04, min(0.8, rawDelay * sample.durationScale))
                let frameProps: [CFString: Any] = [
                    kCGImageDestinationLossyCompressionQuality: quality,
                    kCGImagePropertyHEICSDictionary: [
                        kCGImagePropertyHEICSDelayTime: adjustedDelay,
                        kCGImagePropertyHEICSUnclampedDelayTime: adjustedDelay,
                    ],
                ]
                CGImageDestinationAddImage(dest, frame, frameProps as CFDictionary)
                added += 1
            }
        }

        guard added > 0, CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: tmpURL)
            return false
        }
        return atomicReplace(tmpURL: tmpURL, destination: destination)
    }

    private static func renderAnimatedAPNG(
        source: CGImageSource,
        totalFrames: Int,
        targetSize: CGSize,
        maxFrames: Int,
        destination: URL
    ) -> Bool {
        let sample = sampledFrameIndices(totalFrames: totalFrames, maxFrames: maxFrames)
        let tmpURL = destination.appendingPathExtension("tmp")
        try? FileManager.default.removeItem(at: tmpURL)

        guard let dest = CGImageDestinationCreateWithURL(
            tmpURL as CFURL,
            UTType.png.identifier as CFString,
            sample.indices.count,
            nil
        ) else {
            return false
        }

        let topProps: [CFString: Any] = [
            kCGImagePropertyPNGDictionary: [
                kCGImagePropertyAPNGLoopCount: 0,
            ],
        ]
        CGImageDestinationSetProperties(dest, topProps as CFDictionary)

        var added = 0
        for idx in sample.indices {
            autoreleasepool {
                guard let raw = CGImageSourceCreateImageAtIndex(source, idx, nil),
                      let frame = scaleImage(raw, to: targetSize, hasAlpha: true) else {
                    return
                }
                let rawDelay = frameDelay(source: source, index: idx)
                let adjustedDelay = max(0.04, min(0.8, rawDelay * sample.durationScale))
                let frameProps: [CFString: Any] = [
                    kCGImagePropertyPNGDictionary: [
                        kCGImagePropertyAPNGDelayTime: adjustedDelay,
                        kCGImagePropertyAPNGUnclampedDelayTime: adjustedDelay,
                    ],
                ]
                CGImageDestinationAddImage(dest, frame, frameProps as CFDictionary)
                added += 1
            }
        }

        guard added > 0, CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: tmpURL)
            return false
        }
        return atomicReplace(tmpURL: tmpURL, destination: destination)
    }

    private static func renderAnimatedGif(
        source: CGImageSource,
        totalFrames: Int,
        targetSize: CGSize,
        maxFrames: Int,
        hasAlpha: Bool,
        destination: URL
    ) -> Bool {
        let sample = sampledFrameIndices(totalFrames: totalFrames, maxFrames: maxFrames)
        let tmpURL = destination.appendingPathExtension("tmp")
        try? FileManager.default.removeItem(at: tmpURL)

        guard let dest = CGImageDestinationCreateWithURL(
            tmpURL as CFURL,
            UTType.gif.identifier as CFString,
            sample.indices.count,
            nil
        ) else {
            return false
        }

        let gifProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0,
            ],
        ]
        CGImageDestinationSetProperties(dest, gifProps as CFDictionary)

        var added = 0
        for idx in sample.indices {
            autoreleasepool {
                guard let raw = CGImageSourceCreateImageAtIndex(source, idx, nil),
                      let frame = scaleImage(raw, to: targetSize, hasAlpha: hasAlpha) else {
                    return
                }
                let rawDelay = frameDelay(source: source, index: idx)
                let adjustedDelay = max(0.04, min(0.8, rawDelay * sample.durationScale))
                let frameProps: [CFString: Any] = [
                    kCGImagePropertyGIFDictionary: [
                        kCGImagePropertyGIFDelayTime: adjustedDelay,
                        kCGImagePropertyGIFUnclampedDelayTime: adjustedDelay,
                    ],
                ]
                CGImageDestinationAddImage(dest, frame, frameProps as CFDictionary)
                added += 1
            }
        }

        guard added > 0, CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: tmpURL)
            return false
        }
        return atomicReplace(tmpURL: tmpURL, destination: destination)
    }

    private static func renderStaticPng(
        source: CGImageSource,
        targetSize: CGSize,
        hasAlpha: Bool,
        destination: URL
    ) -> Bool {
        guard let raw = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let frame = scaleImage(raw, to: targetSize, hasAlpha: hasAlpha) else {
            return false
        }
        let tmpURL = destination.appendingPathExtension("tmp")
        try? FileManager.default.removeItem(at: tmpURL)
        guard let dest = CGImageDestinationCreateWithURL(
            tmpURL as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return false
        }
        CGImageDestinationAddImage(dest, frame, nil)
        guard CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: tmpURL)
            return false
        }
        return atomicReplace(tmpURL: tmpURL, destination: destination)
    }

    private static func atomicReplace(tmpURL: URL, destination: URL) -> Bool {
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: tmpURL, to: destination)
            return true
        } catch {
            try? FileManager.default.removeItem(at: tmpURL)
            return false
        }
    }

    private static func frameDelay(source: CGImageSource, index: Int) -> Double {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let gifDict = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] else {
            return 0.1
        }
        if let unclamped = gifDict[kCGImagePropertyGIFUnclampedDelayTime] as? Double, unclamped > 0.01 {
            return unclamped
        }
        if let clamped = gifDict[kCGImagePropertyGIFDelayTime] as? Double, clamped > 0.01 {
            return clamped
        }
        return 0.1
    }
}
