import Foundation
import Postbox
import SwiftSignalKit
import SGSimpleSettings

/// How many channels the local feed follows (the most recently active ones), and how many of each one's latest
/// posts it shows: the first window, each Load older step, and the most it ever asks for.
private let localFeedChannelLimit = 40
private let localFeedInitialPostsPerChannel = 10
private let localFeedPostsPerChannelStep = 10
private let localFeedMaxPostsPerChannel = 60
/// The window the screen gets (the server feed's pages are this size too): the newest posts of the merged list,
/// grown by a page on Load older. The rows beyond it stay merged but unlisted, so the list never holds every
/// channel's every loaded post at once.
private let localFeedWindowPage = 100
/// Channel histories arrive one hole at a time: updates within this interval are merged into one window.
private let localFeedCoalesceInterval: Double = 0.4

private struct LocalChannelCandidate: Equatable {
    let index: ChatListIndex
    let channel: TelegramChannel
    let archived: Bool
    let readState: CombinedPeerReadState?
    let newestKnownPosition: EngineFeedPosition?

    static func == (lhs: LocalChannelCandidate, rhs: LocalChannelCandidate) -> Bool {
        return lhs.index == rhs.index && lhs.channel.id == rhs.channel.id && lhs.channel.title == rhs.channel.title && lhs.archived == rhs.archived && lhs.readState == rhs.readState && lhs.newestKnownPosition == rhs.newestKnownPosition
    }
}

/// The picker and the feed use the same candidate lists. Filter before imposing the 40-channel budget.
private func localChannelCandidates(postbox: Postbox, accountPeerId: PeerId, queue: Queue, includeArchived: Bool) -> Signal<[LocalChannelCandidate], NoError> {
    let groupIds: [PeerGroupId] = includeArchived ? [.root, Namespaces.PeerGroup.archive] : [.root]
    let lists = groupIds.map { groupId -> Signal<[LocalChannelCandidate], NoError> in
        return postbox.tailChatListView(groupId: groupId, filterPredicate: nil, count: 500, summaryComponents: ChatListEntrySummaryComponents(), extractCachedData: nil, accountPeerId: accountPeerId)
        |> map { view, _ in
            var result: [LocalChannelCandidate] = []
            for entry in view.entries {
                if case let .MessageEntry(data) = entry, let channel = data.renderedPeer.peer as? TelegramChannel, case .broadcast = channel.info, channel.participationStatus == .member {
                    // The sorting index can represent a draft, even when the dialog has no messages.
                    let newest = data.messages.compactMap { message -> EngineFeedPosition? in
                        guard message.id.peerId == channel.id, message.id.namespace == Namespaces.Message.Cloud, message.id.id > 0 else { return nil }
                        return EngineFeedPosition(date: message.timestamp, peerId: channel.id, id: message.id.id)
                    }.max()
                    result.append(LocalChannelCandidate(index: data.index, channel: channel, archived: groupId != .root, readState: data.readState?.state, newestKnownPosition: newest))
                }
            }
            return result
        }
    }
    return combineLatest(queue: queue, lists)
    |> map { groups in
        var seen = Set<PeerId>()
        return groups.flatMap { $0 }.sorted { $0.index > $1.index }.filter { seen.insert($0.channel.id).inserted }
    }
    |> distinctUntilChanged(isEqual: { lhs, rhs in
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).allSatisfy { $0.0 == $0.1 }
    })
}

public func localFeedChannelChoices(account: Account) -> Signal<[(id: Int64, title: String, archived: Bool)], NoError> {
    return localChannelCandidates(postbox: account.postbox, accountPeerId: account.peerId, queue: Queue(), includeArchived: true)
    |> map { channels in
        channels.map { (id: $0.channel.id.toInt64(), title: $0.channel.title, archived: $0.archived) }
    }
}

private func isLocalFeedPost(text: String, media: [Media]) -> Bool {
    return (!text.isEmpty || !media.isEmpty) && !media.contains(where: { $0 is TelegramMediaAction })
}

/// Reads only the cloud IDs above the chat's read edge. Each transaction yields to other channels
/// and the rest of Postbox. Changes arriving during the scan are replayed against the final page.
private final class LocalFeedHistoryScan {
    private struct Batch {
        let holes: IndexSet?
        let messages: [(id: Int32, message: FeedPageMessage?, isPost: Bool)]
    }

