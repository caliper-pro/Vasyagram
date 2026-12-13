import Foundation

public enum SGPollResultsPreview {
    public static let settingChanged = Notification.Name("Vasyagram.PollResultsPreviewSettingChanged")

    public enum Action: Equatable {
        case preview
        case nativeResults
        case unavailable
    }

    public static func matchesPreview<MessageId: Equatable, PollId: Equatable>(messageId: MessageId, previewMessageId: MessageId?, pollId: PollId?, previewPollId: PollId?) -> Bool {
        guard let previewMessageId, let pollId, let previewPollId else {
            return false
        }
        return messageId == previewMessageId && pollId == previewPollId
    }

    /// The button, its tap handler and an existing preview must agree on the current poll state.
    public static func action(isPublic: Bool, isCreator: Bool, featureEnabled: Bool, hidesUntilClose: Bool, isClosed: Bool, hasVoted: Bool, isRestricted: Bool, totalVoters: Int32?, hasOptionCounts: Bool) -> Action {
        guard !hidesUntilClose || isClosed, totalVoters != 0 else { return .unavailable }
        if isClosed { return isPublic ? .nativeResults : .unavailable }
        guard let totalVoters, totalVoters > 0 else { return .unavailable }
        if !hasVoted && !isRestricted && hasOptionCounts && (featureEnabled || (isCreator && !isPublic)) {
            return .preview
        }
        return isPublic && (isCreator || (hasVoted && hasOptionCounts)) ? .nativeResults : .unavailable
    }
}
