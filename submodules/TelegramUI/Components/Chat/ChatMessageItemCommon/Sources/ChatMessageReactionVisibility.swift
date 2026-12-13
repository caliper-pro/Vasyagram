import TelegramCore
import SGSimpleSettings

/// Presentation only: keep server reactions and Saved Messages tags intact.
public func sgShouldHideMessageReactions(accountPeerId: EnginePeer.Id, message: EngineRawMessage) -> Bool {
    if message.id.peerId == accountPeerId || message.areReactionsTags(accountPeerId: accountPeerId) {
        return false
    }
    if message.id.peerId.namespace == Namespaces.Peer.CloudUser {
        return SGExteraSettings.hideReactionsInPrivateChats
    }
    if message.id.peerId.namespace == Namespaces.Peer.CloudGroup {
        return SGExteraSettings.hideReactionsInGroups
    }
    if let channel = message.peers[message.id.peerId] as? TelegramChannel {
        switch channel.info {
        case .group:
            return SGExteraSettings.hideReactionsInGroups
        case .broadcast:
            return SGExteraSettings.hideReactionsInChannels
        }
    }
    return false
}

public func sgVisibleMessageReactions(accountPeerId: EnginePeer.Id, message: EngineRawMessage) -> ReactionsMessageAttribute? {
    if sgShouldHideMessageReactions(accountPeerId: accountPeerId, message: message) {
        return nil
    }
    return mergedMessageReactions(attributes: message.attributes, isTags: message.areReactionsTags(accountPeerId: accountPeerId))
}

public func sgVisibleMessageReactionsAndPeers(accountPeerId: EnginePeer.Id, accountPeer: EnginePeer?, message: EngineRawMessage) -> (reactions: [MessageReaction], peers: [(MessageReaction.Reaction, EnginePeer)]) {
    if sgShouldHideMessageReactions(accountPeerId: accountPeerId, message: message) {
        return ([], [])
    }
    return mergedMessageReactionsAndPeers(accountPeerId: accountPeerId, accountPeer: accountPeer, message: message)
}