    private let postbox: Postbox
    private let queue: Queue
    private let peerId: PeerId
    private let updated: () -> Void
    private let disposable = MetaDisposable()
    private let history = LocalFeedStoredHistory()
    let chatReadId: Int32
    private var nextId: Int32?
    private var pendingIds = Set<MessageId>()
    private var needsHoles = true
    private var inFlight = false

    var snapshot: LocalFeedStoredHistory? {
        return self.nextId == nil ? self.history : nil
    }

    init(postbox: Postbox, queue: Queue, peerId: PeerId, chatReadId: Int32, updated: @escaping () -> Void) {
        self.postbox = postbox
        self.queue = queue
        self.peerId = peerId
        self.chatReadId = chatReadId
        self.nextId = chatReadId + 1
        self.updated = updated
    }

    deinit {
        self.disposable.dispose()
    }

    func refresh(ids: Set<MessageId>, holesChanged: Bool) {
        for id in ids where id.id > self.chatReadId { self.pendingIds.insert(id) }
        self.needsHoles = self.needsHoles || holesChanged
        if !self.inFlight && (self.nextId != nil || !self.pendingIds.isEmpty || self.needsHoles) {
            self.loadBatch()
        }
    }

    private func loadBatch() {
        let limit = 32
        let peerId = self.peerId
        let nextId = self.nextId
        let changes = nextId == nil ? Array(self.pendingIds.prefix(limit)) : []
        self.pendingIds.subtract(changes)
        let loadHoles = self.needsHoles
        self.needsHoles = false
        self.inFlight = true
        let batch = self.postbox.transaction { transaction -> Batch in
            let namespace = Namespaces.Message.Cloud
            let holes = loadHoles ? transaction.getHoles(peerId: peerId, namespace: namespace) : nil
            let ids = nextId.map { transaction.messageIdsInRange(peerId: peerId, namespace: namespace, range: $0 ... (Int32.max - 1), limit: limit) } ?? changes
            return Batch(holes: holes, messages: ids.map { id in
                guard let content = transaction.getMessageContent(id) else { return (id.id, nil, false) }
                let message = FeedPageMessage(id: id, timestamp: content.timestamp, groupingKey: content.groupingKey, isIncoming: !content.flags.intersection(.IsIncomingMask).isEmpty)
                return (id.id, message, isLocalFeedPost(text: content.text, media: content.media))
            })
        }
        self.disposable.set((batch |> deliverOn(self.queue)).start(next: { [weak self] batch in
            guard let self else { return }
            if let holes = batch.holes { self.history.updateHoles(holes) }
            for item in batch.messages {
                self.history.update(id: item.id, message: item.message, isPost: item.isPost)
            }
            if nextId != nil {
                if batch.messages.count == limit, let last = batch.messages.last, last.id < Int32.max - 1 {
                    self.nextId = last.id + 1
                } else {
                    self.nextId = nil
                }
            }
            self.inFlight = false
            if self.nextId != nil || !self.pendingIds.isEmpty || self.needsHoles {
                self.loadBatch()
            } else {
                self.updated()
            }
        }))
    }
}

/// One followed channel's latest posts.
private final class LocalFeedChannel {
    let disposable = MetaDisposable()
    var scan: LocalFeedHistoryScan?
    /// Nil until its history view first arrives.
    var posts: [FeedPageMessage]?
    /// Preserve the complete ID range before filtering out non-posts.
    var history: [FeedPageMessage] = []
    var hasNewerHole = true
    /// The view reaches the channel's first post: nothing older is left to load.
    var isExhausted = false
}

/// The Added feed built on the device, without the server's feed: the latest posts of the subscribed broadcast
/// channels (the chat list's, main and archived), merged by date, newest first. Each channel's history is a plain
/// Postbox view: its holes are filled with `messages.getHistory`, but the channel is never polled (these are the
/// chat list's channels, whose new posts arrive as the chat list's do), so 40 channels cost the server nothing
/// while the feed is open. "Older" asks every channel for more of its posts; there is never anything "newer" than
/// the window, which is live.
final class LocalChannelsFeedContextImpl: AddedFeedContextSource {
    private let queue: Queue
    /// The chat lists' flattening and the posts' merge run here, off `queue` (the main queue).
    private let workQueue = Queue()
    private let postbox: Postbox
    private let accountPeerId: PeerId
    private let filter: SGLocalFeedSettings

