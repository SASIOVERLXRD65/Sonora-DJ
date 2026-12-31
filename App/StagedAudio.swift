// Sonora DJ derivative, modified 2026-12-31. GPL-3.0.
import Foundation

enum StagedAudio {
    static func copy(_ source: URL) throws -> URL {
        guard source.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(source.pathExtension)
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        try Data().write(to: target, options: .withoutOverwriting)
        do {
            let output = try FileHandle(forWritingTo: target)
            defer { try? output.close() }
            var size = 0
            while true {
                try Task.checkCancellation()
                guard let data = try input.read(upToCount: 262144), !data.isEmpty else { break }
                size += data.count
                guard size <= 268435456 else { throw CocoaError(.fileReadTooLarge) }
                try output.write(contentsOf: data)
            }
            guard size > 0 else { throw CocoaError(.fileReadCorruptFile) }
            return target
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }
}
