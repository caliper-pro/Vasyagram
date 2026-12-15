import Foundation
import UIKit
import AVFoundation
import Camera
import ImageIO
@testable import LocalAudioTranscription
import SGSimpleSettings
import SwiftSignalKit

private final class AttributionTestTable: UITableViewController {
    override func numberOfSections(in tableView: UITableView) -> Int { 2 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 1 }
    override func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        UITableView.automaticDimension
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        SGExteraAttributionCell(russian: indexPath.section == 0)
    }
}

/// Standalone simulator host for the production renderer and preview. All inputs are synthetic.
@main final class MessageImageExportTests: UIResponder, UIApplicationDelegate, SGSimulatorSceneHost {
    var window: UIWindow?
    private let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private let options = SGMessageImageOptions(watermark: true, source: true, authors: true, time: true)
    private var checks = 0
    private var failures: [String] = []

    private func check(_ condition: Bool, _ description: String) {
        self.checks += 1
        if !condition { self.failures.append(description) }
    }

    private func fixtures() throws -> [SGExportMessage] {
        let url = self.documents.appendingPathComponent("fixture.png")
        let data = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 96)).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 300, height: 96))
            UIColor.systemYellow.setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 220, y: 12, width: 52, height: 52))
            UIColor.systemIndigo.setFill()
            context.fill(CGRect(x: 0, y: 68, width: 300, height: 28))
        }
        try data.write(to: url)
        return [
            SGExportMessage(text: "Встретимся у моря?", photo: nil, outgoing: false, channel: nil, author: "Аня", time: "17:04"),
            SGExportMessage(text: "Да, к закату 🌅", photo: nil, outgoing: true, channel: nil, author: "Миша", time: "17:05"),
            SGExportMessage(text: "Прогноз на вечер · +21 °C", photo: url, outgoing: false, channel: "Погода", author: nil, time: "17:06")
        ]
    }

    private func testPages(_ messages: [SGExportMessage]) throws {
        func render(_ selection: [SGExportMessage], cancel: Bool = false) throws -> SGMessageImageExport {
            try SGMessageImageExport.render(messages: selection, options: self.options, dark: false, cancelled: { cancel })
        }
        let missing = SGExportMessage(text: "caption", photo: self.documents.appendingPathComponent("missing.png"), outgoing: false, channel: nil, author: nil, time: "17:04")
        self.check((try? render([])) == nil, "Empty selection")
        self.check((try? render(Array(repeating: messages[0], count: 101))) == nil, "Selection limit")
        self.check((try? render(messages + [missing])) == nil, "Missing photo discarded only part of the selection")
        self.check((try? render(messages, cancel: true)) == nil, "Cancellation")
        let long = SGExportMessage(text: String(repeating: "Город 👩🏽‍🚀 e\u{301} 窗 🌊\n", count: 220), photo: nil, outgoing: false, channel: nil, author: nil, time: "18:00")
        var pages: SGMessageImageExport? = try render([long] + Array(repeating: messages[1], count: 99))
        let files = pages!.pages.map(\.url)
        self.check(files.count > 2, "Long text and 100 messages must paginate")
        for (i, file) in files.enumerated() {
            let image = UIImage(contentsOfFile: file.path)?.cgImage
            self.check(image?.width == 780 && (1 ... 4096).contains(image?.height ?? 0), "Invalid PNG dimensions on page \(i)")
            self.check(file.lastPathComponent == String(format: "Vasyagram-%03d.png", i + 1), "Unordered pages")
        }
        pages = nil
        self.check(files.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) }, "Temporary pages survived document release")
    }

    private func pause(_ milliseconds: UInt64) async {
        try? await Task.sleep(nanoseconds: milliseconds * 1_000_000)
    }

    // A busy simulator can spend more than a second coordinating even a small ZIP.
    // Do not send another action while the bar button is still bound to cancellation.
    private func waitForExport(_ button: UIBarButtonItem, dark: Bool) async {
        let deadline = ProcessInfo.processInfo.systemUptime + 6
        while button.title == (dark ? "Stop" : "Стоп"), ProcessInfo.processInfo.systemUptime < deadline {
            await self.pause(40)
        }
        await self.pause(350)
    }

    private func testDrawerButtons(host: UIViewController) async {
        let panel = UIView(frame: CGRect(x: 0, y: host.view.safeAreaInsets.top, width: 262, height: 144))
        panel.backgroundColor = .systemBackground
        host.view.addSubview(panel)
        defer { panel.removeFromSuperview() }
        let tab = DrawerFactory.menuButton(title: "Настройки", image: UIImage(systemName: "gear"),
                                           insets: NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
        tab.frame = CGRect(x: 12, y: 16, width: 238, height: 52)
        let account = DrawerFactory.menuButton(title: "Александр Александрович Александров", image: UIImage(systemName: "person.crop.circle"))
        account.frame = CGRect(x: 24, y: 84, width: 214, height: 48)
        panel.addSubview(tab)
        panel.addSubview(account)
        for style in [UIUserInterfaceStyle.light, .dark] {
            panel.overrideUserInterfaceStyle = style
            await pause(750)
            for button in [tab, account] {
                guard let image = button.imageView, let title = button.titleLabel else {
                    check(false, "Drawer button missing image or title")
                    continue
                }
                let icon = image.convert(image.bounds, to: button)
                let text = title.convert(title.bounds, to: button)
                check(!icon.isEmpty && !text.isEmpty && button.bounds.contains(icon) && button.bounds.contains(text), "Drawer content outside button")
                let gap = button.effectiveUserInterfaceLayoutDirection == .rightToLeft ? icon.minX - text.maxX : text.minX - icon.maxX
                check(button.configuration?.imagePadding == 12 && gap >= 11, "Drawer title spacing: \(gap) pt")
            }
        }
    }

    private func testAttribution(host: UIViewController) async {
        for dark in [true, false] {
            let screen = AttributionTestTable(style: .insetGrouped)
            screen.tableView.rowHeight = UITableView.automaticDimension
            screen.tableView.estimatedRowHeight = dark ? 48 : 60
            screen.overrideUserInterfaceStyle = dark ? .dark : .light
            screen.modalPresentationStyle = .formSheet
            host.present(screen, animated: false)
            await pause(750)
            for index in 0 ... 1 {
                guard let cell = screen.tableView.cellForRow(at: IndexPath(row: 0, section: index)) as? SGExteraAttributionCell else {
                    check(false, "Missing attribution row")
                    continue
                }
                for label in [cell.heading, cell.source] {
                    let frame = label.convert(label.bounds, to: cell.contentView)
                    let needed = label.sizeThatFits(CGSize(width: frame.width, height: .greatestFiniteMagnitude))
                    check(frame.width > 0 && frame.height + 1 >= needed.height && cell.contentView.bounds.contains(frame), "Clipped attribution in section \(index), dark=\(dark)")
                }
            }
            screen.dismiss(animated: false)
            await pause(250)
        }
    }

    private func testPreview(_ messages: [SGExportMessage], dark: Bool, host: UIViewController) async throws {
        let theme = dark ? "dark" : "light"
        let document = try SGMessageImageExport.render(messages: messages, options: self.options, dark: dark)
        self.check(document.pages.count == 1, "Unexpected page count in \(theme) preview")
        let png = self.documents.appendingPathComponent("export-\(theme).png")
        try Data(contentsOf: document.pages[0].url).write(to: png, options: .atomic)
        var saved = self.options
        var validations = 0
        let preview = SGMessageImagePreview(messages: messages, options: self.options, russian: !dark, dark: dark, saveOptions: { saved = $0 }, validate: { completion in
            validations += 1
            completion(false)
        })
        let navigation = UINavigationController(rootViewController: preview)
        navigation.overrideUserInterfaceStyle = dark ? .dark : .light
        host.present(navigation, animated: true)
        await self.pause(1100)
        guard let share = preview.navigationItem.rightBarButtonItem, let action = share.action else {
            self.failures.append("Missing share button")
            return
        }
        let table = preview.tableView!
        self.check(table.numberOfRows(inSection: 1) == 1 && share.isEnabled, "\(theme) preview not ready")
        guard let toggle = table.cellForRow(at: IndexPath(row: 1, section: 0))?.accessoryView as? UISwitch else {
            self.failures.append("Missing author switch")
            return
        }
        toggle.setOn(false, animated: true)
        toggle.sendActions(for: .valueChanged)
        self.check(!saved.authors && saved.source && !share.isEnabled, "Author change or pending share state")
        self.check(preview.tableView(table, numberOfRowsInSection: 1) == 0, "Previous names remain in preview data")
        await self.pause(750)
        self.check(share.isEnabled && table.numberOfRows(inSection: 1) == 1, "Replacement page not ready")
        UIApplication.shared.sendAction(action, to: share.target, from: share, for: nil)
        await self.pause(650)
        self.check(validations == 1 && !share.isEnabled && table.numberOfRows(inSection: 1) == 0 && preview.presentedViewController == nil, "Invalidated preview still shareable")
        host.dismiss(animated: true)
        await self.pause(850)
    }

    private func testMenuBar(host: UIViewController) async {
        let ids: [AnyHashable?] = ["sg.message.copyPhoto", "sg.message.copy", "sg.message.edit", "sg.message.reply", "sg.message.copyLink", "sg.message.forward", nil, "sg.message.delete"]
        self.check(SGMessageMenuBar.groupedIndices(Array(ids.prefix(5))).isEmpty, "Short menu should stay flat")
        self.check(SGMessageMenuBar.groupedIndices(ids) == [3, 7, 1, 2], "Wrong action priority or duplicate copy")
        self.check(SGMessageMenuBar.groupedIndices([nil, "sg.message.copyPhoto", nil, "sg.message.forward", nil, nil]) == [1, 3], "Photo fallback")
        let titles = ["Reply", "Delete", "Copy", "Edit"]
        var pressed: [Int] = []
        let bar = SGMessageMenuBar(titles: titles, perform: { pressed.append($0) })
        bar.frame = CGRect(x: 8, y: 10, width: 204, height: 48)
        let panel = UIView(frame: CGRect(x: 0, y: 0, width: 220, height: 68))
        panel.center = host.view.center
        panel.layer.cornerRadius = 22
        panel.backgroundColor = .systemBackground
        panel.addSubview(bar)
        host.view.addSubview(panel)
        for dark in [false, true] {
            panel.overrideUserInterfaceStyle = dark ? .dark : .light
            bar.updateIcons(titles.map { UIImage(named: $0)?.withTintColor($0 == "Delete" ? .systemRed : (dark ? .white : .black)) })
            await self.pause(600)
            for (index, title) in titles.enumerated() {
                let button = bar.arrangedSubviews[index] as! UIButton
                self.check(button.accessibilityLabel == title && button.currentImage != nil, "Missing label or icon for \(title)")
                self.check(button.bounds.width >= 44 && button.bounds.height >= 44 && bar.hitTest(button.center, with: nil) === button, "Invalid hit target for \(title)")
                button.sendActions(for: .touchUpInside)
            }
        }
        self.check(pressed == [0, 1, 2, 3, 0, 1, 2, 3], "Menu actions were lost or fired twice")
        panel.removeFromSuperview()
        await self.pause(350)
    }

    private func testGeneration(host: UIViewController, dark: Bool) async {
        let message = dark ? "See you at the pier at six." : "Встречаемся у пирса в шесть."
        let result = dark ? "Pier, 6 pm." : "У пирса в 18:00."
        var granted = true
        var inserted: [String] = []
        let screen = SGMessageGenerationController(message: message, russian: !dark, generate: { role, prompt, source in
            guard prompt.isEmpty, source == message else { return "Unexpected input" }
            if role == .reply {
                // Simulate a request whose underlying service finishes even after cancellation.
                await withCheckedContinuation { continuation in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { continuation.resume() }
                }
                return "Stale reply"
            }
            try await Task.sleep(nanoseconds: 200_000_000)
            return role == .summary ? result : "Unexpected role"
        }, valid: { granted }, insert: { inserted.append($0); return true })
        let navigation = UINavigationController(rootViewController: screen)
        navigation.overrideUserInterfaceStyle = dark ? .dark : .light
        host.present(navigation, animated: true)
        await self.pause(900)
        guard let button = screen.navigationItem.rightBarButtonItem, let action = button.action else {
            self.failures.append("Missing Insert button")
            host.dismiss(animated: false)
            return
        }
        self.check(!button.isEnabled && screen.tableView.numberOfSections == 2, "Generation should require an explicit selection")
        screen.tableView(screen.tableView, didSelectRowAt: IndexPath(row: 0, section: 1))
        await self.pause(140)
        screen.tableView(screen.tableView, didSelectRowAt: IndexPath(row: 1, section: 1))
        self.check(!button.isEnabled && inserted.isEmpty, "Pending response can be inserted")
        await self.pause(800)
        self.check(button.isEnabled && inserted.isEmpty, "Response was inserted without a tap or failed to appear")
        granted = !dark
        UIApplication.shared.sendAction(action, to: button.target, from: button, for: nil)
        await self.pause(800)
        if dark {
            self.check(inserted.isEmpty && !button.isEnabled && screen.tableView.numberOfSections == 1, "Changed message allowed stale insertion")
            host.dismiss(animated: true)
            await self.pause(800)
        } else {
            self.check(inserted == [result] && host.presentedViewController == nil, "Latest generation was not inserted exactly once")
        }
    }

    private func testHistoryFiles() async throws {
        let photo = self.documents.appendingPathComponent("history-photo.jpg")
        let image = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).jpegData(withCompressionQuality: 0.8) { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }
        try image.write(to: photo)
        defer { try? FileManager.default.removeItem(at: photo) }
        var options = SGHistoryExportOptions()
        self.check(options.exportFormat == .html && options.exportMediaTypes == 1 && options.exportSizeLimit == 8388608, "History defaults")
        options.exportFormat = .both
        var requested: [Int32] = []
        var downloads = 0
        let load: SGHistoryExport.Load = { before, _ in
            requested.append(before)
            func entry(_ id: Int32, _ text: String, kind: SGHistoryExportOptions.Media = .photo, size: Int64? = nil) -> SGHistoryExport.Message {
                let media = size.map { size in
                    SGHistoryExport.Attachment(kind: kind, size: size, mimeType: "image/jpeg", load: {
                        downloads += 1
                        return photo
                    })
                }
                return SGHistoryExport.Message(id: id, timestamp: id, author: "<Alice>", text: text, attachment: media)
            }
            switch before {
            case 0: return .init(messages: [entry(4, "Caption", size: 8388609), entry(6, "Newest"), entry(5, "Video", kind: .video, size: 2)], next: 4)
            case 4: return .init(messages: [], next: 3)
            case 3: return .init(messages: [entry(2, "", size: Int64(image.count)), entry(1, "<script>hello</script>\n👋")], next: nil)
            default: throw SGHistoryExport.Failure.unavailable
            }
        }
        var file: SGHistoryExport? = try await SGHistoryExport.build(title: "Friends <&>", options: options, load: load, progress: { _, _ in })
        self.check(requested == [0, 4, 3] && downloads == 1, "Empty page stopped pagination or excluded files were fetched")
        self.check(file?.count == 5 && file?.files == 1 && file?.skippedFiles == 1, "History counts")
        guard let zip = file?.output else { throw SGHistoryExport.Failure.storage }
        try FileManager.default.copyItem(at: zip, to: self.documents.appendingPathComponent("history.zip"))
        file = nil
        self.check(!FileManager.default.fileExists(atPath: zip.path), "Temporary archive not released")
        options.exportMediaTypes = 0
        options.exportFormat = .json
        let json = try await SGHistoryExport.build(title: "Chat", options: options, load: load, progress: { _, _ in })
        self.check(json.output?.pathExtension == "json" && json.count == 4 && downloads == 1, "Text-only archive")
        var migratedRequests: [Int32] = []
        let legacy: SGHistoryExport.Load = { before, _ in
            migratedRequests.append(before)
            if before == 0 {
                let image = SGHistoryExport.Attachment(kind: .photo, size: Int64(image.count), mimeType: "image/jpeg", load: { photo })
                return .init(messages: [.init(id: 2, timestamp: 1, author: "Bob", text: "Old photo", attachment: image)], next: 2)
            }
            guard before == 2 else { throw SGHistoryExport.Failure.unavailable }
            return .init(messages: [.init(id: 1, timestamp: 0, author: "Bob", text: "Oldest", attachment: nil)], next: nil)
        }
        var combinedOptions = SGHistoryExportOptions()
        combinedOptions.exportFormat = .both
        requested.removeAll()
        let combined = try await SGHistoryExport.build(title: "Group", options: combinedOptions, migratedLoad: legacy, load: load, progress: { _, _ in })
        self.check(requested == [0, 4, 3] && migratedRequests == [0, 2], "The original group reused the supergroup cursor")
        self.check(combined.count == 7 && combined.files == 2, "An overlapping message or attachment was lost")
        guard let migratedZip = combined.output else { throw SGHistoryExport.Failure.storage }
        try FileManager.default.copyItem(at: migratedZip, to: self.documents.appendingPathComponent("migrated-history.zip"))
        let oldOnly = try await SGHistoryExport.build(title: "Old", options: options, migratedLoad: legacy, load: { _, _ in .init(messages: [], next: nil) }, progress: { _, _ in })
        self.check(oldOnly.count == 2, "Empty supergroup prevented exporting earlier history")
        do {
            _ = try await SGHistoryExport.build(title: "Revoked", options: options, migratedLoad: { _, _ in throw SGHistoryExport.Failure.unavailable }, load: load, progress: { _, _ in })
            self.failures.append("Failed legacy page produced a partial export")
        } catch SGHistoryExport.Failure.unavailable {}
        do {
            _ = try await SGHistoryExport.build(title: "Loop", options: options, load: { _, _ in .init(messages: [], next: 8) }, progress: { _, _ in })
            self.failures.append("Repeated history cursor was accepted")
        } catch SGHistoryExport.Failure.unavailable {}
        do {
            _ = try await SGHistoryExport.build(title: "Interrupted", options: options, load: { before, timestamps in
                guard before == 0 else { throw SGHistoryExport.Failure.unavailable }
                return try await load(before, timestamps)
            }, progress: { _, _ in })
            self.failures.append("Failed page produced a partial export")
        } catch SGHistoryExport.Failure.unavailable {}

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        var period = SGHistoryExport.Period(calendar: calendar)
        let spring = calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 17))!
        let fall = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 2))!
        period.set(spring, start: false)
        period.set(spring, start: true)
        self.check(period.timestamps.count == 23 * 3600, "Short local day gained an hour")
        period.set(fall, start: true)
        self.check(period.timestamps.count == 25 * 3600, "Long local day lost an hour or crossed dates did not align")
        let range = period.timestamps
        let filtered = try await SGHistoryExport.build(title: "Day", options: options, period: period, load: { _, timestamps in
            self.check(timestamps == range, "The loader did not receive the selected date bounds")
            let times = [range.lowerBound - 1, range.lowerBound, range.upperBound - 1, range.upperBound]
            let entries = times.enumerated().map { SGHistoryExport.Message(id: Int32($0.offset + 1), timestamp: $0.element, author: "A", text: "Test", attachment: nil) }
            return .init(messages: entries, next: nil)
        }, progress: { _, _ in })
        guard let output = filtered.output, let data = try JSONSerialization.jsonObject(with: Data(contentsOf: output)) as? [String: Any],
              let entries = data["messages"] as? [[String: Any]] else { throw SGHistoryExport.Failure.storage }
        self.check(entries.compactMap { $0["id"] as? Int } == [2, 3], "Local midnight export boundaries")
        period.set(nil, start: true)
        period.set(nil, start: false)
        self.check(period.timestamps == (0 ..< Int32.max), "Clearing the dates left a hidden range")
        try await self.testAccountFiles(photo: photo, size: Int64(image.count))
        try await self.testAccountMedia(photo: photo, size: Int64(image.count))
        try await self.testAccountDetails()
    }

    private func testAccountFiles(photo: URL, size: Int64) async throws {
        typealias Export = SGHistoryExport
        var options = SGHistoryExportOptions()
        options.exportFormat = .both
        var downloads = 0
        var checks = 0
        var allowed = true
        var requests: [Bool] = []
        let load: Export.Load = { _, _ in
            let image = Export.Attachment(kind: .photo, size: size, mimeType: "image/jpeg", load: {
                downloads += 1
                return photo
            })
            return .init(messages: [
                .init(id: 1, timestamp: 1, author: "Other", text: "Incoming", attachment: image),
                .init(id: 2, timestamp: 2, author: "Me", text: "Outgoing", attachment: image, isOwn: true)
            ], next: nil)
        }
        let direct = Export.Dialog(id: 1, name: "Alice <&>", category: .personalChats, prepare: { onlyMine in
            requests.append(onlyMine)
            return (load, nil)
        })
        let group = Export.Dialog(id: 2, name: "../Group", category: .privateGroups, prepare: { onlyMine in
            requests.append(onlyMine)
            return (load, load)
        })
        let source = Export.AccountSource(profile: {
            .init(id: 123, firstName: "Me", lastName: nil, username: "user", phone: "12345", about: "<script>profile</script>")
        }, contacts: {
            [.init(id: 456, firstName: "<Friend>", lastName: nil, username: nil, phone: nil, about: nil)]
        }, dialogs: {
            [direct, direct, .init(id: 3, name: "Disabled", category: .botChats, prepare: { _ in throw Export.Failure.unavailable }),
             .init(id: 4, name: "Protected", category: .privateGroups, prepare: { _ in nil }),
             .init(id: 5, name: "Empty", category: .privateGroups, prepare: { _ in ({ _, _ in .init(messages: [], next: nil) }, nil) }), group]
        }, verify: {
            checks += 1
            guard allowed else { throw Export.Failure.unavailable }
        })
        var account: Export? = try await Export.buildAccount(options: options, source: source, russian: false, progress: { _, _ in })
        self.check(requests == [false, true] && checks == 1, "Wrong categories, duplicate dialog or missing permission check")
        self.check(downloads == 4 && account?.count == 4 && account?.files == 4, "Another author's attachment was downloaded in own-only mode")
        self.check(account?.accountCounts?.chats == 2 && account?.accountCounts?.contacts == 1, "Account counts include an empty or protected dialog")
        guard let zip = account?.output else { throw Export.Failure.storage }
        try FileManager.default.copyItem(at: zip, to: self.documents.appendingPathComponent("account.zip"))
        allowed = false
        do {
            try await account?.verify?()
            self.failures.append("Account access was not checked again before saving")
        } catch Export.Failure.unavailable {}
        account = nil
        self.check(!FileManager.default.fileExists(atPath: zip.path), "Temporary account ZIP survived document release")
        options.exportTypes = SGHistoryExportOptions.Category.privateGroups.rawValue
        options.onlyMyMessages = false
        allowed = true
        let full = try await Export.buildAccount(options: options, source: source, russian: true, progress: { _, _ in })
        self.check(full.count == 4 && requests == [false, true, false] && full.accountCounts?.contacts == nil, "Full groups omitted incoming messages or included contacts")
        options.exportTypes = SGHistoryExportOptions.Category.contacts.rawValue
        let contactsOnly = Export.AccountSource(profile: { throw Export.Failure.unavailable }, contacts: source.contacts, dialogs: { throw Export.Failure.unavailable }, verify: source.verify)
        let contacts = try await Export.buildAccount(options: options, source: contactsOnly, russian: false, progress: { _, _ in })
        self.check(contacts.count == 0 && contacts.accountCounts?.chats == nil && contacts.accountCounts?.contacts == 1, "Contacts-only export requested chat history")
        allowed = false
        do {
            _ = try await Export.buildAccount(options: options, source: contactsOnly, russian: false, progress: { _, _ in })
            self.failures.append("Account change during export produced a shareable document")
        } catch Export.Failure.unavailable {}
    }

    private func testAccountMedia(photo: URL, size: Int64) async throws {
        typealias Export = SGHistoryExport
        typealias Category = SGHistoryExportOptions.Category
        var options = SGHistoryExportOptions()
        options.exportTypes = Category.assetsMask
        options.exportFormat = .both
        options.exportMediaTypes = 0
        let audio = self.documents.appendingPathComponent("track.wav")
        // Mono PCM, 8 kHz, four unsigned 8-bit samples.
        let wav = Data([82,73,70,70,40,0,0,0,87,65,86,69,102,109,116,32,16,0,0,0,
                        1,0,1,0,64,31,0,0,64,31,0,0,1,0,8,0,100,97,116,97,4,0,0,0,128,129,128,127])
        try wav.write(to: audio)
        defer { try? FileManager.default.removeItem(at: audio) }
        var downloads: [String] = []
        var cursors: [Category: [Int64]] = [:]
        let picture = Export.Attachment(kind: .photo, size: size, mimeType: "image/jpeg", load: {
            downloads.append("photo")
            return photo
        })
        let track = Export.Attachment(kind: .file, size: Int64(wav.count), mimeType: "audio/wav", load: {
            downloads.append("music")
            return audio
        })
        let large = Export.Attachment(kind: .video, size: 8388609, mimeType: "video/mp4", load: { throw Export.Failure.unavailable })
        let missing = Export.Attachment(kind: .photo, size: size + 1, mimeType: "image/jpeg", load: { photo })
        var valid = true
        var source = Export.AccountSource(profile: { throw Export.Failure.unavailable }, contacts: { throw Export.Failure.unavailable }, dialogs: { throw Export.Failure.unavailable }, verify: {
            guard valid else { throw Export.Failure.unavailable }
        }, assets: { category, cursor in
            cursors[category, default: []].append(cursor)
            let avatar = Export.Asset(id: 5, timestamp: 1, attachment: picture)
            switch (category, cursor) {
            case (.profilePictures, 0): return ([avatar], 8_000_000_000)
            case (.profilePictures, 8_000_000_000): return ([avatar, .init(id: 9, timestamp: 2, attachment: missing)], 9)
            case (.profilePictures, 9): return ([], nil)
            case (.stories, 0): return ([], 60)
            case (.stories, 60): return ([.init(id: 8, timestamp: 3, attachment: large)], 8)
            case (.stories, 8): return ([.init(id: 5, timestamp: 4, attachment: picture, text: "<script>story</script>", expires: 60, pinned: true)], 5)
            case (.stories, 5): return ([], nil)
            case (.profileMusic, 0): return ([], 100)
            case (.profileMusic, 100): return ([.init(id: 5, timestamp: 5, attachment: track, text: "A & B — ../song")], nil)
            default: throw Export.Failure.unavailable
            }
        })
        let media = try await Export.buildAccount(options: options, source: source, russian: false, progress: { _, _ in })
        self.check(cursors == [.profilePictures: [0, 8_000_000_000, 9], .stories: [0, 60, 8, 5], .profileMusic: [0, 100]], "Empty or filtered media page ended pagination")
        self.check(downloads == ["photo", "photo"] && media.files == 2 && media.skippedFiles == 2, "Profile media filtering or deduplication failed")
        self.check(media.accountCounts?.assets == 5 && media.count == 0 && media.accountCounts?.chats == nil, "Media-only account counts")
        guard let zip = media.output else { throw Export.Failure.storage }
        try FileManager.default.copyItem(at: zip, to: self.documents.appendingPathComponent("account-media.zip"))
        valid = false
        do {
            try await media.verify?()
            self.failures.append("Changed story was accepted before saving")
        } catch Export.Failure.unavailable {}
        valid = true
        options.exportTypes = Category.profileMusic.rawValue
        options.exportMediaTypes = SGHistoryExportOptions.Media.file.rawValue
        let music = try await Export.buildAccount(options: options, source: source, russian: true, progress: { _, _ in })
        self.check(downloads == ["photo", "photo", "music"] && music.files == 1 && music.accountCounts?.assets == 1, "Files switch did not download just the selected track")
        guard let musicZip = music.output else { throw Export.Failure.storage }
        try FileManager.default.copyItem(at: musicZip, to: self.documents.appendingPathComponent("account-music.zip"))
        for category in [Category.profileMusic, .profilePictures, .stories] {
            options.exportTypes = category.rawValue
            source.assets = { _, cursor in
                if category == .profilePictures { return ([], cursor == 10 ? 9 : 10) }
                return ([], cursor == 0 ? 10 : (category == .stories ? 11 : 9))
            }
            do {
                _ = try await Export.buildAccount(options: options, source: source, russian: false, progress: { _, _ in })
                self.failures.append("Invalid or cyclic account media cursor was accepted")
            } catch Export.Failure.unavailable {}
        }
    }

    private func testAccountDetails() async throws {
        typealias Export = SGHistoryExport
        typealias Category = SGHistoryExportOptions.Category
        var options = SGHistoryExportOptions()
        options.exportFormat = .both
        options.exportTypes = Category.sessions.rawValue | Category.otherData.rawValue
        let created = Date(timeIntervalSince1970: 1)
        let active = Date(timeIntervalSince1970: 2)
        let device = Export.Session(created: created, lastActive: active, lastIp: "192.0.2.1", lastRegion: "North", platform: "iOS",
            lastCountry: "Test", applicationName: "A & B", applicationVersion: "2", deviceModel: "<Phone>", systemVersion: "26")
        let site = Export.Session(created: created, lastActive: active, lastIp: "2001:db8::1", lastRegion: "East", platform: "Web",
            domainName: "example.org", botUsername: "demo_bot", browser: "<script>browser</script>")
        var events: [String] = []
        var allowed = true
        var payload = Data(repeating: 32, count: 128 * 1024)
        payload.append(contentsOf: #"{"CaseSensitive":[3,true,"<script>other</script>","Привет"]}"#.utf8)
        let takeout = Export.Takeout(part: { offset, limit in
            events.append("part \(offset)")
            return Data(payload.dropFirst(Int(offset)).prefix(Int(limit)))
        }, finish: { events.append("finish") }, cancel: { events.append("cancel") })
        var source = Export.AccountSource(profile: { throw Export.Failure.unavailable }, contacts: { throw Export.Failure.unavailable },
            dialogs: { throw Export.Failure.unavailable }, verify: {
                events.append("verify")
                if !allowed { throw Export.Failure.unavailable }
            }, sessions: {
                events.append("sessions")
                return ([device], [site])
            }, takeout: { takeout })
        func build() async throws -> Export {
            try await Export.buildAccount(options: options, source: source, russian: false, progress: { _, _ in })
        }
        let details = try await build()
        self.check(events == ["part 0", "part 131072", "sessions", "verify", "finish"], "Takeout was incomplete or finished before verification")
        self.check(details.accountCounts?.sessions == 2 && details.accountCounts?.hasOtherData == true && details.accountCounts?.chats == nil, "Session and other data counts")
        guard let url = details.output else { throw Export.Failure.storage }
        try FileManager.default.copyItem(at: url, to: self.documents.appendingPathComponent("account-details.zip"))
        options.exportTypes = Category.sessions.rawValue
        options.exportFormat = .html
        events.removeAll()
        let devices = try await build()
        self.check(events == ["sessions", "verify"] && devices.accountCounts?.hasOtherData == nil, "Sessions alone requested a Takeout")
        options.exportTypes = Category.otherData.rawValue
        options.exportFormat = .json
        payload = Data("[1,2]".utf8)
        events.removeAll()
        let array = try await build()
        self.check(events == ["part 0", "verify", "finish"] && array.accountCounts?.sessions == nil, "Other data alone fetched sessions")
        guard let arrayURL = array.output else { throw Export.Failure.storage }
        try FileManager.default.copyItem(at: arrayURL, to: self.documents.appendingPathComponent("account-other.zip"))
        payload = Data()
        let empty = try await build()
        self.check(empty.accountCounts?.hasOtherData == false, "An empty Takeout was not distinguished from an error")
        for text in ["{", "12", "<html>"] {
            events.removeAll()
            payload = Data(text.utf8)
            do {
                _ = try await build()
                self.failures.append("Invalid Takeout became shareable")
            } catch Export.Failure.invalidTakeout {}
            self.check(events == ["part 0", "cancel"], "Invalid response did not close the export")
        }
        payload = Data("{}".utf8)
        allowed = false
        events.removeAll()
        do {
            _ = try await build()
            self.failures.append("Revoked Takeout became shareable")
        } catch Export.Failure.unavailable {}
        self.check(events == ["part 0", "verify", "cancel"], "Revoked Takeout was marked successful")
        allowed = true
        source.takeout = { .init(part: takeout.part, finish: {
            events.append("rejected")
            throw Export.Failure.unavailable
        }, cancel: takeout.cancel) }
        events.removeAll()
        do {
            _ = try await build()
            self.failures.append("Unconfirmed Takeout became shareable")
        } catch Export.Failure.unavailable {}
        self.check(events == ["part 0", "verify", "rejected", "cancel"], "Failed finish didn't release the Takeout")
        let fullChunk = Data(repeating: 32, count: 128 * 1024)
        source.takeout = { .init(part: { offset, _ in
            offset < Export.Takeout.maxBytes ? fullChunk : Data([32])
        }, finish: takeout.finish, cancel: takeout.cancel) }
        events.removeAll()
        do {
            _ = try await build()
            self.failures.append("Oversized Takeout became shareable")
        } catch Export.Failure.takeoutTooLarge {}
        self.check(events == ["cancel"], "Oversized Takeout not cancelled")
        source.takeout = {
            withUnsafeCurrentTask { $0?.cancel() }
            return takeout
        }
        events.removeAll()
        let cancelled = Task { @MainActor in try await build() }
        do {
            _ = try await cancelled.value
            self.failures.append("Cancelled Takeout became shareable")
        } catch is CancellationError {}
        self.check(events == ["cancel"], "Handle arriving after cancellation was used or leaked")
    }

    private func testHistoryScreen(host: UIViewController, dark: Bool) async {
        SGHistoryExportOptions.current = SGHistoryExportOptions()
        var granted = true
        let screen = SGHistoryExportController(chat: dark ? "Friends · Travel" : "Друзья", russian: !dark, valid: { granted }, load: { _, _ in
            try await Task.sleep(nanoseconds: 400_000_000)
            return .init(messages: [.init(id: 1, timestamp: Int32(Date().timeIntervalSince1970), author: "Alice", text: "Hello", attachment: nil)], next: nil)
        })
        let navigation = UINavigationController(rootViewController: screen)
        navigation.overrideUserInterfaceStyle = dark ? .dark : .light
        host.present(navigation, animated: true)
        await self.pause(1000)
        guard let button = screen.navigationItem.rightBarButtonItem, let action = button.action else {
            self.failures.append("Missing export action")
            host.dismiss(animated: false)
            return
        }
        func tap() { UIApplication.shared.sendAction(action, to: button.target, from: button, for: nil) }
        for row in 0 ... 1 {
            let index = IndexPath(row: row, section: 1)
            guard let control = screen.tableView.cellForRow(at: index)?.accessoryView as? UISwitch else {
                self.failures.append("Missing date toggle")
                host.dismiss(animated: false)
                return
            }
            control.isOn = true
            control.sendActions(for: .valueChanged)
            await self.pause(400)
            let views = (screen.tableView.cellForRow(at: index)?.accessoryView as? UIStackView)?.arrangedSubviews
            self.check(views?.first is UIDatePicker, "Date picker did not appear")
        }
        screen.tableView(screen.tableView, didSelectRowAt: IndexPath(row: 1, section: 2))
        self.check(SGHistoryExportOptions.current.exportFormat == .json, "Export preferences were not persisted")
        await self.pause(300)
        func periodPosition() -> CGFloat {
            screen.tableView.layoutIfNeeded()
            return screen.tableView.rectForRow(at: IndexPath(row: 0, section: 1)).minY - screen.tableView.contentOffset.y
        }
        let original = periodPosition()
        tap()
        await self.pause(180)
        self.check(abs(periodPosition() - original) < 1, "Period moved on start")
        tap()
        await self.pause(600)
        self.check(abs(periodPosition() - original) < 1, "Period moved on stop")
        self.check(button.title == (dark ? "Start" : "Начать") && screen.presentedViewController == nil, "Stopped history export became shareable")
        tap()
        await self.waitForExport(button, dark: dark)
        self.check(abs(periodPosition() - original) < 1, "Period moved on completion")
        self.check(button.title == (dark ? "Save" : "Сохранить"), "Finished history export cannot be saved")
        if dark {
            granted = false
            tap()
            self.check(!button.isEnabled && screen.presentedViewController == nil, "Revoked permissions allowed saving")
        } else {
            screen.tableView(screen.tableView, didSelectRowAt: IndexPath(row: 1, section: 3))
            self.check(button.title == "Начать" && SGHistoryExportOptions.current.exportMediaTypes == 0, "Changing attachment selection kept the previous export")
        }
        await self.pause(700)
        host.dismiss(animated: true)
        await self.pause(850)
    }

    private func testAccountScreen(host: UIViewController, dark: Bool) async {
        SGHistoryExportOptions.current = SGHistoryExportOptions()
        var verified = 0
        var takeoutRequests = 0
        var sessionRequests = 0
        var granted = true
        let screen = SGHistoryExportController(account: dark ? "Account 123" : "Аккаунт 123", russian: !dark, valid: { granted }, makeSource: {
            .init(profile: {
                try await Task.sleep(nanoseconds: 350_000_000)
                return .init(id: 123, firstName: "Test", lastName: nil, username: nil, phone: nil, about: nil)
            }, contacts: { [] }, dialogs: { [] }, verify: {
                verified += 1
                if verified > 1 { throw SGHistoryExport.Failure.unavailable }
            }, assets: { _, _ in ([], nil) }, sessions: {
                sessionRequests += 1
                return ([], [])
            }, takeout: {
                takeoutRequests += 1
                if takeoutRequests == 1 { throw SGHistoryExport.Failure.takeoutDelay(3600) }
                return .init(part: { _, _ in Data("{}".utf8) }, finish: {}, cancel: {})
            })
        })
        let navigation = UINavigationController(rootViewController: screen)
        navigation.overrideUserInterfaceStyle = dark ? .dark : .light
        host.present(navigation, animated: true)
        await self.pause(900)
        guard let button = screen.navigationItem.rightBarButtonItem, let action = button.action else {
            self.failures.append("Missing account export button")
            host.dismiss(animated: false)
            return
        }
        func tap() { UIApplication.shared.sendAction(action, to: button.target, from: button, for: nil) }
        let table = screen.tableView!
        func select(_ section: Int, _ row: Int) {
            screen.tableView(table, didSelectRowAt: IndexPath(row: row, section: section))
            table.layoutIfNeeded()
        }
        func accountRows() -> [CGFloat] {
            table.layoutIfNeeded()
            return (0 ..< 7).map { table.rectForRow(at: IndexPath(row: $0, section: 1)).minY - table.contentOffset.y }
        }
        self.check(table.numberOfSections == 5 && table.numberOfRows(inSection: 1) == 7 && table.numberOfRows(inSection: 2) == 7, "Account category rows")
        self.check(!SGHistoryExportOptions.current.includes(.sessions) && !SGHistoryExportOptions.current.includes(.otherData), "Sensitive account details enabled by default")
        let author = IndexPath(row: 6, section: 2)
        table.scrollToRow(at: author, at: .middle, animated: true)
        await self.pause(650)
        if let toggle = table.cellForRow(at: author)?.accessoryView as? UISwitch {
            self.check(toggle.isOn, "Own-only should be on initially")
            toggle.isOn = false
            toggle.sendActions(for: .valueChanged)
            self.check(!SGHistoryExportOptions.current.onlyMyMessages, "Author change was not persisted")
        } else { self.failures.append("Missing own-only control") }
        await self.pause(400)
        table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: true)
        await self.pause(650)
        select(2, 2)
        self.check(table.numberOfRows(inSection: 2) == 6, "Own-only switch shown without groups or channels")
        select(2, 0)
        self.check(table.numberOfSections == 4, "Attachments shown without chats")
        select(1, 1)
        select(1, 0)
        self.check(!button.isEnabled, "Empty selection enabled Start")
        await self.pause(450)
        let emptySelectionRows = accountRows()
        select(1, 5)
        await self.pause(300)
        self.check(accountRows() == emptySelectionRows, "Selecting devices moved account rows")
        select(1, 6)
        await self.pause(300)
        self.check(accountRows() == emptySelectionRows, "Selecting other data moved account rows")
        select(1, 6)
        select(1, 5)
        await self.pause(300)
        self.check(accountRows() == emptySelectionRows, "Clearing account choices moved account rows")
        select(1, 5)
        select(1, 6)
        self.check(button.isEnabled && table.numberOfSections == 4 && SGHistoryExportOptions.current.exportTypes == 0x18, "Details require unrelated chat or attachment selection")
        await self.pause(500)
        let beforeDelay = table.rectForRow(at: IndexPath(row: 0, section: 1)).minY - table.contentOffset.y
        tap()
        await self.pause(650)
        let labels = table.cellForRow(at: IndexPath(row: 0, section: 0))?.contentView.subviews.compactMap { $0 as? UILabel }
        let delay = labels?.first(where: { !$0.isHidden })?.text ?? ""
        self.check(delay.contains(dark ? "Retry after" : "Повторите после") && delay.contains(":"), "Missing Takeout retry time")
        self.check(abs(table.rectForRow(at: IndexPath(row: 0, section: 1)).minY - table.contentOffset.y - beforeDelay) < 1, "Takeout delay moved the account rows")
        self.check(takeoutRequests == 1 && sessionRequests == 0 && verified == 0 && button.title == (dark ? "Start" : "Начать"), "Delayed export requested other categories or enabled Save")
        await self.pause(400)
        select(1, 2)
        select(1, 3)
        self.check(button.isEnabled && table.numberOfSections == 5 && table.numberOfRows(inSection: 4) == 1, "Photos and stories should only have a size limit")
        await self.pause(450)
        select(1, 4)
        self.check(table.numberOfRows(inSection: 4) == 2, "Profile music should add only Files")
        await self.pause(500)
        let files = IndexPath(row: 1, section: 4)
        table.scrollToRow(at: files, at: .bottom, animated: true)
        await self.pause(650)
        self.check(table.cellForRow(at: files)?.textLabel?.text == (dark ? "Files" : "Файлы"), "Wrong music attachment choice")
        select(4, 1)
        self.check(SGHistoryExportOptions.current.includes(.file) && SGHistoryExportOptions.current.includes(.photo), "Music switch changed photo selection")
        await self.pause(450)
        table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: true)
        await self.pause(650)
        select(1, 0)
        let original = table.rectForRow(at: IndexPath(row: 0, section: 1)).minY - table.contentOffset.y
        tap()
        await self.pause(140)
        tap()
        await self.pause(450)
        self.check(verified == 0 && button.title == (dark ? "Start" : "Начать"), "Stopped account export became shareable")
        tap()
        await self.waitForExport(button, dark: dark)
        let ready = verified == 1 && button.title == (dark ? "Save" : "Сохранить")
        self.check(ready, "Profile and media export did not complete (\(button.title ?? "nil"), verified \(verified))")
        self.check(takeoutRequests == 3 && sessionRequests == 2, "Retry or cancellation reused a previous export")
        self.check(abs(table.rectForRow(at: IndexPath(row: 0, section: 1)).minY - table.contentOffset.y - original) < 1, "Profile row moved on completion")
        if dark {
            granted = false
            screen.invalidateAccess()
            self.check(!button.isEnabled && !table.isUserInteractionEnabled, "Switched account retained export controls")
        } else if ready {
            tap()
            await self.waitForExport(button, dark: dark)
            self.check(verified == 2 && button.title == "Начать", "Save did not recheck and reject revoked permission")
            self.check(screen.presentedViewController == nil, "Revoked permission opened Files")
        }
        await self.pause(600)
        host.dismiss(animated: true)
        await self.pause(850)
    }

    private func testCameraGeometry() {
        let cases: [(AVCaptureVideoOrientation, CGImagePropertyOrientation, CGImagePropertyOrientation, CGImagePropertyOrientation)] = [
            (.portrait, .right, .right, .leftMirrored), (.portraitUpsideDown, .left, .left, .rightMirrored),
            (.landscapeLeft, .down, .up, .upMirrored), (.landscapeRight, .up, .down, .downMirrored)
        ]
        for (orientation, back, front, mirrored) in cases {
            for mirror in [false, true] {
                let rear = RoundVideoOrientation(orientation, front: false, mirrorFrontCamera: mirror)
                let selfie = RoundVideoOrientation(orientation, front: true, mirrorFrontCamera: mirror)
                self.check(rear.imageOrientation == back && !rear.mirrored, "Mirroring changed rear orientation")
                self.check(selfie.imageOrientation == (mirror ? mirrored : front) && selfie.mirrored == mirror, "Front orientation mismatch")
            }
        }
        var brightness = RoundVideoBrightness()
        let cool = RoundVideoFlash(warmth: 0, intensity: 50)
        let warm = RoundVideoFlash(warmth: 100, intensity: 100)
        self.check(cool.color.cgColor.alpha == 0.5 && warm.color.cgColor.alpha == 1, "Flash opacity ignores intensity")
        self.check(brightness.target(flash: cool, current: 0.31) == 0.5, "Weak flash brightness")
        self.check(brightness.target(flash: nil, current: 0.4) == 0.31, "Flash interrupted")
        self.check(brightness.target(flash: warm, current: 0.36) == 1, "Warm flash brightness")
        brightness.didFinish()
        self.check(brightness.target(flash: nil, current: 1) == 0.31, "Rapid toggles lost initial brightness")
        brightness.didFinish()
        self.check(brightness.original == nil && brightness.target(flash: nil, current: 0.27) == nil, "Stale restore after pause")
        let folded = RoundVideoZoomControl.placement(preview: CGRect(x: 71, y: 12, width: 240, height: 240), panelTop: 272,
            width: 466, safeInsets: UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 84))
        self.check(folded.map { $0.minX > 117 && $0.maxX < 382 && $0.maxY < 272 } == true, "Zoom overlaps flash, input panel or folded side strip")
        self.check(RoundVideoZoomControl.placement(preview: .zero, panelTop: 42, width: 260, safeInsets: .zero) == nil, "Unsafe zoom placement")
    }

    private func testCameraControl(host: UIViewController, compact: Bool) async {
        let view = UIView(frame: host.view.bounds)
        view.overrideUserInterfaceStyle = compact ? .dark : .light
        view.backgroundColor = .systemBackground
        host.view.addSubview(view)
        defer { view.removeFromSuperview() }
        let width = compact ? CGFloat(320) : view.bounds.width
        let panelTop = compact ? CGFloat(392) : view.bounds.height - 90
        let side = min(width - 24, 369)
        let preview = CGRect(x: (width - side) / 2, y: compact ? 62 : 140, width: side, height: side)
        let circle = UIView(frame: preview)
        circle.backgroundColor = .systemGray4
        circle.layer.cornerRadius = side / 2
        view.addSubview(circle)
        let panel = UIView(frame: CGRect(x: 0, y: panelTop, width: width, height: view.bounds.height - panelTop))
        panel.backgroundColor = .secondarySystemBackground
        view.addSubview(panel)
        for x in [26, 77] {
            let button = UIView(frame: CGRect(x: CGFloat(x), y: panelTop - 48, width: 40, height: 40))
            button.backgroundColor = .systemGray3
            button.layer.cornerRadius = 20
            view.addSubview(button)
        }
        guard let frame = RoundVideoZoomControl.placement(preview: preview, panelTop: panelTop, width: width, safeInsets: .zero) else {
            self.failures.append("No zoom control at width \(width)")
            return
        }
        let control = RoundVideoZoomControl(russian: !compact)
        control.frame = frame
        view.addSubview(control)
        var requested: CGFloat?
        control.setScale = { requested = $0 }
        var resets = 0
        control.reset = { resets += 1 }
        func camera(_ current: CGFloat) -> RoundVideoZoom {
            RoundVideoZoom(position: .back, minimum: 1, maximum: 16, neutral: 2, current: current)
        }
        control.update(zoom: camera(2))
        control.layoutIfNeeded()
        self.check(!control.isHidden && control.slider.value == 0.25 && control.slider.accessibilityValue == "1.0×", "Virtual lens starting zoom")
        self.check(frame.maxY < panelTop && !frame.intersects(CGRect(x: 26, y: panelTop - 48, width: 91, height: 40)), "Zoom steals camera controls")
        self.check(view.hitTest(CGPoint(x: frame.maxX - 30, y: frame.midY), with: nil) === control.resetButton, "Reset touch missed")
        await self.pause(350)
        control.slider.value = 0.75
        control.slider.sendActions(for: .valueChanged)
        self.check(requested == 4 && control.slider.accessibilityValue == "4.0×", "Slider sent absolute instead of relative zoom")
        control.update(zoom: camera(8))
        await self.pause(300)
        control.resetButton.sendActions(for: .touchUpInside)
        self.check(resets == 1, "Reset action lost")
        for step in 1 ... 12 {
            let sample = camera(8 * pow(0.25, CGFloat(step) / 12))
            self.check(abs(sample.scale(at: sample.progress) - sample.scale) < 0.001, "Zoom mapping did not round trip")
            control.update(zoom: sample)
            await self.pause(35)
            let expected = String(format: "%.1f×", Double(sample.scale))
            self.check(control.resetButton.titleLabel?.text == expected && control.resetButton.accessibilityValue == expected && control.slider.accessibilityValue == expected, "Zoom value lagged the lens")
        }
        self.check(control.frame == frame && control.slider.value == 0.25 && requested == 4, "Hardware ramp fed back into camera or moved the control")
        await self.pause(350)
        control.update(zoom: RoundVideoZoom(position: .front, minimum: 1, maximum: 1, neutral: 1, current: 1))
        self.check(control.isHidden && control.hitTest(CGPoint(x: 22, y: 22), with: nil) == nil, "Fixed lens intercepts touches")
        await self.pause(280)
        control.update(zoom: RoundVideoZoom(position: .front, minimum: 1, maximum: 4, neutral: 1, current: 2))
        self.check(control.slider.value == 0.5 && !control.isHidden, "New front lens retained rear range")
        await self.pause(350)
        control.update(zoom: nil)
        control.resetButton.sendActions(for: .touchUpInside)
        self.check(control.isHidden && resets == 1, "Paused control sent camera request")
        await self.pause(350)
    }

    private func testVoiceConversion() async throws {
        let url = self.documents.appendingPathComponent("voice.m4a")
        let releases = Atomic(value: 0)
        let allocate = {
            AACOutputFile(path: url.path) {
                try? FileManager.default.removeItem(at: url)
                _ = releases.modify { $0 + 1 }
            }
        }
        func waitForRelease(_ count: Int) async {
            for _ in 0 ..< 150 where releases.with({ $0 }) < count { await self.pause(20) }
            self.check(releases.with { $0 } == count && !FileManager.default.fileExists(atPath: url.path), "Temporary M4A cleanup \(count)")
        }
        try? FileManager.default.removeItem(at: url)
        guard let fixture = Bundle.main.url(forResource: "fragment720", withExtension: "mp4") else {
            self.failures.append("Missing audio fixture")
            return
        }
        let asset = AVURLAsset(url: fixture)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first else {
            self.failures.append("Fixture has no audio track")
            return
        }
        func makeReader() throws -> (AVAssetReader, AVAssetReaderTrackOutput) {
            let reader = try AVAssetReader(asset: asset)
            // AVFoundation requires all four PCM format keys when specifying bit depth.
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
            ])
            guard reader.canAdd(output) else { throw CocoaError(.fileReadUnsupportedScheme) }
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
            return (reader, output)
        }
        let (reader, output) = try makeReader()
        var file = await (writeAAC(allocateTempFile: allocate) { { output.copyNextSampleBuffer() } }
            |> timeout(10, queue: .mainQueue(), alternate: .single(nil))).get()
        self.check(reader.status == .completed && file?.path == url.path, "No finalized audio file")
        if let file {
            let audio = try AVAudioFile(forReading: URL(fileURLWithPath: file.path))
            self.check(audio.length > 40000 && audio.fileFormat.channelCount == 1 && audio.fileFormat.sampleRate == 48000, "Truncated or invalid AAC")
        }
        file = nil
        await waitForRelease(1)

        let rejected = await (writeAAC(allocateTempFile: allocate) { { nil } }
            |> map { $0 == nil }
            |> timeout(5, queue: .mainQueue(), alternate: .single(false))).get()
        self.check(rejected, "Empty audio accepted or conversion stalled")
        await waitForRelease(2)

        let replies = Atomic(value: 0)
        let unblock = DispatchSemaphore(value: 0)
        let started = Atomic(value: false)
        let pending = writeAAC(allocateTempFile: allocate) {
            return {
                _ = started.swap(true)
                _ = unblock.wait(timeout: .now() + 5)
                return nil
            }
        }.start(next: { _ in _ = replies.modify { $0 + 1 } })
        for _ in 0 ..< 150 where !started.with({ $0 }) { await self.pause(20) }
        self.check(started.with { $0 }, "Decoder did not start")
        pending.dispose()
        self.check(releases.with { $0 } == 2, "Cancellation removed the file while the decoder was active")
        unblock.signal()
        await waitForRelease(3)
        self.check(replies.with { $0 } == 0, "Cancelled converter returned a partial file")

        // Hold the writer queue after finishWriting starts and before its callback can publish.
        let (secondReader, secondOutput) = try makeReader()
        let draining = Atomic(value: false)
        let resume = DispatchSemaphore(value: 0)
        let finishing = writeAAC(onFinishStarted: {
            _ = draining.swap(true)
            _ = resume.wait(timeout: .now() + 10)
        }, allocateTempFile: allocate) {
            return { secondOutput.copyNextSampleBuffer() }
        }.start(next: { _ in _ = replies.modify { $0 + 1 } })
        for _ in 0 ..< 250 where !draining.with({ $0 }) { await self.pause(20) }
        self.check(draining.with { $0 } && secondReader.status == .completed, "Writer did not enter finalization")
        finishing.dispose()
        self.check(releases.with { $0 } == 3 && FileManager.default.fileExists(atPath: url.path), "M4A released before finish callback")
        resume.signal()
        await waitForRelease(4)
        self.check(replies.with { $0 } == 0, "Cancelled finish delivered a late M4A")

        // A pre-existing destination must fail before the first read and remain intact.
        let sentinel = Data("occupied".utf8)
        try sentinel.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let attemptedRead = Atomic(value: false)
        let failed = await (writeAAC(allocateTempFile: {
            AACOutputFile(path: url.path) { _ = releases.modify { $0 + 1 } }
        }) {
            return { _ = attemptedRead.swap(true); return nil }
        } |> map { $0 == nil }
          |> timeout(5, queue: .mainQueue(), alternate: .single(false))).get()
        for _ in 0 ..< 150 where releases.with({ $0 }) < 5 { await self.pause(20) }
        let contents = try Data(contentsOf: url)
        self.check(failed && !attemptedRead.with { $0 } && releases.with { $0 } == 5 && contents == sentinel, "Writer failure read input, lost the destination or leaked its lease")
    }

    private func testTranscriptProcessing() async {
        let source = "meet me at 12:30 it's -1.5 degrees"
        let punctuated = "Meet me at 12:30.\nIt's -1.5 degrees!"
        let accepted = await TranscriptPostprocessing.process(source) { _ in " \(punctuated) " }.get()
        self.check(accepted == punctuated, "Punctuation or line break lost")
        for response in ["", "okay", "Meet me at 12:30 it's -1.5 degrees now", "Meet me at 12:31 it's -1.5 degrees",
                         "Meet me at 12:30 it's 1.5 degrees", "Meet me at 12:30 it's -1 5 degrees", "Meet me at 12 30 it's -1.5 degrees"] {
            let result = await TranscriptPostprocessing.process(source) { _ in response }.get()
            self.check(result == source, "Transcript words, time or amount changed")
        }
        let failed = await TranscriptPostprocessing.process(source) { _ in throw CancellationError() }.get()
        self.check(failed == source, "Model error discarded the original")
        let timedOut = await TranscriptPostprocessing.process(source, timeLimit: 0.05) { _ in
            try await Task.sleep(nanoseconds: 1_000_000_000)
            return punctuated
        }.get()
        self.check(timedOut == source, "Model timeout discarded the original")
        let long = String(repeating: "т", count: 2049)
        let bypassed = await TranscriptPostprocessing.process(long) { _ in fatalError("Oversized transcript sent to model") }.get()
        self.check(bypassed == long, "Long transcript truncated")

        let replies = Atomic(value: 0)
        let pending = MetaDisposable()
        await withCheckedContinuation { (started: CheckedContinuation<Void, Never>) in
            pending.set(TranscriptPostprocessing.process(source) { _ in
                started.resume()
                await withCheckedContinuation { done in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { done.resume() }
                }
                return punctuated
            }.start(next: { _ in _ = replies.modify { $0 + 1 } }))
        }
        pending.dispose()
        await self.pause(200)
        self.check(replies.with { $0 } == 0, "Cancelled transcript delivered a late result")
    }

    private func testSpeechSettings(host: UIViewController, dark: Bool) async {
        SGSpeechSettings.recognitionLanguage = dark ? "kk" : "none"
        SGSpeechSettings.postprocessingWithAi = dark
        let screen = SGSpeechLanguageController(russian: !dark, supported: { ["en-US", "ru-RU", "fr-FR"].contains($0) })
        let root = UIViewController()
        root.view.backgroundColor = .systemGroupedBackground
        root.title = dark ? "Vasyagram Features" : "Функции Vasyagram"
        let navigation = UINavigationController(rootViewController: root)
        navigation.modalPresentationStyle = .formSheet
        navigation.overrideUserInterfaceStyle = dark ? .dark : .light
        host.present(navigation, animated: false)
        await self.pause(400)
        navigation.pushViewController(screen, animated: true)
        await self.pause(950)
        let table = screen.tableView!
        let rows = table.indexPathsForVisibleRows?.filter { $0.section == 1 } ?? []
        func path(_ code: String) -> IndexPath? {
            rows.first { table.cellForRow(at: $0)?.accessibilityIdentifier == "voice.language." + code }
        }
        func checked(_ code: String) -> Bool {
            let checks = rows.filter { table.cellForRow(at: $0)?.accessoryType == .checkmark }
            return checks.count == 1 && checks.first == path(code) && table.cellForRow(at: checks[0])?.accessibilityTraits.contains(.selected) == true
        }
        guard let toggle = table.cellForRow(at: IndexPath(row: 0, section: 0))?.accessoryView as? UISwitch,
              let russian = path("ru"), let automatic = path("none") else {
            self.failures.append("Speech controls missing")
            host.dismiss(animated: false)
            return
        }
        self.check(rows.count == (dark ? 5 : 4) && toggle.isOn == dark, "Incorrect supported languages or punctuation switch")
        self.check(checked(dark ? "kk" : "none"), "Restored language lost")
        let positions = rows.map { table.rectForRow(at: $0).minY - table.contentOffset.y }
        if dark {
            self.check(path("kk").flatMap { table.cellForRow(at: $0) }?.accessibilityTraits.contains(.notEnabled) == true, "Restored unsupported model appears available")
        }
        toggle.setOn(!dark, animated: true)
        toggle.sendActions(for: .valueChanged)
        await self.pause(550)
        self.check(SGSpeechSettings.postprocessingWithAi == !dark, "Speech switch did not persist")
        screen.tableView(table, didSelectRowAt: russian)
        await self.pause(420)
        self.check(checked("ru") && SGSpeechSettings.recognitionLanguage == "ru", "Manual language missing or multiple checkmarks")
        if let unsupported = path("kk") {
            screen.tableView(table, didSelectRowAt: unsupported)
            self.check(checked("ru") && SGSpeechSettings.recognitionLanguage == "ru", "Unavailable model selectable")
        }
        screen.tableView(table, didSelectRowAt: automatic)
        await self.pause(500)
        self.check(checked("none") && SGSpeechSettings.recognitionLanguage == "none", "Automatic language was not restored")
        self.check(positions == rows.map { table.rectForRow(at: $0).minY - table.contentOffset.y }, "Selection moved language rows")
        navigation.popViewController(animated: true)
        await self.pause(900)
        host.dismiss(animated: false)
        await self.pause(300)
    }

    private func testFeedEditor(host: UIViewController, dark: Bool) async throws {
        let account: Int64 = dark ? 902 : 901
        var settings = SGLocalFeedSettings()
        settings.saveCategory(id: nil, title: "Books")
        settings.saveCategory(id: nil, title: "Code")
        let code = settings.selectedId!
        settings.setIcon(.init(emoji: "👩🏽‍💻"), id: code)
        settings.setIncluded(true, channels: [1, 3])
        try settings.save(accountId: account)
        let channels: [NewsLocalChannelsController.Channel] = [(1, "Swift", false), (2, "UIKit", false), (3, "Archive", true)]
        var updates: [Bool] = []
        let editor = NewsLocalChannelsController(accountId: account, russian: !dark, channels: .single(channels), iconPicker: { _ in
            // This standalone app exercises the editor with a saved icon. The Telegram keyboard requires an account.
            return UIViewController()
        }, applied: { _, feedChanged in updates.append(feedChanged) })
        let navigation = UINavigationController(rootViewController: editor)
        navigation.modalPresentationStyle = .formSheet
        navigation.overrideUserInterfaceStyle = dark ? .dark : .light
        host.present(navigation, animated: true)
        await self.pause(1100)
        let table = editor.tableView!
        func cell(_ section: Int, _ row: Int) -> UITableViewCell? {
            table.cellForRow(at: IndexPath(row: row, section: section))
        }
        func label(_ section: Int, _ row: Int) -> UIListContentConfiguration? {
            cell(section, row)?.contentConfiguration as? UIListContentConfiguration
        }
        func menu(_ row: Int, _ title: String) {
            guard let button = cell(1, row)?.accessoryView as? UIButton,
                  let action = button.menu?.children.first(where: { $0.title == title }) as? UIAction else {
                self.failures.append("Missing category action \(title)")
                return
            }
            let trigger = UIControl()
            trigger.addAction(action, for: .touchUpInside)
            trigger.sendActions(for: .touchUpInside)
        }
        self.check(label(1, 2)?.text == "👩🏽‍💻 Code" && table.numberOfRows(inSection: 2) == 3, "Category emoji or archive filter missing")
        menu(2, dark ? "Move up" : "Переместить выше")
        await self.pause(500)
        self.check(label(1, 1)?.text == "👩🏽‍💻 Code" && label(1, 2)?.text == "Books", "Category order lost its icon")
        if dark {
            menu(1, "Remove emoji")
            await self.pause(500)
            self.check(label(1, 1)?.text == "Code", "Removing an emoji changed the title")
        } else {
            let bulk = IndexPath(row: 0, section: 2)
            table.scrollToRow(at: IndexPath(row: 2, section: 2), at: .none, animated: false)
            await self.pause(400)
            let origin = table.rectForRow(at: bulk).minY - table.contentOffset.y
            self.check(label(2, 0)?.secondaryText == "1 / 2", "Hidden archive leaked into selection total")
            editor.tableView(table, didSelectRowAt: bulk)
            await self.pause(460)
            self.check(label(2, 0)?.secondaryText == "2 / 2" && cell(2, 2)?.accessoryType == .checkmark, "Select all omitted a visible channel")
            editor.tableView(table, didSelectRowAt: bulk)
            await self.pause(460)
            self.check(label(2, 0)?.secondaryText == "0 / 2" && cell(2, 1)?.accessoryType == UITableViewCell.AccessoryType.none, "Deselect all left a checkmark")
            self.check(origin == table.rectForRow(at: bulk).minY - table.contentOffset.y, "Bulk selection moved channel rows")
        }
        self.check(SGLocalFeedSettings.load(accountId: account) == settings && updates.isEmpty, "Channel editor applied its draft before Done")
        guard let done = editor.navigationItem.rightBarButtonItem, let action = done.action else {
            self.failures.append("Missing Done in the channel editor")
            host.dismiss(animated: false)
            return
        }
        UIApplication.shared.sendAction(action, to: done.target, from: done, for: nil)
        await self.pause(1100)
        let saved = SGLocalFeedSettings.load(accountId: account)
        self.check(saved.categories.first?.id == code && saved.readFilterId == settings.readFilterId, "Reordering changed the read mark key")
        self.check(saved.selectedCategory?.channels == (dark ? [1, 3] : [3]), "Bulk selection modified the hidden archive")
        self.check(updates == [!dark], "Metadata-only change reopened the feed or a membership update was lost")
    }

    func connect(to scene: UIWindowScene) {
        guard self.window == nil else { return }
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        host.view.backgroundColor = .systemGroupedBackground
        window.rootViewController = host
        window.makeKeyAndVisible()
        self.window = window
        Task { @MainActor in
            do {
                let messages = try self.fixtures()
                self.testCameraGeometry()
                try await self.testVoiceConversion()
                await self.testTranscriptProcessing()
                try self.testPages(messages)
                try await self.testHistoryFiles()
                try Data().write(to: self.documents.appendingPathComponent("export-ready"))
                while !FileManager.default.fileExists(atPath: self.documents.appendingPathComponent("export-start").path) {
                    await self.pause(100)
                }
                // The CI recorder can need two seconds to begin capturing changes after reporting readiness.
                await self.pause(3500)
                await self.testAttribution(host: host)
                await self.testDrawerButtons(host: host)
                for dark in [false, true] {
                    try await self.testPreview(messages, dark: dark, host: host)
                }
                await self.testMenuBar(host: host)
                for dark in [false, true] {
                    await self.testGeneration(host: host, dark: dark)
                }
                for dark in [false, true] {
                    await self.testHistoryScreen(host: host, dark: dark)
                }
                for dark in [false, true] {
                    await self.testAccountScreen(host: host, dark: dark)
                }
                for compact in [false, true] {
                    await self.testCameraControl(host: host, compact: compact)
                }
                for dark in [false, true] {
                    await self.testSpeechSettings(host: host, dark: dark)
                }
                for dark in [false, true] {
                    try await self.testFeedEditor(host: host, dark: dark)
                }
            } catch {
                self.failures.append(String(describing: error))
            }
            let result: [String: Any] = ["passed": self.failures.isEmpty, "failures": self.failures, "checks": self.checks, "scale": scene.screen.scale]
            do {
                let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                try data.write(to: self.documents.appendingPathComponent("export-result.json"), options: .atomic)
            } catch {
                fatalError("Could not write simulator report: \(error)")
            }
        }
    }
}