    private var state: AddedFeedContext.State
    private let statePromise = Promise<AddedFeedContext.State>()

    private var postsPerChannel = localFeedInitialPostsPerChannel
    private var windowSize = localFeedWindowPage
    private var candidates: [LocalChannelCandidate] = []
    private var hasCandidates = false
    private var markAllOnFirstList = false
    private var channels: [PeerId: LocalFeedChannel] = [:]
    private var merged: [EngineFeedEntry] = []
    private var mergeGeneration = 0
    private var hasPendingPosts = false
    private var coalesceTimer: SwiftSignalKit.Timer?
    private var hasReadState = false
    private var readState: FeedReadState?
    private var pendingReadState: FeedReadState?
    private var lastVisiblePosition: EngineFeedPosition?
    private var readTimer: SwiftSignalKit.Timer?

    private let readStateDisposable = MetaDisposable()
    private let channelsDisposable = MetaDisposable()

    var stateSignal: Signal<AddedFeedContext.State, NoError> {
        return self.statePromise.get()
    }

    convenience init(queue: Queue, account: Account) {
        self.init(queue: queue, postbox: account.postbox, accountPeerId: account.peerId, filter: SGLocalFeedSettings.load(accountId: account.id.int64))
    }

    init(queue: Queue, postbox: Postbox, accountPeerId: PeerId, filter: SGLocalFeedSettings) {
        self.queue = queue
        self.postbox = postbox
        self.accountPeerId = accountPeerId
        self.filter = filter
        self.state = AddedFeedContext.State(entries: [], hasNewer: false, hasOlder: true, readMaxPosition: nil, newestKnownPosition: nil, isLoadingInitial: true, isLoadingNewer: false, isLoadingOlder: false, hasError: false, windowGeneration: 0, windowAnchor: .readMark, windowReadMarkPosition: nil)
        self.pushState()

        // The read mark first: the first window opens at it.
        let readStateKey = PostboxViewKey.cachedItem(feedReadStateEntryId(filterId: self.filter.readFilterId))
        self.readStateDisposable.set((postbox.combinedView(keys: [readStateKey])
        |> deliverOn(queue)).start(next: { [weak self] views in
            guard let self else {
                return
            }
            if let cached = (views.views[readStateKey] as? CachedItemView)?.value?.get(FeedReadState.self),
               let updated = updatedFeedReadState(current: self.readState, maxPosition: cached.maxPosition, channelReadIds: cached.channelReadIds ?? []) {
                self.readState = updated
            }
            self.updateUnreadCount()
            if !self.hasReadState {
                self.hasReadState = true
                self.state.windowReadMarkPosition = self.state.readMaxPosition
                self.subscribeChannels()
            }
            self.pushState()
        }))
    }

    deinit {
        self.readStateDisposable.dispose()
        self.channelsDisposable.dispose()
        for channel in self.channels.values {
            channel.disposable.dispose()
        }
        self.readTimer?.invalidate()
        self.coalesceTimer?.invalidate()
        // A category switch can tear down the source inside the read coalescing interval.
        self.commitRead()
    }

    private func pushState() {
        self.statePromise.set(.single(self.state))
    }

    /// The subscribed broadcast channels, most recently active first, from the main and archived chat lists.
    private func subscribeChannels() {
        let filter = self.filter
        let channels = localChannelCandidates(postbox: self.postbox, accountPeerId: self.accountPeerId, queue: self.workQueue, includeArchived: filter.includeArchived)
        |> map { candidates -> [LocalChannelCandidate] in
            candidates.filter { filter.includes($0.channel.id.toInt64()) }.prefix(localFeedChannelLimit).map { $0 }
        }
        |> distinctUntilChanged
        self.channelsDisposable.set((channels
        |> deliverOn(self.queue)).start(next: { [weak self] candidates in
            guard let self else {
                return
            }
            let membershipChanged = !self.hasCandidates || Set(candidates.map(\.channel.id)) != Set(self.channels.keys)
            self.candidates = candidates
            self.hasCandidates = true
            if membershipChanged {
                self.updateChannelSubscriptions(resubscribe: false)
            }
            for candidate in candidates {
                self.updateStoredHistory(candidate: candidate)
            }
            if self.markAllOnFirstList {
                self.markAllOnFirstList = false
                self.markAllRead()
            }
            // A read in a chat changes the badge even when neither its posts nor its rank changed.
            self.updateUnreadCount()
            self.pushState()
        }))
    }

