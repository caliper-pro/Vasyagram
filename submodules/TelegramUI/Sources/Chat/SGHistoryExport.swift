import Foundation
#if canImport(SGSimpleSettings)
import SGSimpleSettings
#endif

/// A temporary export lives until the Files picker releases its owner. At most one Telegram page
/// and one attachment are processed at a time, even for a chat with years of history.
final class SGHistoryExport {
    typealias Options = SGHistoryExportOptions
    typealias Load = @MainActor (Int32, Range<Int32>) async throws -> Page
    typealias Progress = @MainActor (Int, Int) -> Void

    /// Per-export local days. Calendar boundaries also cover 23- and 25-hour days.
    struct Period {
        let calendar: Calendar
        private(set) var from: Date?
        private(set) var through: Date?

        init(calendar: Calendar = .current) {
            self.calendar = calendar
        }

        mutating func set(_ date: Date?, start: Bool) {
            let day = date.map { self.calendar.startOfDay(for: $0) }
            if start {
                self.from = day
                if let day, let through, day > through { self.through = day }
            } else {
                self.through = day
                if let day, let from, day < from { self.from = day }
            }
        }

        var timestamps: Range<Int32> {
            func seconds(_ date: Date) -> Int32 { Int32(clamping: Int64(date.timeIntervalSince1970)) }
            let lower = self.from.map(seconds) ?? 0
            let upper = self.through.flatMap { self.calendar.dateInterval(of: .day, for: $0)?.end }.map(seconds) ?? Int32.max
            return lower ..< max(lower, upper)
        }
    }

    struct Attachment {
        let kind: Options.Media
        let size: Int64?
        let mimeType: String
        let load: @MainActor () async throws -> URL?
    }

    struct Message {
        let id: Int32
        let timestamp: Int32
        let author: String
        let text: String
        let attachment: Attachment?
    }

    struct Page {
        let messages: [Message]
        let next: Int32?
    }

    enum Failure: Error { case unavailable, empty, storage }

    private struct Entry: Codable {
        let id: Int32
        let date: String
        let from: String
        let text: String
        let file: String?
    }

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("Vasyagram-" + UUID().uuidString, isDirectory: true)
    private var folder: URL { self.root.appendingPathComponent("Chat", isDirectory: true) }
    private(set) var count = 0
    private(set) var files = 0
    private(set) var skippedFiles = 0
    private(set) var output: URL?

    private init() {}

    deinit { try? FileManager.default.removeItem(at: self.root) }

