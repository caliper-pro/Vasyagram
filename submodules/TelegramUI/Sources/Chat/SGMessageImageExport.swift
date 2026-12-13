import Foundation
import ImageIO
import UIKit

/// Only content already approved by the chat is handed to the image renderer. It has no account or network access.
struct SGExportMessage: Equatable {
    let text: String
    let photo: URL?
    let outgoing: Bool
    let channel: String?
    let author: String?
    let time: String
}

struct SGMessageImageOptions: Equatable {
    var watermark: Bool
    var source: Bool
    var authors: Bool
    var time: Bool
}

/// The preview and the share sheet use exactly the same PNGs. Keep just one page decoded while rendering.
final class SGMessageImageExport {
    static let limit = 100
    private static let width: CGFloat = 390
    private static let textWidth: CGFloat = 312
    private static let maxPageHeight: CGFloat = 2048
    private static let drawing: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    struct Page {
        let url: URL
        let height: CGFloat
        var aspectRatio: CGFloat { height / SGMessageImageExport.width }
    }

    private enum ExportError: Error { case invalidSelection, imageUnavailable, cancelled }
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private(set) var pages: [Page] = []

    deinit {
        try? FileManager.default.removeItem(at: self.directory)
    }

    private struct Bubble {
        let outgoing: Bool
        let text: NSAttributedString
        let textHeight: CGFloat
        let photo: UIImage?
        let photoSize: CGSize
        let time: NSAttributedString?
        let width: CGFloat
        var height: CGFloat {
            20 + textHeight + photoSize.height + (photo != nil && textHeight > 0 ? 8 : 0) + (time == nil ? 0 : 19)
        }
    }