    /// Follows each candidate: a channel that leaves the list is dropped and one that joins it is
    /// added, the others keep their views (a reorder changes nothing). `resubscribe` re-opens every view, for a
    /// new `postsPerChannel`.
    private func updateChannelSubscriptions(resubscribe: Bool) {
        let ids = Set(self.candidates.map(\.channel.id))
        // A merge already on the work queue can still contain a channel we just dropped.
        self.mergeGeneration += 1
        for (peerId, channel) in self.channels where !ids.contains(peerId) || resubscribe {
            channel.disposable.dispose()
            self.channels.removeValue(forKey: peerId)
        }
        for peerId in ids where self.channels[peerId] == nil {
            let channel = LocalFeedChannel()
            self.channels[peerId] = channel
            channel.disposable.set((self.channelPosts(peerId: peerId, count: self.postsPerChannel)
            |> deliverOn(self.queue)).start(next: { [weak self, weak channel] posts, history, isExhausted, hasNewerHole, changes, holesChanged in
                guard let self, let channel else {
                    return
                }
                let windowChanged = channel.posts != posts || channel.history != history || channel.isExhausted != isExhausted || channel.hasNewerHole != hasNewerHole
                channel.posts = posts
                channel.history = history
                channel.isExhausted = isExhausted
                channel.hasNewerHole = hasNewerHole
                if changes == nil { channel.scan = nil }
                if let candidate = self.candidates.first(where: { $0.channel.id == peerId }) {
                    self.updateStoredHistory(candidate: candidate, changes: changes ?? [], holesChanged: holesChanged)
                }
                if windowChanged || changes == nil || history.contains(where: { changes?.contains($0.id) == true }) {
                    self.postsUpdated()
                }
            }))
        }
        self.postsUpdated()
    }

    /// A channel's latest `count` posts, newest last, and whether they reach its first post.
    private func channelPosts(peerId: PeerId, count: Int) -> Signal<([FeedPageMessage], [FeedPageMessage], Bool, Bool, Set<MessageId>?, Bool), NoError> {
        return self.postbox.aroundMessageHistoryViewForLocation(.peer(peerId: peerId, threadId: nil), anchor: .upperBound, ignoreMessagesInTimestampRange: nil, ignoreMessageIds: Set(), count: count, fixedCombinedReadStates: nil, topTaggedMessageIdNamespaces: [Namespaces.Message.Cloud], tag: nil, appendMessagesFromTheSameGroup: true, namespaces: .not(Namespaces.Message.allNonRegular), orderStatistics: [], additionalData: [.historyChanges(peerId: peerId, namespace: Namespaces.Message.Cloud)])
        |> map { view, update, _ -> ([FeedPageMessage], [FeedPageMessage], Bool, Bool, Set<MessageId>?, Bool) in
            var result: [FeedPageMessage] = []
            var history: [FeedPageMessage] = []
            for entry in view.entries {
                let message = entry.message
                guard message.id.namespace == Namespaces.Message.Cloud, message.id.id > 0 else {
                    continue
                }
                let isIncoming = !message.flags.intersection(.IsIncomingMask).isEmpty
                let feedMessage = FeedPageMessage(id: message.id, timestamp: message.timestamp, groupingKey: message.groupingKey, isIncoming: isIncoming)
                history.append(feedMessage)
                if isLocalFeedPost(text: message.text, media: message.media) {
                    result.append(feedMessage)
                }
            }
            var changes: Set<MessageId>?
            for data in view.additionalData {
                if case let .historyChanges(_, _, ids) = data { changes = ids }
            }
            // In an upper-bound view a short page can still be waiting for older history.
            let isExhausted = view.earlierId == nil && !view.hasHolesInRange
            return (result, history, isExhausted, view.isLoading || view.holeLater || view.laterId != nil, changes, update == .FillHole)
        }
    }