    static func build(title: String, options: Options, period: Period = Period(), migratedLoad: Load? = nil, load: Load, progress: Progress) async throws -> SGHistoryExport {
        let timestamps = period.timestamps
        guard options.isValid, !timestamps.isEmpty else { throw Failure.unavailable }
        let result = SGHistoryExport()
        try FileManager.default.createDirectory(at: result.folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        let formatter = ISO8601DateFormatter()
        let encoder = JSONEncoder()
        var pageCount = 0

        // Both peers have independent positive ID spaces. Spool the old group's pages last
        // so reversing the pages places them before the supergroup, even for equal timestamps.
        func appendHistory(_ load: Load, migrated: Bool) async throws {
            var before: Int32 = 0
            while true {
                try Task.checkCancellation()
                let page = try await load(before, timestamps)
                if let next = page.next, next < 1 || (before != 0 && next >= before) { throw Failure.unavailable }
                var entries: [Entry] = []
                var previous = before
                for message in page.messages.sorted(by: { $0.id > $1.id }) {
                    try Task.checkCancellation()
                    guard message.id > 0, previous == 0 || message.id < previous,
                          message.id >= (page.next ?? 1) else { throw Failure.unavailable }
                    previous = message.id
                    guard timestamps.contains(message.timestamp) else { continue }
                    // Shift only exported identifiers, never API cursors or media references.
                    let id = migrated ? Int32.min + message.id : message.id
                    var file: String?
                    if let attachment = message.attachment, options.includes(attachment.kind) {
                        file = try await result.copy(attachment, id: id, limit: options.exportSizeLimit)
                        if file == nil { result.skippedFiles += 1 }
                    }
                    guard !message.text.isEmpty || file != nil else { continue }
                    let date = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(message.timestamp)))
                    entries.append(Entry(id: id, date: date, from: message.author, text: message.text, file: file))
                    result.count += 1
                    if file != nil { result.files += 1 }
                    if file != nil || result.count % 100 == 0 { await progress(result.count, result.files) }
                }
                if !entries.isEmpty {
                    try encoder.encode(entries).write(to: result.pageURL(pageCount), options: .completeFileProtection)
                    pageCount += 1
                }
                guard let next = page.next else { break }
                before = next
            }
        }
        try await appendHistory(load, migrated: false)
        if let migratedLoad { try await appendHistory(migratedLoad, migrated: true) }
        try Task.checkCancellation()
        guard result.count > 0 else { throw Failure.empty }
        await progress(result.count, result.files)
        try result.write(title: title, format: options.exportFormat, pageCount: pageCount)
        try Task.checkCancellation()
        return result
    }

    private func pageURL(_ index: Int) -> URL { self.root.appendingPathComponent("page-\(index)") }

    private func copy(_ attachment: Attachment, id: Int32, limit: Int) async throws -> String? {
        // Never use a sender-provided filename or extension as a path or an HTML attribute.
        let extensions = ["image/jpeg": "jpg", "image/png": "png", "image/webp": "webp", "image/gif": "gif",
                          "video/mp4": "mp4", "video/webm": "webm", "video/quicktime": "mov", "audio/mpeg": "mp3",
                          "audio/ogg": "ogg", "audio/mp4": "m4a", "application/x-tgsticker": "tgs", "application/pdf": "pdf",
                          "text/plain": "txt", "application/zip": "zip"]
        guard let size = attachment.size, size > 0, size <= Int64(limit), let source = try await attachment.load() else { return nil }
        try Task.checkCancellation()
        let values = try? source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values?.isRegularFile == true, values?.isSymbolicLink == false, values?.fileSize == Int(size) else { return nil }
        let name = "media/\(id)." + (extensions[attachment.mimeType.lowercased()] ?? "bin")
        let target = self.folder.appendingPathComponent(name)
        if self.files == 0 { try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true) }
        try FileManager.default.copyItem(at: source, to: target)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: target.path)
        guard try target.resourceValues(forKeys: [.fileSizeKey]).fileSize == Int(size) else { throw Failure.storage }
        return name
    }

    private func write(title: String, format: Options.Format, pageCount: Int) throws {
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        func open(_ url: URL) throws -> FileHandle {
            try Data().write(to: url, options: .completeFileProtection)
            return try FileHandle(forWritingTo: url)
        }
        let htmlURL = self.folder.appendingPathComponent("messages.html")
        let jsonURL = self.folder.appendingPathComponent("result.json")
        let html = format == .json ? nil : try open(htmlURL)
        let json = format == .html ? nil : try open(jsonURL)
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        try html?.write(contentsOf: Data("""
        <!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src 'self'">
        <title>\(escaped(title))</title><style>body{color-scheme:light dark;background:Canvas;color:CanvasText;font:16px/1.5 system-ui;margin:2em auto;padding:0 1em;max-width:48em;overflow-wrap:anywhere}article{border-top:1px solid #8886;padding:1em 0}time{font-size:.8em;opacity:.75}p{white-space:pre-wrap;margin:.4em 0}img{display:block;max-width:100%;max-height:32em}</style>
        <h1 dir="auto">\(escaped(title))</h1>
        """.utf8))
        try json?.write(contentsOf: Data("{\"name\":".utf8))
        try json?.write(contentsOf: encoder.encode(title))
        try json?.write(contentsOf: Data(",\"messages\":[".utf8))
        var first = true
        for index in (0 ..< pageCount).reversed() {
            try Task.checkCancellation()
            let url = self.pageURL(index)
            let entries = try decoder.decode([Entry].self, from: Data(contentsOf: url))
            var htmlPage = ""
            var jsonPage = Data()
            for entry in entries.reversed() {
                if json != nil {
                    if !first { jsonPage.append(44) }
                    jsonPage.append(try encoder.encode(entry))
                    first = false
                }
                if html != nil {
                    htmlPage += "<article id=\"m\(entry.id)\"><bdi><b>\(escaped(entry.from))</b></bdi> <time>\(entry.date)</time>"
                    if let file = entry.file {
                        let label = file.hasSuffix(".jpg") ? "<img loading=\"lazy\" src=\"\(file)\" alt=\"\(file)\">" : file
                        htmlPage += "<p><a download href=\"\(file)\">\(label)</a></p>"
                    }
                    htmlPage += "<p dir=\"auto\">\(escaped(entry.text))</p></article>\n"
                }
            }
            try html?.write(contentsOf: Data(htmlPage.utf8))
            try json?.write(contentsOf: jsonPage)
            try FileManager.default.removeItem(at: url)
        }
        try json?.write(contentsOf: Data("]}".utf8))
        try json?.close()
        try html?.close()
        try Task.checkCancellation()
        if self.files == 0 && format != .both {
            self.output = format == .html ? htmlURL : jsonURL
        } else {
            // The coordinator provides a ZIP of this directory for the duration of the callback.
            let archive = self.root.appendingPathComponent("Vasyagram-Chat.zip")
            var error: NSError?
            var copyError: Error?
            NSFileCoordinator().coordinate(readingItemAt: self.folder, options: .forUploading, error: &error) { url in
                do {
                    try FileManager.default.copyItem(at: url, to: archive)
                    try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: archive.path)
                } catch { copyError = error }
            }
            if let error { throw error }
            if let copyError { throw copyError }
            guard try archive.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw Failure.storage }
            try FileManager.default.removeItem(at: self.folder)
            self.output = archive
        }
    }
}
