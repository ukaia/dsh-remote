import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Quick Look shows files, so the original of each loaded image is written to one in the temporary folder.
/// Nothing but a small picture then has to stay in memory.
enum ImageFile {
    /// Emptied once each time the app runs.
    private static let folder: URL = {
        let folder = URL.temporaryDirectory.appending(path: "OpenedImage", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: folder)
        return folder
    }()

    @concurrent static func write(_ data: Data, name: String?) async throws -> URL {
        // The file's ending has to match its contents, whatever the image is called.
        let type = CGImageSourceCreateWithData(data as CFData, nil).flatMap(CGImageSourceGetType).flatMap { UTType($0 as String) } ?? .png
        let base = URL(filePath: name ?? "").deletingPathExtension().lastPathComponent
        // A new folder each time, so two images of the same name are two files.
        let directory = folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: name == nil || base.isEmpty || base == "/" ? String(localized: "Image") : base).appendingPathExtension(for: type)
        try data.write(to: file, options: .atomic)
        return file
    }

    /// Small enough for a chat, where the longer side is at most 320 points.
    @concurrent static func picture(at file: URL) async -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: 960,
        ]
        return CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }.map { UIImage(cgImage: $0) }
    }
}