    private static func photo(at url: URL) throws -> UIImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 720
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ExportError.imageUnavailable
        }
        return UIImage(cgImage: image)
    }

    static func render(messages: [SGExportMessage], options: SGMessageImageOptions, dark: Bool, cancelled: () -> Bool = { false }) throws -> SGMessageImageExport {
        guard (1 ... limit).contains(messages.count) else { throw ExportError.invalidSelection }
        let result = SGMessageImageExport()
        try FileManager.default.createDirectory(at: result.directory, withIntermediateDirectories: false)
        let body: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 16), .foregroundColor: dark ? UIColor.white : UIColor.black]
        let heading: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: dark ? UIColor(red: 0.57, green: 0.83, blue: 1, alpha: 1) : UIColor(red: 0.05, green: 0.34, blue: 0.58, alpha: 1)]
        let detail: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: UIColor(white: dark ? 0.8 : 0.32, alpha: 1)]
        let watermark = options.watermark ? NSAttributedString(string: "Vasyagram", attributes: detail) : nil
        var bubbles: [Bubble] = []
        let margins: CGFloat = watermark == nil ? 32 : 58
        var pageHeight = margins

        func finishPage() throws {
            guard !bubbles.isEmpty else { return }
            try autoreleasepool {
                let size = CGSize(width: width, height: pageHeight)
                let format = UIGraphicsImageRendererFormat()
                format.scale = 2
                format.opaque = true
                format.preferredRange = .standard
                let data = UIGraphicsImageRenderer(size: size, format: format).pngData { context in
                    let background = dark ? UIColor(red: 0.08, green: 0.12, blue: 0.17, alpha: 1) : UIColor(red: 0.86, green: 0.91, blue: 0.94, alpha: 1)
                    let incoming = dark ? UIColor(red: 0.15, green: 0.2, blue: 0.26, alpha: 1) : UIColor.white
                    let outgoing = dark ? UIColor(red: 0.13, green: 0.31, blue: 0.42, alpha: 1) : UIColor(red: 0.84, green: 0.97, blue: 0.8, alpha: 1)
                    background.setFill()
                    context.fill(CGRect(origin: .zero, size: size))
                    var y: CGFloat = 16
                    for bubble in bubbles {
                        let x = bubble.outgoing ? width - 16 - bubble.width : 16
                        let rect = CGRect(x: x, y: y, width: bubble.width, height: bubble.height)
                        (bubble.outgoing ? outgoing : incoming).setFill()
                        UIBezierPath(roundedRect: rect, cornerRadius: 16).fill()
                        var textY = y + 10
                        if let photo = bubble.photo {
                            let frame = CGRect(origin: CGPoint(x: floor(rect.midX - bubble.photoSize.width / 2), y: textY), size: bubble.photoSize)
                            context.cgContext.saveGState()
                            UIBezierPath(roundedRect: frame, cornerRadius: 9).addClip()
                            photo.draw(in: frame)
                            context.cgContext.restoreGState()
                            textY = frame.maxY + 8
                        }
                        bubble.text.draw(with: CGRect(x: x + 12, y: textY, width: bubble.width - 24, height: bubble.textHeight), options: drawing, context: nil)
                        if let time = bubble.time {
                            time.draw(at: CGPoint(x: rect.maxX - 12 - ceil(time.size().width), y: rect.maxY - 24))
                        }
                        y = rect.maxY + 8
                    }
                    if let watermark {
                        watermark.draw(at: CGPoint(x: floor((width - watermark.size().width) / 2), y: size.height - 29))
                    }
                }
                let file = result.directory.appendingPathComponent(String(format: "Vasyagram-%03d.png", result.pages.count + 1))
                try data.write(to: file, options: [.atomic, .completeFileProtection])
                result.pages.append(Page(url: file, height: pageHeight))
            }
            bubbles.removeAll()
            pageHeight = margins
        }

        let bounds = CGSize(width: textWidth, height: .greatestFiniteMagnitude)
        for message in messages {
            if cancelled() { throw ExportError.cancelled }
            guard message.photo != nil || !message.text.isEmpty else { throw ExportError.invalidSelection }
            let header = message.channel != nil ? (options.source ? message.channel : nil) : (options.authors ? message.author : nil)
            var remaining = message.text[...]
            var photo = try message.photo.map { try self.photo(at: $0) }
            repeat {
                if cancelled() { throw ExportError.cancelled }
                var photoSize = CGSize.zero
                if let photo {
                    let scale = min(textWidth / photo.size.width, 360 / photo.size.height)
                    photoSize = CGSize(width: ceil(photo.size.width * scale), height: ceil(photo.size.height * scale))
                }
                // Split only oversized messages, at grapheme boundaries. Keep a fixed wrapping width for multiline text.
                var count = min(remaining.count, 4096)
                let text = NSMutableAttributedString(string: "")
                var measured = CGRect.zero
                repeat {
                    text.mutableString.setString("")
                    if let header, !header.isEmpty {
                        text.append(NSAttributedString(string: header + (count > 0 ? "\n" : ""), attributes: heading))
                    }
                    text.append(NSAttributedString(string: String(remaining.prefix(count)), attributes: body))
                    measured = text.boundingRect(with: bounds, options: drawing, context: nil)
                    if measured.height + photoSize.height + 50 + margins <= maxPageHeight { break }
                    guard count > 1 else { throw ExportError.invalidSelection }
                    count /= 2
                } while true
                remaining = remaining.dropFirst(count)
                let time = options.time && remaining.isEmpty ? NSAttributedString(string: message.time, attributes: detail) : nil
                let textArea = measured.height > 21 ? textWidth : min(textWidth, ceil(measured.width) + 1)
                let bubble = Bubble(outgoing: message.outgoing, text: text, textHeight: ceil(measured.height), photo: photo, photoSize: photoSize, time: time, width: max(64, textArea, photoSize.width, ceil(time?.size().width ?? 0)) + 24)
                if pageHeight + 8 + bubble.height > maxPageHeight { try finishPage() }
                pageHeight += (bubbles.isEmpty ? 0 : 8) + bubble.height
                bubbles.append(bubble)
                photo = nil
            } while !remaining.isEmpty
        }
        try finishPage()
        return result
    }
}