    private func updateStoredHistory(candidate: LocalChannelCandidate, changes: Set<MessageId> = [], holesChanged: Bool = false) {
        let peerId = candidate.channel.id
        guard let channel = self.channels[peerId], channel.posts != nil else { return }
        guard !channel.isExhausted || channel.hasNewerHole,
              let cloud = candidate.readState?.states.first(where: { $0.0 == Namespaces.Message.Cloud })?.1,
              case let .idBased(readId, _, _, count, _) = cloud, count > 0, readId < Int32.max - 1 else {
            channel.scan = nil
            return
        }
        if channel.scan == nil || readId < (channel.scan?.chatReadId ?? 0) {
            channel.scan = LocalFeedHistoryScan(postbox: self.postbox, queue: self.queue, peerId: peerId, chatReadId: max(0, readId), updated: { [weak self] in
                guard let self else { return }
                let previous = self.state.unreadCount
                self.updateUnreadCount()
                if self.state.unreadCount != previous { self.pushState() }
            })
        }
        channel.scan?.refresh(ids: changes, holesChanged: holesChanged)
    }

    // Keep dialog metadata independently of history subscriptions, including while widening the window.
    private var unreadChannels: [LocalFeedUnreadChannel] {
        return self.candidates.map { candidate in
            let peerId = candidate.channel.id
            let channel = self.channels[peerId]
            let hasNewerHole = channel?.hasNewerHole ?? true
            return LocalFeedUnreadChannel(peerId: peerId, readState: candidate.readState, posts: channel?.posts ?? [], history: channel?.history ?? [], isHistoryComplete: channel?.isExhausted == true && !hasNewerHole, dialogPosition: candidate.newestKnownPosition, hasNewerHole: hasNewerHole, storedHistory: channel?.scan?.snapshot)
        }
    }

    private func updateUnreadCount() {
        let channels = self.unreadChannels
        self.state.readMaxPosition = self.readState?.maxPosition
        self.state.newestKnownPosition = channels.compactMap(\.newestKnownPosition).max()
        self.state.unreadCount = localFeedUnreadPostCount(channels: channels, readPosition: self.state.readMaxPosition, readIdsByPeer: self.readState?.readIdsByPeer ?? [:])
    }

    /// The first window goes out once every channel has answered; while channel histories keep arriving, later
    /// ones are merged a few times a second at most.
    private func postsUpdated() {
        if self.channels.values.contains(where: { $0.posts == nil }) {
            return
        }
        if self.state.isLoadingInitial || self.coalesceTimer == nil {
            self.mergePosts()
            self.coalesceTimer?.invalidate()
            let timer = SwiftSignalKit.Timer(timeout: localFeedCoalesceInterval, repeat: false, completion: { [weak self] in
                guard let self else {
                    return
                }
                self.coalesceTimer = nil
                if self.hasPendingPosts {
                    self.hasPendingPosts = false
                    self.postsUpdated()
                }
            }, queue: self.queue)
            self.coalesceTimer = timer
            timer.start()
        } else {
            self.hasPendingPosts = true
        }
    }

    /// Merges the channels' posts on `workQueue`, down to the frontier: the newest of the oldest posts loaded from
    /// each channel that has older ones left. Below it a busier channel's posts are not loaded yet, so listing
    /// a quieter one's there would put them out of order (and Load older would insert rows above them).
    private func mergePosts() {
        self.mergeGeneration += 1
        let generation = self.mergeGeneration
        let lists = self.channels.values.map { ($0.posts ?? [], $0.isExhausted) }
        self.workQueue.async { [weak self] in
            func position(_ message: FeedPageMessage) -> EngineFeedPosition {
                return EngineFeedPosition(date: message.timestamp, peerId: message.id.peerId, id: message.id.id)
            }
            var frontier: EngineFeedPosition?
            for (posts, isExhausted) in lists where !isExhausted {
                if let oldest = posts.map(position).min(), frontier.flatMap({ oldest <= $0 }) != true {
                    frontier = oldest
                }
            }
            var messages = lists.flatMap { $0.0 }
            if let frontier {
                messages = messages.filter { position($0) >= frontier }
            }
            let newestFirst = messages.sorted(by: { position($0) > position($1) })
            let merged = groupFeedMessages(newestFirst).sorted(by: { $0.position > $1.position })
            self?.queue.async {
                guard let self, self.mergeGeneration == generation else {
                    return
                }
                self.merged = merged
                self.applyWindow()
            }
        }
    }

