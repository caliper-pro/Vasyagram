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
        var isOwn = false
    }

    struct Page {
        let messages: [Message]
        let next: Int32?
    }

    enum Failure: Error { case unavailable, empty, storage, takeoutDelay(Int32), takeoutTooLarge, invalidTakeout }

    private struct Entry: Codable {
        let id: Int32
        let date: String
        let from: String
        let text: String
        let file: String?
    }

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("Vasyagram-" + UUID().uuidString, isDirectory: true)
    private let folderName: String
    private var folder: URL { self.root.appendingPathComponent(self.folderName, isDirectory: true) }
    private(set) var count = 0
    private(set) var files = 0
    private(set) var skippedFiles = 0
    private(set) var output: URL?
    private(set) var accountCounts: (contacts: Int?, chats: Int?, assets: Int?, sessions: Int?, hasOtherData: Bool?)?
    private(set) var verify: (@MainActor () async throws -> Void)?

    private init(folderName: String) { self.folderName = folderName }

    deinit { try? FileManager.default.removeItem(at: self.root) }

    static func build(title: String, options: Options, period: Period = Period(), migratedLoad: Load? = nil, load: Load, progress: Progress) async throws -> SGHistoryExport {
        let timestamps = period.timestamps
        guard options.isValid, !timestamps.isEmpty else { throw Failure.unavailable }
        let result = SGHistoryExport(folderName: "Chat")
        try await result.writeChat(to: result.folder, title: title, options: options, timestamps: timestamps, onlyMine: false, migratedLoad: migratedLoad, load: load, progress: progress)
        guard result.count > 0 else { throw Failure.empty }
        if result.files == 0 && options.exportFormat != .both {
            result.output = result.folder.appendingPathComponent(options.exportFormat == .html ? "messages.html" : "result.json")
        } else {
            try result.archive()
        }
        try Task.checkCancellation()
        return result
    }

    private func writeChat(to folder: URL, title: String, options: Options, timestamps: Range<Int32>, onlyMine: Bool, migratedLoad: Load?, load: Load, progress: Progress) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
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
                    guard timestamps.contains(message.timestamp), !onlyMine || message.isOwn else { continue }
                    // Shift only exported identifiers, never API cursors or media references.
                    let id = migrated ? Int32.min + message.id : message.id
                    var file: String?
                    if let attachment = message.attachment, options.includes(attachment.kind) {
                        file = try await self.copy(attachment, to: folder, directory: "media", id: Int64(id), limit: options.exportSizeLimit)
                        if file == nil { self.skippedFiles += 1 }
                    }
                    guard !message.text.isEmpty || file != nil else { continue }
                    let date = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(message.timestamp)))
                    entries.append(Entry(id: id, date: date, from: message.author, text: message.text, file: file))
                    self.count += 1
                    if file != nil { self.files += 1 }
                    if file != nil || self.count % 100 == 0 { await progress(self.count, self.files) }
                }
                if !entries.isEmpty {
                    try encoder.encode(entries).write(to: self.pageURL(pageCount), options: .completeFileProtection)
                    pageCount += 1
                }
                guard let next = page.next else { break }
                before = next
            }
        }
        try await appendHistory(load, migrated: false)
        if let migratedLoad { try await appendHistory(migratedLoad, migrated: true) }
        try Task.checkCancellation()
        guard pageCount > 0 else {
            try FileManager.default.removeItem(at: folder)
            return
        }
        await progress(self.count, self.files)
        try self.write(to: folder, title: title, format: options.exportFormat, pageCount: pageCount)
        try Task.checkCancellation()
    }

    private func pageURL(_ index: Int) -> URL { self.root.appendingPathComponent("page-\(index)") }

    private func copy(_ attachment: Attachment, to folder: URL, directory: String, id: Int64, limit: Int) async throws -> String? {
        // Never use a sender-provided filename or extension as a path or an HTML attribute.
        let extensions = ["image/jpeg": "jpg", "image/png": "png", "image/webp": "webp", "image/gif": "gif",
                          "video/mp4": "mp4", "video/webm": "webm", "video/quicktime": "mov", "audio/mpeg": "mp3",
                          "audio/ogg": "ogg", "audio/mp4": "m4a", "audio/x-m4a": "m4a", "audio/flac": "flac", "audio/wav": "wav",
                          "application/x-tgsticker": "tgs", "application/pdf": "pdf",
                          "text/plain": "txt", "application/zip": "zip"]
        guard let size = attachment.size, size > 0, size <= Int64(limit), let source = try await attachment.load() else { return nil }
        try Task.checkCancellation()
        let values = try? source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values?.isRegularFile == true, values?.isSymbolicLink == false, values?.fileSize == Int(size) else { return nil }
        let name = "\(directory)/\(id)." + (extensions[attachment.mimeType.lowercased()] ?? "bin")
        let target = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        try FileManager.default.copyItem(at: source, to: target)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: target.path)
        guard try target.resourceValues(forKeys: [.fileSizeKey]).fileSize == Int(size) else { throw Failure.storage }
        return name
    }

    private func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    private func write(to folder: URL, title: String, format: Options.Format, pageCount: Int) throws {
        func open(_ url: URL) throws -> FileHandle {
            try Data().write(to: url, options: .completeFileProtection)
            return try FileHandle(forWritingTo: url)
        }
        let htmlURL = folder.appendingPathComponent("messages.html")
        let jsonURL = folder.appendingPathComponent("result.json")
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
    }

    private func archive() throws {
        try Task.checkCancellation()
        // The coordinator provides a ZIP of this directory for the duration of the callback.
        let archive = self.root.appendingPathComponent("Vasyagram-\(self.folderName).zip")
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

extension SGHistoryExport {
    struct Person: Encodable {
        let id: Int64
        let firstName: String?
        let lastName: String?
        let username: String?
        let phone: String?
        let about: String?
    }

    struct Dialog {
        let id: Int64
        let name: String
        let category: Options.Category
        /// A protected chat is skipped before reading. Losing access mid-export is an error.
        let prepare: @MainActor (_ onlyMine: Bool) async throws -> (load: Load, migrated: Load?)?
    }

    struct Asset {
        let id: Int64
        let timestamp: Int32
        let attachment: Attachment
        var text: String? = nil
        var expires: Int32? = nil
        var pinned: Bool? = nil
    }

    typealias AssetLoad = @MainActor (Options.Category, Int64) async throws -> (items: [Asset], next: Int64?)

    struct Session: Encodable {
        let created: Date
        let lastActive: Date
        let lastIp: String
        let lastRegion: String
        let platform: String
        var lastCountry: String? = nil
        var applicationName: String? = nil
        var applicationVersion: String? = nil
        var deviceModel: String? = nil
        var systemVersion: String? = nil
        var domainName: String? = nil
        var botUsername: String? = nil
        var browser: String? = nil
    }

    typealias Sessions = (devices: [Session], websites: [Session])

    struct Takeout {
        let part: @MainActor (_ offset: Int64, _ limit: Int32) async throws -> Data
        let finish: @MainActor () async throws -> Void
        let cancel: () -> Void

        /// Telegram returns one JSON document, independent of chat attachment preferences.
        /// Bound the memory used by the parser and stop on the first short chunk, including EOF.
        static let maxBytes = 16 * 1024 * 1024

        func read() async throws -> Data {
            let limit = 128 * 1024
            var data = Data()
            while true {
                try Task.checkCancellation()
                let chunk = try await self.part(Int64(data.count), Int32(limit))
                try Task.checkCancellation()
                guard chunk.count <= limit else { throw Failure.invalidTakeout }
                guard data.count + chunk.count <= Self.maxBytes else { throw Failure.takeoutTooLarge }
                data.append(chunk)
                if chunk.count < limit { break }
            }
            if data.isEmpty { return data }
            guard let value = try? JSONSerialization.jsonObject(with: data), value is [String: Any] || value is [Any],
                  let json = try? JSONSerialization.data(withJSONObject: value) else { throw Failure.invalidTakeout }
            return json
        }
    }

    struct AccountSource {
        let profile: @MainActor () async throws -> Person
        let contacts: @MainActor () async throws -> [Person]
        let dialogs: @MainActor () async throws -> [Dialog]
        let verify: @MainActor () async throws -> Void
        var assets: AssetLoad = { _, _ in throw Failure.unavailable }
        var sessions: @MainActor () async throws -> Sessions = { throw Failure.unavailable }
        var takeout: @MainActor () async throws -> Takeout = { throw Failure.unavailable }
    }

    private struct Index: Encodable {
        struct AssetEntry: Encodable {
            let id: Int64
            let date: String
            let text: String?
            let expires: String?
            let pinned: Bool?
            let file: String?
            let skipReason: String?
        }

        struct Chat: Encodable {
            let name: String
            let category: Int
            let onlyMyMessages: Bool
            let messages: Int
            let folder: String
        }

        var personalInformation: Person?
        var contacts: [Person]?
        var profilePictures: [AssetEntry]?
        var stories: [AssetEntry]?
        var profileMusic: [AssetEntry]?
        var sessions: [Session]?
        var webSessions: [Session]?
        var chats: [Chat]?
    }

    private func writeAssets(_ category: Options.Category, options: Options, load: AssetLoad, progress: Progress) async throws -> [Index.AssetEntry]? {
        guard options.includes(category) else { return nil }
        let directory: String
        switch category {
        case .profilePictures: directory = "profile_pictures"
        case .stories: directory = "stories"
        case .profileMusic: directory = "profile_music"
        default: throw Failure.unavailable
        }
        let formatter = ISO8601DateFormatter()
        func date(_ timestamp: Int32) -> String { formatter.string(from: Date(timeIntervalSince1970: TimeInterval(timestamp))) }
        var entries: [Index.AssetEntry] = []
        var seen = Set<Int64>()
        var photoCursors = Set<Int64>()
        var cursor: Int64 = 0
        while true {
            try Task.checkCancellation()
            let page = try await load(category, cursor)
            if let next = page.next {
                // Photo IDs are opaque, story IDs descend, music offsets increase.
                switch category {
                case .profilePictures:
                    guard next != 0, photoCursors.insert(next).inserted else { throw Failure.unavailable }
                case .stories:
                    guard next > 0, cursor == 0 || next < cursor else { throw Failure.unavailable }
                case .profileMusic:
                    guard next > cursor else { throw Failure.unavailable }
                default: throw Failure.unavailable
                }
            }
            for item in page.items {
                try Task.checkCancellation()
                guard seen.insert(item.id).inserted else { continue }
                var file: String?
                var reason: String?
                if category == .profileMusic && !options.includes(.file) {
                    reason = "not_selected"
                } else {
                    file = try await self.copy(item.attachment, to: self.folder, directory: directory, id: item.id, limit: options.exportSizeLimit)
                    if file != nil {
                        self.files += 1
                    } else {
                        self.skippedFiles += 1
                        reason = (item.attachment.size ?? 0) > Int64(options.exportSizeLimit) ? "size_limit" : "unavailable"
                    }
                }
                entries.append(.init(id: item.id, date: date(item.timestamp), text: item.text, expires: item.expires.map(date), pinned: item.pinned, file: file, skipReason: reason))
                if file != nil || entries.count % 100 == 0 { await progress(self.count, self.files) }
            }
            guard let next = page.next else { break }
            cursor = next
        }
        return entries
    }

    static func buildAccount(options: Options, source: AccountSource, russian: Bool, progress: Progress) async throws -> SGHistoryExport {
        guard options.isValid, options.exportTypes != 0 else { throw Failure.unavailable }
        try Task.checkCancellation()
        let result = SGHistoryExport(folderName: "Account")
        try FileManager.default.createDirectory(at: result.folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        var index = Index()
        // Start before any expensive downloads, so the server's waiting period is shown immediately.
        let takeout = options.includes(.otherData) ? try await source.takeout() : nil
        var finished = false
        defer { if !finished { takeout?.cancel() } }
        let otherData = try await takeout?.read()
        try Task.checkCancellation()
        if options.includes(.sessions) {
            let sessions = try await source.sessions()
            index.sessions = sessions.devices
            index.webSessions = sessions.websites
        }
        try Task.checkCancellation()
        if options.includes(.profile) { index.personalInformation = try await source.profile() }
        try Task.checkCancellation()
        if options.includes(.contacts) { index.contacts = try await source.contacts() }
        index.profilePictures = try await result.writeAssets(.profilePictures, options: options, load: source.assets, progress: progress)
        index.stories = try await result.writeAssets(.stories, options: options, load: source.assets, progress: progress)
        index.profileMusic = try await result.writeAssets(.profileMusic, options: options, load: source.assets, progress: progress)
        try Task.checkCancellation()
        if options.hasChats {
            var seen = Set<Int64>()
            var chats: [Index.Chat] = []
            for dialog in try await source.dialogs() {
                try Task.checkCancellation()
                guard dialog.category.isChat, options.includes(dialog.category), seen.insert(dialog.id).inserted else { continue }
                let onlyMine = options.requiresOwnAuthor(in: dialog.category)
                guard let history = try await dialog.prepare(onlyMine) else { continue }
                let path = "chats/chat_\(chats.count + 1)"
                let start = result.count
                try await result.writeChat(to: result.folder.appendingPathComponent(path, isDirectory: true), title: dialog.name, options: options, timestamps: 0 ..< Int32.max, onlyMine: onlyMine, migratedLoad: history.migrated, load: history.load, progress: progress)
                guard result.count > start else { continue }
                chats.append(.init(name: dialog.name, category: dialog.category.rawValue, onlyMyMessages: onlyMine, messages: result.count - start, folder: path))
            }
            index.chats = chats
        }
        let assets = [index.profilePictures, index.stories, index.profileMusic].compactMap { $0?.count }
        guard index.personalInformation != nil || index.contacts != nil || !assets.isEmpty || result.count > 0 || index.sessions != nil || otherData != nil else { throw Failure.empty }
        let sessionCount = index.sessions.map { $0.count + (index.webSessions?.count ?? 0) }
        result.accountCounts = (index.contacts?.count, index.chats?.count, assets.isEmpty ? nil : assets.reduce(0, +), sessionCount, otherData.map { !$0.isEmpty })
        result.verify = source.verify
        try Task.checkCancellation()
        try result.writeIndex(index, otherData: otherData, format: options.exportFormat, russian: russian)
        try result.archive()
        try Task.checkCancellation()
        try await source.verify()
        try Task.checkCancellation()
        try await takeout?.finish()
        finished = true
        try Task.checkCancellation()
        return result
    }

    private func writeIndex(_ index: Index, otherData: Data?, format: Options.Format, russian: Bool) throws {
        if format != .html {
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            encoder.dateEncodingStrategy = .iso8601
            var json = try encoder.encode(index)
            if let otherData {
                // Append the validated JSON verbatim. Telegram's keys must not be snake-cased.
                guard json.last == 125 else { throw Failure.storage }
                json.removeLast()
                if json.count > 1 { json.append(44) }
                json.append(contentsOf: "\"other_data\":".utf8)
                json.append(otherData.isEmpty ? Data("{}".utf8) : otherData)
                json.append(125)
            }
            try json.write(to: self.folder.appendingPathComponent("result.json"), options: .completeFileProtection)
        }
        guard format != .json else { return }
        func person(_ item: Person) -> String {
            let name = [item.firstName, item.lastName].compactMap { $0 }.joined(separator: " ")
            let fields = [name, item.username.map { "@" + $0 }, item.phone, String(item.id), item.about].compactMap { $0 }.filter { !$0.isEmpty }
            return "<p dir=\"auto\">" + fields.map { escaped($0) }.joined(separator: " · ") + "</p>\n"
        }
        var html = """
        <!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <title>Vasyagram</title><style>body{color-scheme:light dark;font:16px/1.5 system-ui;margin:2em auto;padding:0 1em;max-width:48em;overflow-wrap:anywhere}p{white-space:pre-wrap}</style>
        """
        if let profile = index.personalInformation {
            html += "<h1>\(russian ? "Профиль" : "Profile")</h1>" + person(profile)
        }
        if let contacts = index.contacts {
            html += "<h1>\(russian ? "Контакты" : "Contacts") (\(contacts.count))</h1>"
            for contact in contacts { html += person(contact) }
        }
        let dates = ISO8601DateFormatter()
        for (title, entries) in [(russian ? "Устройства" : "Devices", index.sessions), (russian ? "Сайты" : "Websites", index.webSessions)] {
            guard let entries else { continue }
            html += "<h1>\(title) (\(entries.count))</h1>"
            for item in entries {
                let fields: [String?] = [item.deviceModel, item.platform, item.systemVersion, item.applicationName, item.applicationVersion,
                                         item.domainName, item.botUsername.map { "@" + $0 }, item.browser, item.lastIp, item.lastCountry, item.lastRegion]
                let details = fields.compactMap { $0 }.filter { !$0.isEmpty }.map { "<bdi>\(escaped($0))</bdi>" }
                html += "<p>" + details.joined(separator: " · ")
                html += (russian ? "<br>Вход " : "<br>Created ") + dates.string(from: item.created)
                html += (russian ? "<br>Последняя активность " : "<br>Last active ") + dates.string(from: item.lastActive) + "</p>\n"
            }
        }
        if let otherData {
            html += russian ? "<h1>Прочие данные</h1>" : "<h1>Other data</h1>"
            if otherData.isEmpty {
                html += russian ? "<p>Нет данных</p>" : "<p>No data</p>"
            } else {
                let path = "lists/other_data.json"
                let target = self.folder.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
                try otherData.write(to: target, options: .completeFileProtection)
                html += "<p><a download href=\"\(path)\">\(path)</a></p>"
            }
        }
        for (title, entries) in [(russian ? "Фото профиля" : "Profile photos", index.profilePictures),
                                 (russian ? "Мои истории" : "My stories", index.stories),
                                 (russian ? "Музыка профиля" : "Profile music", index.profileMusic)] {
            guard let entries else { continue }
            html += "<h1>\(title) (\(entries.count))</h1>"
            for entry in entries {
                try Task.checkCancellation()
                html += "<p><time>\(entry.date)</time>"
                if entry.pinned == true { html += russian ? " · Закреплено" : " · Pinned" }
                if let expires = entry.expires { html += (russian ? " · Доступно до " : " · Expires ") + expires }
                if let text = entry.text, !text.isEmpty { html += "<br><bdi>\(escaped(text))</bdi>" }
                if let file = entry.file {
                    html += "<br><a download href=\"\(file)\">\(file)</a>"
                } else if entry.skipReason == "size_limit" {
                    html += russian ? "<br>Превышен лимит размера" : "<br>File exceeds size limit"
                } else if entry.skipReason == "not_selected" {
                    html += russian ? "<br>Сохранение файлов выключено" : "<br>File downloads disabled"
                } else {
                    html += russian ? "<br>Файл недоступен" : "<br>File unavailable"
                }
                html += "</p>\n"
            }
        }
        if let chats = index.chats {
            html += "<h1>\(russian ? "Чаты" : "Chats") (\(chats.count))</h1>"
            for chat in chats {
                let scope = chat.onlyMyMessages ? (russian ? " · только мои сообщения" : " · only my messages") : ""
                html += "<p><a href=\"\(chat.folder)/messages.html\"><bdi>\(escaped(chat.name))</bdi></a> (\(chat.messages))\(scope)</p>\n"
            }
        }
        try Data(html.utf8).write(to: self.folder.appendingPathComponent("index.html"), options: .completeFileProtection)
    }
}
