import CoreGraphics
import Foundation
import ImageIO
import Messages
import UniformTypeIdentifiers

/// Prepares an iMessage-compliant `MSSticker` file URL (`<= 500 KB`) inside the
/// extension's private cache while NEVER modifying cloud or main-app lossless GIFs.
///
/// - If the downloaded original GIF is already `<= 495 KB`: uses the exact
///   original bytes directly (zero re-encoding!).
/// - If the GIF exceeds `495 KB`: builds a compact animated GIF sticker replica
///   in `Caches/ovolite_stickers_cache/stickers/` using progressive resolution +
///   uniform frame sampling (preserving original playback duration!), falling back
///   to a crisp PNG sticker only in extreme cases so `MSSticker` creation never fails.
final class StickerMediaProcessor {
    static let shared = StickerMediaProcessor()

    /// Apple's hard limit for `MSSticker` is 500 KB (512,000 bytes).
    /// Keep a tiny safety margin below 500 KB.
    static let maxStickerBytes: Int = 495 * 1024

    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.memesync.ovolite.sticker-builder"
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .userInitiated
        return q
    }()

    private init() {}

    private var stickerCacheDir: URL {
        let dir = ExtensionVault.shared.cacheRootURL.appendingPathComponent("stickers", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func cachedStickerFileURL(for item: StickerMemeItem) -> URL? {
        let fm = FileManager.default
        let gifOut = stickerCacheDir.appendingPathComponent("\(item.sha256)_stk.gif")
        if fm.fileExists(atPath: gifOut.path), fileSize(gifOut) <= Self.maxStickerBytes {
            return gifOut
        }
        let pngOut = stickerCacheDir.appendingPathComponent("\(item.sha256)_stk.png")
        if fm.fileExists(atPath: pngOut.path), fileSize(pngOut) <= Self.maxStickerBytes {
            return pngOut
        }
        return nil
    }

    /// Returns a ready-to-use `MSSticker` file URL (`<= 495 KB`) for [item],
    /// downloading the original GIF if needed.
    func prepareStickerURL(for item: StickerMemeItem) async throws -> URL {
        if let existing = cachedStickerFileURL(for: item) {
            return existing
        }

        let originalURL = try await SupabaseStickerClient.shared.ensureOriginalGif(for: item)
        if fileSize(originalURL) > 0 && fileSize(originalURL) <= Self.maxStickerBytes {
            return originalURL
        }

        let gifDest = stickerCacheDir.appendingPathComponent("\(item.sha256)_stk.gif")
        let pngDest = stickerCacheDir.appendingPathComponent("\(item.sha256)_stk.png")

        return try await withCheckedThrowingContinuation { continuation in
            queue.addOperation {
                if let built = Self.buildCompactAnimatedSticker(from: originalURL, gifDest: gifDest, pngDest: pngDest) {
                    continuation.resume(returning: built)
                } else {
                    continuation.resume(throwing: StickerClientError.httpError(422, "无法生成 ≤500KB 贴纸缓存"))
                }
            }
        }
    }

    private func fileSize(_ url: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    }

    private static func buildCompactAnimatedSticker(
        from sourceURL: URL,
        gifDest: URL,
        pngDest: URL
    ) -> URL? {
        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
            return nil
        }
        let totalFrames = CGImageSourceGetCount(source)
        guard totalFrames > 0 else { return nil }

        // Progressive compression tiers: preserve animation smoothness first!
        let tiers: [(maxEdge: Int, maxFrames: Int)] = [
            (300, 22),
            (240, 16),
            (180, 12),
            (140, 8),
        ]

        for tier in tiers {
            if renderAnimatedGif(
                source: source,
                totalFrames: totalFrames,
                maxEdge: tier.maxEdge,
                maxFrames: tier.maxFrames,
                destination: gifDest
            ) {
                let bytes = (try? FileManager.default.attributesOfItem(atPath: gifDest.path)[.size] as? Int) ?? Int.max
                if bytes > 0 && bytes <= maxStickerBytes {
                    return gifDest
                }
            }
        }

        // Remove oversized GIF attempt before falling back to crisp static PNG sticker.
        try? FileManager.default.removeItem(at: gifDest)

        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 300,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cgImg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary),
              let dest = CGImageDestinationCreateWithURL(pngDest as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImg, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return pngDest
    }

    private static func renderAnimatedGif(
        source: CGImageSource,
        totalFrames: Int,
        maxEdge: Int,
        maxFrames: Int,
        destination: URL
    ) -> Bool {
        let sampledIndices: [Int]
        if totalFrames <= maxFrames {
            sampledIndices = Array(0..<totalFrames)
        } else {
            let step = Double(totalFrames) / Double(maxFrames)
            sampledIndices = (0..<maxFrames).map { min(totalFrames - 1, Int(Double($0) * step)) }
        }
        let durationScale = Double(totalFrames) / Double(max(1, sampledIndices.count))

        let tmpURL = destination.appendingPathExtension("tmp")
        try? FileManager.default.removeItem(at: tmpURL)

        guard let dest = CGImageDestinationCreateWithURL(
            tmpURL as CFURL,
            UTType.gif.identifier as CFString,
            sampledIndices.count,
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

        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxEdge,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]

        for idx in sampledIndices {
            autoreleasepool {
                guard let frameImage = CGImageSourceCreateThumbnailAtIndex(source, idx, thumbOptions as CFDictionary) else {
                    return
                }
                let rawDelay = frameDelay(source: source, index: idx)
                let adjustedDelay = max(0.04, min(0.8, rawDelay * durationScale))
                let frameProps: [CFString: Any] = [
                    kCGImagePropertyGIFDictionary: [
                        kCGImagePropertyGIFDelayTime: adjustedDelay,
                        kCGImagePropertyGIFUnclampedDelayTime: adjustedDelay,
                    ],
                ]
                CGImageDestinationAddImage(dest, frameImage, frameProps as CFDictionary)
            }
        }

        guard CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: tmpURL)
            return false
        }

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
