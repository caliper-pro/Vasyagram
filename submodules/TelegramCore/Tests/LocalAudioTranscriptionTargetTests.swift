import Postbox
@testable import TelegramCore
import XCTest

final class LocalAudioTranscriptionTargetTests: XCTestCase {
    private func voice(resource: Int64 = 42, fileId: Int64 = 1) -> TelegramMediaFile {
        return TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.CloudFile, id: fileId), partialReference: nil,
            resource: LocalFileMediaResource(fileId: resource), previewRepresentations: [], videoThumbnails: [],
            immediateThumbnailData: nil, mimeType: "audio/ogg", size: 100,
            attributes: [.Audio(isVoice: true, duration: 5, title: nil, performer: nil, waveform: nil)], alternativeRepresentations: [])
    }

    private func message(file: TelegramMediaFile, chat: Int64 = 1, attributes: [MessageAttribute] = []) -> Message {
        let peer = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(chat))
        return Message(stableId: 7, stableVersion: 0, id: MessageId(peerId: peer, namespace: Namespaces.Message.Cloud, id: 3),
            globallyUniqueId: nil, groupingKey: nil, groupInfo: nil, threadId: nil, timestamp: 100, flags: [.Incoming],
            tags: [], globalTags: [], localTags: [], customTags: [], forwardInfo: nil, author: nil, text: "", attributes: attributes,
            media: [file], peers: SimpleDictionary(), associatedMessages: SimpleDictionary(), associatedMessageIds: [],
            associatedMedia: [:], associatedThreadInfo: nil, associatedStories: [:])
    }

    func testListeningIsAllowedButAnotherChatRecordingOrViewOnceIsNot() throws {
        let file = self.voice()
        let message = self.message(file: file, attributes: [ConsumableContentMessageAttribute(consumed: false)])
        let target = try XCTUnwrap(LocalAudioTranscriptionTarget(message: message, file: file))
        XCTAssertTrue(target.matches(self.message(file: file, attributes: [ConsumableContentMessageAttribute(consumed: true)])))
        XCTAssertFalse(target.matches(self.message(file: file, chat: 2)))
        XCTAssertFalse(target.matches(message.withUpdatedStableId(stableId: 8)))
        XCTAssertFalse(target.matches(self.message(file: self.voice(resource: 43))))
        XCTAssertFalse(target.matches(self.message(file: self.voice(fileId: 2))))
        XCTAssertTrue(target.matches(file: file))
        XCTAssertFalse(target.matches(file: self.voice(fileId: 2)))
        XCTAssertFalse(target.matches(file: self.voice(resource: 43)))
        let once = self.message(file: file, attributes: [AutoclearTimeoutMessageAttribute(timeout: viewOnceTimeout, countdownBeginTime: nil)])
        XCTAssertNil(LocalAudioTranscriptionTarget(message: once, file: file))
        XCTAssertFalse(target.matches(once))
    }

    func testServerReplyAndClearingInvalidateOnlyTheWrite() throws {
        let file = self.voice()
        let pending = AudioTranscriptionMessageAttribute(id: 1, text: "hello", isPending: true, didRate: false, error: nil)
        let target = try XCTUnwrap(LocalAudioTranscriptionTarget(message: self.message(file: file, attributes: [pending]), file: file))
        let final = AudioTranscriptionMessageAttribute(id: 1, text: "hello", isPending: false, didRate: false, error: nil)
        let reply = self.message(file: file, attributes: [final])
        XCTAssertTrue(target.containsAudio(in: reply))
        XCTAssertFalse(target.matches(reply))
        XCTAssertFalse(target.matches(self.message(file: file)))
        XCTAssertFalse(try XCTUnwrap(LocalAudioTranscriptionTarget(message: self.message(file: file), file: file)).matches(reply))
    }
}
