import Foundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

final class PhotoStorageService: @unchecked Sendable {
    let directory: URL
    let cacheDirectory: URL
    private let cache = NSCache<NSString, CGImage>()

    init(dataDirectory: URL, cacheDirectory: URL? = nil) {
        directory = dataDirectory.appendingPathComponent("Photos", isDirectory: true)
        self.cacheDirectory = cacheDirectory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WetShaveJournal/PhotoThumbnails", isDirectory: true)
        cache.totalCostLimit = 32 * 1024 * 1024
    }

    static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    func originalURL(hash: String) throws -> URL {
        guard hash.utf8.count == 64, hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        return directory.appendingPathComponent(hash + ".jpg")
    }

    func verifiedBytes(hash: String) throws -> Data {
        let bytes = try Data(contentsOf: originalURL(hash: hash))
        guard !bytes.isEmpty, Self.digest(bytes) == hash else { throw CocoaError(.fileReadCorruptFile) }
        return bytes
    }

    func verifyPhoto(hash: String) -> Bool { (try? verifiedBytes(hash: hash)) != nil }

    func importPhoto(from url: URL) throws -> String {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw CocoaError(.fileReadCorruptFile) }
        let image = try Self.decode(source, limit: 2048)
        let bytes = try Self.jpeg(image)
        let hash = Self.digest(bytes)
        if !verifyPhoto(hash: hash) {
            try storeVerified(bytes, hash: hash)
        }
        return hash
    }

    func storeVerified(_ data: Data, hash: String) throws {
        let target = try originalURL(hash: hash)
        guard !data.isEmpty, Self.digest(data) == hash else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: target, options: .atomic)
    }

    func thumbnail(hash: String, pixels: Int) async throws -> CGImage {
        try await Task.detached(priority: .utility) { [self] in
            let url = try originalURL(hash: hash)
            let px = min(2048, max(1, pixels))
            let key = "\(hash)_\(px)"
            if let image = cache.object(forKey: key as NSString) { return image }
            let disk = cacheDirectory.appendingPathComponent(key + ".jpg")
            let image: CGImage
            if let cached = CGImageSourceCreateWithURL(disk as CFURL, nil),
               let decoded = try? Self.decode(cached, limit: px) {
                image = decoded
            } else {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw CocoaError(.fileNoSuchFile) }
                image = try Self.decode(source, limit: px)
                try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
                try Self.jpeg(image).write(to: disk, options: .atomic)
            }
            cache.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height)
            return image
        }.value
    }

    private static func decode(_ source: CGImageSource, limit: Int) throws -> CGImage {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: min(limit, max(w, h))
              ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
        return image
    }

    private static func jpeg(_ image: CGImage) throws -> Data {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(rect)
        ctx.draw(image, in: rect)
        let out = NSMutableData()
        guard let converted = ctx.makeImage(),
              let dst = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(dst, converted, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { throw CocoaError(.fileWriteUnknown) }
        return out as Data
    }
}
