import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Quick Look shows files, so an opened image is written to one. Only the last one
/// opened is kept, in the temporary folder.
enum ImageFile {
    private static let folder = URL.temporaryDirectory.appending(path: "OpenedImage", directoryHint: .isDirectory)

    static func write(_ data: Data, name: String?) throws -> URL {
        // The file's ending has to match its contents, whatever the image is called.
        let type = CGImageSourceCreateWithData(data as CFData, nil).flatMap(CGImageSourceGetType).flatMap { UTType($0 as String) } ?? .png
        let base = URL(filePath: name ?? "").deletingPathExtension().lastPathComponent
        try? FileManager.default.removeItem(at: folder)
        // A new folder each time, so the same name never shows the image before it.
        let directory = folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: name == nil || base.isEmpty || base == "/" ? String(localized: "Image") : base).appendingPathExtension(for: type)
        try data.write(to: file, options: .atomic)
        return file
    }
}
