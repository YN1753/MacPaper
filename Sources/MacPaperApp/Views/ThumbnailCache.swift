import AppKit
import Foundation
import ImageIO
import MacPaperCore
import SwiftUI

/// Thread-safe shared thumbnail cache supporting both:
/// - Local images & GIFs downsampled to a single static frame via `CGImageSourceCreateThumbnailAtIndex`
/// - Remote Steam thumbnails backed by a shared disk/memory `URLCache` + `NSCache`.
final class ThumbnailCache: @unchecked Sendable {
    static let shared = ThumbnailCache()

    private let memoryCache = NSCache<NSString, NSImage>()
    private let session: URLSession

    private init() {
        memoryCache.countLimit = 300
        memoryCache.totalCostLimit = 64 * 1024 * 1024 // 64 MB

        let urlCache = URLCache(
            memoryCapacity: 32 * 1024 * 1024,
            diskCapacity: 128 * 1024 * 1024,
            diskPath: "MacPaperThumbnailCache"
        )
        let config = URLSessionConfiguration.default
        config.urlCache = urlCache
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 15
        self.session = URLSession(configuration: config)
    }

    func clearCache() {
        memoryCache.removeAllObjects()
        session.configuration.urlCache?.removeAllCachedResponses()
    }

    func cachedImage(for url: URL, maxPixelSize: Int) -> NSImage? {
        memoryCache.object(forKey: cacheKey(for: url, maxPixelSize: maxPixelSize))
    }

    func loadThumbnail(url: URL, maxPixelSize: Int = 640) async -> NSImage? {
        let key = cacheKey(for: url, maxPixelSize: maxPixelSize)
        if let cached = memoryCache.object(forKey: key) {
            return cached
        }

        let image: NSImage?
        if url.isFileURL {
            image = await Task.detached(priority: .utility) {
                Self.downsampleFileURL(url, maxPixelSize: maxPixelSize)
            }.value
        } else {
            image = await loadRemoteThumbnail(url: url, maxPixelSize: maxPixelSize)
        }

        if let image {
            let cost = max(1, Int(image.size.width * image.size.height * 4))
            memoryCache.setObject(image, forKey: key, cost: cost)
        }
        return image
    }

    private func loadRemoteThumbnail(url: URL, maxPixelSize: Int) async -> NSImage? {
        var request = URLRequest(url: url)
        request.cachePolicy = .returnCacheDataElseLoad
        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            return await Task.detached(priority: .utility) {
                Self.downsampleData(data, maxPixelSize: maxPixelSize)
            }.value
        } catch {
            return nil
        }
    }

    private func cacheKey(for url: URL, maxPixelSize: Int) -> NSString {
        "\(url.absoluteString)#\(maxPixelSize)" as NSString
    }

    private static func downsampleFileURL(_ url: URL, maxPixelSize: Int) -> NSImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        return createThumbnail(from: source, maxPixelSize: maxPixelSize)
    }

    private static func downsampleData(_ data: Data, maxPixelSize: Int) -> NSImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }
        return createThumbnail(from: source, maxPixelSize: maxPixelSize)
    }

    private static func createThumbnail(from source: CGImageSource, maxPixelSize: Int) -> NSImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        // Sample frame 0 for GIFs/WebPs; if multi-frame and frame 0 is near-black (fade-in), use the middle frame.
        let frameCount = CGImageSourceGetCount(source)
        guard let firstFrame = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        var chosen = firstFrame
        if frameCount > 1 && isNearBlack(firstFrame),
           let midFrame = CGImageSourceCreateThumbnailAtIndex(source, frameCount / 2, options as CFDictionary) {
            chosen = midFrame
        }
        return NSImage(cgImage: chosen, size: NSSize(width: chosen.width, height: chosen.height))
    }

    private static func isNearBlack(_ cgImage: CGImage) -> Bool {
        let sampleSize = 16
        var pixels = [UInt8](repeating: 0, count: sampleSize * sampleSize * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: &pixels,
            width: sampleSize,
            height: sampleSize,
            bitsPerComponent: 8,
            bytesPerRow: sampleSize * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return false
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))

        var brightnessSum: Double = 0
        var alphaSum: Double = 0
        let count = sampleSize * sampleSize
        for i in 0..<count {
            let base = i * 4
            let r = Double(pixels[base])
            let g = Double(pixels[base + 1])
            let b = Double(pixels[base + 2])
            let a = Double(pixels[base + 3])
            brightnessSum += (r + g + b) / 3.0
            alphaSum += a
        }
        let avgBrightness = brightnessSum / Double(count)
        let avgAlpha = alphaSum / Double(count)
        return avgAlpha > 10 && avgBrightness < 8.0
    }
}

@MainActor
private final class CachedThumbnailLoader: ObservableObject {
    @Published var image: NSImage?
    private var loadedKey: String?

    func load(url: URL?, maxPixelSize: Int) async {
        let nextKey = url.map { "\($0.absoluteString)#\(maxPixelSize)" }
        guard loadedKey != nextKey else { return }
        loadedKey = nextKey
        guard let url else {
            image = nil
            return
        }
        if let immediate = ThumbnailCache.shared.cachedImage(for: url, maxPixelSize: maxPixelSize) {
            image = immediate
            return
        }
        let decoded = await ThumbnailCache.shared.loadThumbnail(url: url, maxPixelSize: maxPixelSize)
        guard !Task.isCancelled, loadedKey == nextKey else { return }
        image = decoded
    }
}

struct CachedThumbnailView: View {
    let url: URL?
    var fallbackSymbol: String = "photo"
    var fallbackColors: [Color] = [Color.indigo.opacity(0.65), Color.purple.opacity(0.55)]
    var maxPixelSize: Int = 640

    @StateObject private var loader = CachedThumbnailLoader()

    var body: some View {
        Color.clear
            .overlay {
                ZStack {
                    LinearGradient(
                        colors: fallbackColors,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    if let image = loader.image {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFill()
                            .allowsHitTesting(false)
                    } else {
                        Image(systemName: fallbackSymbol)
                            .font(.system(size: 24, weight: .medium))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
                .clipped()
                .contentShape(Rectangle())
                .allowsHitTesting(false)
            }
            .clipped()
            .contentShape(Rectangle())
            .allowsHitTesting(false)
            .task(id: taskID) {
                await loader.load(url: url, maxPixelSize: maxPixelSize)
            }
    }

    private var taskID: String {
        "\(url?.absoluteString ?? "nil")#\(maxPixelSize)"
    }
}