    private func applyWindow() {
        let entries = Array(self.merged.prefix(self.windowSize))
        let isFirstWindow = self.state.isLoadingInitial
        self.lastVisiblePosition = nil
        self.state.entries = entries
        self.state.isLoadingInitial = false
        self.state.isLoadingOlder = false
        self.state.isLoadingNewer = false
        self.state.hasError = false
        self.state.hasNewer = false
        self.state.hasOlder = !entries.isEmpty && (self.merged.count > entries.count || self.postsPerChannel < localFeedMaxPostsPerChannel)
        self.updateUnreadCount()
        if isFirstWindow {
            self.state.windowGeneration += 1
            self.state.windowAnchor = .readMark
            self.state.windowReadMarkPosition = self.state.readMaxPosition
        }
        self.pushState()
    }

    func loadInitial() {
        self.state.isLoadingInitial = true
        self.state.hasError = false
        self.pushState()
        self.postsPerChannel = localFeedInitialPostsPerChannel
        self.windowSize = localFeedWindowPage
        if self.hasReadState {
            self.updateChannelSubscriptions(resubscribe: true)
        }
    }

    /// The window is live: a pull only shows its refresh and ends.
    func loadNewer(force: Bool) {
        guard !self.state.isLoadingInitial, !self.state.isLoadingNewer else {
            return
        }
        self.state.isLoadingNewer = true
        self.pushState()
        self.queue.after(0.35, { [weak self] in
            guard let self, self.state.isLoadingNewer else {
                return
            }
            self.state.isLoadingNewer = false
            self.pushState()
        })
    }

    func loadOlder() {
        guard !self.state.isLoadingInitial, !self.state.isLoadingOlder, self.state.hasOlder else {
            return
        }
        self.windowSize += localFeedWindowPage
        if self.merged.count >= self.windowSize || self.postsPerChannel >= localFeedMaxPostsPerChannel {
            // Enough is merged already, or the channels are exhausted: just widen the window.
            self.state.isLoadingOlder = true
            self.pushState()
            self.applyWindow()
        } else {
            self.postsPerChannel = min(localFeedMaxPostsPerChannel, self.postsPerChannel + localFeedPostsPerChannelStep)
            self.state.isLoadingOlder = true
            self.pushState()
            self.updateChannelSubscriptions(resubscribe: true)
        }
    }

    func jumpToNewest(completion: @escaping (Bool) -> Void) {
        self.state.windowGeneration += 1
        self.state.windowAnchor = .top
        self.state.windowReadMarkPosition = nil
        self.state.hasNewer = false
        self.pushState()
        completion(true)
    }

    func revalidate() {
    }

    func markRead(upTo position: EngineFeedPosition) {
        // A new post can sort below the current mark in the same second. Its channel id can
        // still advance without moving the global position backwards. Recheck after each merge.
        if let current = self.state.readMaxPosition, position.date < current.date { return }
        guard position != self.lastVisiblePosition else { return }
        self.lastVisiblePosition = position
        self.recordRead(position: position, channels: self.unreadChannels, markAll: false)
    }

    func markAllRead() {
        guard self.hasCandidates else {
            self.markAllOnFirstList = true
            return
        }
        let channels = self.unreadChannels
        self.recordRead(position: channels.compactMap(\.newestKnownPosition).max(), channels: channels, markAll: true)
    }

    private func recordRead(position: EngineFeedPosition?, channels: [LocalFeedUnreadChannel], markAll: Bool) {
        let ids = channels.compactMap { $0.readId(upTo: position, markAll: markAll) }
        guard let updated = updatedFeedReadState(current: self.readState, maxPosition: position, channelReadIds: ids) else { return }
        self.readState = updated
        self.pendingReadState = updated
        self.updateUnreadCount()
        self.pushState()
        if markAll {
            self.readTimer?.invalidate()
            self.readTimer = nil
            self.commitRead()
        } else if self.readTimer == nil {
            let timer = SwiftSignalKit.Timer(timeout: 0.5, repeat: false, completion: { [weak self] in
                guard let self else {
                    return
                }
                self.readTimer = nil
                self.commitRead()
            }, queue: self.queue)
            self.readTimer = timer
            timer.start()
        }
    }

    private func commitRead() {
        guard let pending = self.pendingReadState else { return }
        self.pendingReadState = nil
        let filterId = self.filter.readFilterId
        // The transaction belongs to this category even when its screen has already been replaced.
        let _ = self.postbox.transaction { transaction -> Void in
            applyFeedReadState(transaction: transaction, filterId: filterId, maxPosition: pending.maxPosition, channelReadIds: pending.channelReadIds ?? [])
        }.start()
    }
}
