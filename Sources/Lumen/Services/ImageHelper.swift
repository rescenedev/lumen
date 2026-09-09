import AppKit
import ImageIO
import UniformTypeIdentifiers

struct ImageHelperReply: Codable {
    var originalWidth: Int
    var originalHeight: Int
    var error: String?
}

enum ImageHelper {
    static let executableName = "lumen-image-bg"
    static func executableURL() -> URL? {
        let roots = [Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS"),
                     Bundle.main.bundleURL.deletingLastPathComponent(),
                     URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()]
        return roots.map { $0.appendingPathComponent(executableName) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static func decode(source: URL, destination: URL, maxPixel: Int) -> ImageHelperReply {
        iCloudDownloader.ensureLocal(source)
        guard let input = CGImageSourceCreateWithURL(source as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(input, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 100_000, height <= 100_000 else {
            return .init(originalWidth: 0, originalHeight: 0, error: "The file is unavailable, damaged, or unsupported.")
        }
        // A requested 1:1 decode must respect the original dimensions, but cannot
        // allocate unbounded memory for a malicious or extremely large source.
        if maxPixel == 0 && Int64(width) * Int64(height) > 80_000_000 {
            return .init(originalWidth: width, originalHeight: height, error: "Actual Pixels is limited to 80 megapixels. Use Fit for this photo.")
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel == 0 ? max(width, height) : maxPixel
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(input, 0, options as CFDictionary),
              let output = CGImageDestinationCreateWithURL(destination as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            return .init(originalWidth: width, originalHeight: height, error: "The image decoder could not read this photo.")
        }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else {
            return .init(originalWidth: width, originalHeight: height, error: "The preview could not be written. Check local disk space.")
        }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return .init(originalWidth: (5...8).contains(orientation) ? height : width,
                     originalHeight: (5...8).contains(orientation) ? width : height)
    }
}

public func runImageHelper() {
    let args = CommandLine.arguments
    if args.count == 3, args[1] == "--metadata" {
        let meta = MetadataReader.read(url: URL(fileURLWithPath: args[2]))
        if let data = try? JSONEncoder().encode(meta) { FileHandle.standardOutput.write(data) }
        return
    }
    guard args.count == 4, let limit = Int(args[3]), limit == 0 || (1...8192).contains(limit) else { exit(2) }
    let result = ImageHelper.decode(source: URL(fileURLWithPath: args[1]),
                                    destination: URL(fileURLWithPath: args[2]), maxPixel: limit)
    guard let data = try? JSONEncoder().encode(result) else { exit(3) }
    FileHandle.standardOutput.write(data)
}
