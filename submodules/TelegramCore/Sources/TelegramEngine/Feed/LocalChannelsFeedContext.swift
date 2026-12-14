import Foundation
import Postbox
import SwiftSignalKit
import SGSimpleSettings

private let localFeedInitialPostsPerChannel = 10
/// The initial pass and later index changes share the same per-transaction content budget.
private let localFeedHistoryBatchSize = 32
/// The window the screen gets (the server feed's pages are this size too): the newest posts of the merged list,
/// grown by a page on Load older. The rows beyond it stay merged but unlisted, so the list never holds every
/// channel's every loaded post at once.
private let localFeedWindowPage = 100
/// Channel histories arrive one hole at a time: updates within this interval are merged into one window.
private let localFeedCoalesceInterval: Double = 0.4

/// Like exteraGram's FeedChannelRegistry, consider every locally listed broadcast subscription.
/// The editor needs just the directory. Only the selected feed follows cloud history and reads.
private func localChannelIndex(postbox: Postbox, filter: SGLocalFeedSettings?) -> Signal<ChatListPeerIndexUpdate, NoError> {
    let groups: Set<PeerGroupId> = filter?.includeArchived == false ? [.root] : [.root, Namespaces.PeerGroup.archive]
    return postbox.chatListPeerIndexUpdates(groupIds: groups, peerNamespace: Namespaces.Peer.CloudChannel, messageNamespace: filter == nil ? nil : Namespaces.Message.Cloud, includePeer: { peer in
        guard let channel = peer as? TelegramChannel, case .broadcast = channel.info, channel.participationStatus == .member else { return false }
        return filter?.includes(channel.id.toInt64()) ?? true
    })
}

func localFeedChannelChoices(postbox: Postbox) -> Signal<[(id: Int64, title: String, archived: Bool)], NoError> {
    return localChannelIndex(postbox: postbox, filter: nil)
    |> take(1)
    |> deliverOn(Queue())
    |> map { snapshot in
        snapshot.entries.sorted { $0.index > $1.index }.compactMap { entry in
            guard let channel = entry.peer as? TelegramChannel else { return nil }
            return (id: channel.id.toInt64(), title: channel.title, archived: entry.groupId != .root)
        }
    }
}

/// A snapshot for the channel editor. Its draft is stable while messages reorder the chat list.
public func localFeedChannelChoices(account: Account) -> Signal<[(id: Int64, title: String, archived: Bool)], NoError> {
    return localFeedChannelChoices(postbox: account.postbox)
}

private func isLocalFeedPost(text: String, media: [Media]) -> Bool {
    return (!text.isEmpty || !media.isEmpty) && !media.contains(where: { $0 is TelegramMediaAction })
}

private struct LocalFeedRecord {
    let id: Int32
    let message: FeedPageMessage?
    let isPost: Bool

    init(transaction: Transaction, id: MessageId) {
        self.id = id.id
        if let content = transaction.getMessageContent(id) {
            self.message = FeedPageMessage(id: id, timestamp: content.timestamp, groupingKey: content.groupingKey, isIncoming: !content.flags.intersection(.IsIncomingMask).isEmpty)
            self.isPost = isLocalFeedPost(text: content.text, media: content.media)
        } else {
            self.message = nil
            self.isPost = false
        }
    }
}

/// Only the continuous span above the last hole can enter the chronological merge. Randomly
/// fetched messages inside a gap still participate in the unread scan.
private struct LocalFeedHead {
    let history: [FeedPageMessage]
    let posts: [FeedPageMessage]
    let page: LocalFeedChannelPage

    init(transaction: Transaction, peerId: PeerId) {
        let namespace = Namespaces.Message.Cloud
        let hole = Int32(transaction.getHoles(peerId: peerId, namespace: namespace).last ?? 0)
        let ids = hole < Int32.max - 1 ? transaction.messageIdsInRange(peerId: peerId, namespace: namespace, range: (hole + 1) ... (Int32.max - 1), limit: localFeedInitialPostsPerChannel + 1, fromUpperBound: true) : []
        let records = ids.prefix(localFeedInitialPostsPerChannel).reversed().map { LocalFeedRecord(transaction: transaction, id: $0) }
        self.history = records.compactMap(\.message)
        self.posts = records.compactMap { $0.isPost ? $0.message : nil }
        var page = LocalFeedChannelPage(posts: self.posts, oldest: self.history.first?.position, hasOlder: hole != 0 || ids.count > localFeedInitialPostsPerChannel)
        // The lookup also covered any deleted IDs between the first record and the gap. A late
        // insert in that range belongs to this window, even if there are older holes below it.
        if ids.count <= localFeedInitialPostsPerChannel { page.lowerBound = hole + 1 }
        self.page = page
    }
}

/// Reads only the cloud IDs above the chat's read edge. Each transaction yields to other channels
/// and the rest of Postbox. Changes arriving during the scan are replayed against the final page.
private final class LocalFeedHistoryScan {
    private struct Batch {
        let holes: IndexSet?
        let messages: [LocalFeedRecord]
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
        let limit = localFeedHistoryBatchSize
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
            return Batch(holes: holes, messages: ids.map { LocalFeedRecord(transaction: transaction, id: $0) })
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

/// Extends a channel downwards on demand. Keep only IDs, dates and grouping information, so the
/// initial window and the unread scan stay at their original sizes while scrolling.
private final class LocalFeedOlderHistory {
    private struct Batch {
        let hole: Int32
        let records: [LocalFeedRecord]
        let oldest: EngineFeedPosition?
        let nextBound: Int32?
    }

    private let postbox: Postbox
    private let queue: Queue
    private let peerId: PeerId
    private let updated: () -> Void
    private let disposable = MetaDisposable()
    private(set) var waitingForHole: Int32?
    private var pendingIds = Set<MessageId>()
    private var needsHoles = false
    private var reload = false
    /// A refresh restores this lower bound. Only a page request may advance beyond it.
    private var requestedThrough: Int32
    private var wantsOlder = false
    private(set) var page: LocalFeedChannelPage
    private(set) var inFlight = false

    init(postbox: Postbox, queue: Queue, peerId: PeerId, page: LocalFeedChannelPage, updated: @escaping () -> Void) {
        self.postbox = postbox
        self.queue = queue
        self.peerId = peerId
        self.page = page
        self.requestedThrough = page.lowerBound
        self.updated = updated
    }

    deinit {
        self.disposable.dispose()
    }

    func refresh(ids: Set<MessageId>?, holesChanged: Bool) {
        if let ids {
            for id in ids where self.inFlight || id.id >= self.page.lowerBound {
                self.pendingIds.insert(id)
            }
        } else {
            self.reload = true
        }
        self.needsHoles = self.needsHoles || holesChanged
        if !self.inFlight && (self.reload || self.needsHoles || !self.pendingIds.isEmpty) {
            self.loadBatch()
        }
    }

    func loadOlder() -> Bool {
        guard !self.inFlight, self.waitingForHole == nil, self.page.hasOlder else { return false }
        self.wantsOlder = true
        self.loadBatch()
        return true
    }

    private var needsMore: Bool {
        return self.page.hasOlder && (self.wantsOlder || self.requestedThrough < self.page.lowerBound || self.page.oldest == nil)
    }

    private func loadBatch() {
        if self.reload {
            // Another Postbox connection has written without an ID delta. Rebuild the same range.
            self.reload = false
            self.pendingIds.removeAll()
            self.page = LocalFeedChannelPage(posts: [], oldest: nil, hasOlder: true)
        }
        let peerId = self.peerId
        let bound = self.page.lowerBound
        let oldest = self.page.oldest
        let target = self.requestedThrough < bound ? self.requestedThrough : 1
        let limit = localFeedHistoryBatchSize
        // Leave room for a replacement edge lookup if the oldest record was deleted.
        let changes = Array(self.pendingIds.prefix(limit - 1))
        let extend = changes.isEmpty && self.needsMore
        self.pendingIds.subtract(changes)
        self.needsHoles = false
        self.inFlight = true
        let batch = self.postbox.transaction { transaction -> Batch in
            let namespace = Namespaces.Message.Cloud
            let hole = Int32(transaction.getHoles(peerId: peerId, namespace: namespace).last ?? 0)
            let lower = max(target, hole + 1)
            var ids = changes
            var nextBound: Int32?
            if extend && lower < bound {
                ids = transaction.messageIdsInRange(peerId: peerId, namespace: namespace, range: lower ... (bound - 1), limit: limit + 1, fromUpperBound: true)
                if ids.count > limit {
                    ids.removeLast()
                    nextBound = ids.last?.id
                } else {
                    nextBound = lower
                }
            }
            let records = ids.map { LocalFeedRecord(transaction: transaction, id: $0) }
            var edge = oldest
            if extend {
                edge = records.last?.message?.position ?? oldest
            } else if bound > 1, bound < Int32.max, changes.contains(where: { $0.id >= bound && $0.id <= (oldest?.id ?? Int32.max) }) {
                // A deletion at the seam can leave a different photo of the same album at the
                // edge. Find the first surviving record, including service messages, by index.
                let first = transaction.messageIdsInRange(peerId: peerId, namespace: namespace, range: bound ... (Int32.max - 1), limit: 1).first
                edge = first.flatMap { LocalFeedRecord(transaction: transaction, id: $0).message?.position }
            }
            return Batch(hole: hole, records: records, oldest: edge, nextBound: nextBound)
        }
        self.disposable.set((batch |> deliverOn(self.queue)).start(next: { [weak self] batch in
            guard let self else { return }
            if batch.hole >= bound {
                // A new hole cut through an already displayed page. Restore it after the fill.
                self.reload = true
            } else {
                self.page.oldest = batch.oldest
                if let nextBound = batch.nextBound {
                    self.page.lowerBound = nextBound
                    if nextBound < self.requestedThrough {
                        self.requestedThrough = nextBound
                        self.wantsOlder = false
                    }
                }
                for record in batch.records where record.id >= self.page.lowerBound {
                    self.page.posts[record.id] = record.isPost ? record.message : nil
                }
            }
            let blocked = self.needsMore && self.page.lowerBound - 1 == batch.hole
            if self.reload || self.needsHoles || (self.needsMore && !blocked) || !self.pendingIds.isEmpty {
                self.loadBatch()
                return
            }
            self.waitingForHole = blocked ? batch.hole : nil
            self.inFlight = false
            self.updated()
        }))
    }
}

private final class LocalFeedChannel {
    var readState: CombinedPeerReadState?
    var newestKnownPosition: EngineFeedPosition?
    var head: LocalFeedHead?
    var scan: LocalFeedHistoryScan?
    var older: LocalFeedOlderHistory?

    var page: LocalFeedChannelPage? {
        return self.older?.page ?? self.head?.page
    }
}

/// One index subscription follows all selected channels. Local reads and merges are batched, and
/// only a gap reached by the reader is registered with Postbox. No channel is polled.
final class LocalChannelsFeedContextImpl: AddedFeedContextSource {
    private let queue: Queue
    private let workQueue = Queue()
    private let postbox: Postbox
    private let filter: SGLocalFeedSettings

    private var state: AddedFeedContext.State
    private let statePromise = Promise<AddedFeedContext.State>()

    private var windowSize = localFeedWindowPage
    private var nextPeer: PeerId?
    private var olderThan: EngineFeedPosition?
    private var hasCandidates = false
    private var markAllOnFirstList = false
    private var channels: [PeerId: LocalFeedChannel] = [:]
    private var pendingHeads = Set<PeerId>()
    private var loadingHeads = false
    private var activeHole: MessageId?
    private var hasReader = false
    private var countTimer: SwiftSignalKit.Timer?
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
    private let headsDisposable = MetaDisposable()
    private let holeDisposable = MetaDisposable()

    var stateSignal: Signal<AddedFeedContext.State, NoError> {
        return self.statePromise.get()
    }

    convenience init(queue: Queue, account: Account) {
        self.init(queue: queue, postbox: account.postbox, filter: SGLocalFeedSettings.load(accountId: account.id.int64))
    }

    init(queue: Queue, postbox: Postbox, filter: SGLocalFeedSettings) {
        self.queue = queue
        self.postbox = postbox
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
        self.headsDisposable.dispose()
        self.holeDisposable.dispose()
        self.countTimer?.invalidate()
        self.readTimer?.invalidate()
        self.coalesceTimer?.invalidate()
        // A category switch can tear down the source inside the read coalescing interval.
        self.commitRead()
    }

    private func pushState() {
        self.statePromise.set(.single(self.state))
    }

    private func subscribeChannels() {
        self.channelsDisposable.set((localChannelIndex(postbox: self.postbox, filter: self.filter)
        |> deliverOn(self.queue)).start(next: { [weak self] update in
            self?.applyIndex(update)
        }))
    }

    private func applyIndex(_ update: ChatListPeerIndexUpdate) {
        self.hasCandidates = true
        let removed = update.isReset ? Set(self.channels.keys).subtracting(update.entries.map(\.peer.id)) : update.removedPeerIds
        for peerId in removed {
            self.pendingHeads.remove(peerId)
            self.channels.removeValue(forKey: peerId)
            if self.activeHole?.peerId == peerId { self.trackHole(nil) }
        }
        var needsMerge = update.isReset || !removed.isEmpty
        for entry in update.entries {
            let peerId = entry.peer.id
            let channel = self.channels[peerId] ?? LocalFeedChannel()
            self.channels[peerId] = channel
            channel.readState = entry.readState
            channel.newestKnownPosition = entry.topMessage.map { EngineFeedPosition(date: $0.timestamp, peerId: peerId, id: $0.id.id) }
            if update.isReset { channel.scan = nil }
            let changes = entry.changedMessageIds
            channel.older?.refresh(ids: update.isReset ? nil : changes, holesChanged: entry.holesChanged)
            // A read, a pin or a draft can move a dialog without touching any post. Changes
            // below a full head only concern its unread scan and any wider page already loaded.
            let first = channel.head?.page.lowerBound ?? 1
            if update.isReset || channel.head == nil || entry.holesChanged || changes.contains(where: { $0.id >= first }) {
                self.pendingHeads.insert(peerId)
                needsMerge = true
            }
            if !update.isReset {
                self.updateStoredHistory(peerId: peerId, channel: channel, changes: changes, holesChanged: entry.holesChanged)
            }
        }
        if self.markAllOnFirstList {
            self.markAllOnFirstList = false
            self.markAllRead()
        }
        if needsMerge {
            self.mergeGeneration += 1
            self.loadHeads()
        }
        self.updateUnreadCount()
        self.pushState()
    }

    /// Read one small batch at a time. An index change arriving before delivery puts the peer
    /// back in pendingHeads, so an obsolete result cannot overwrite a removal or a fresh head.
    private func loadHeads() {
        guard !self.loadingHeads else { return }
        guard !self.pendingHeads.isEmpty else {
            self.postsUpdated()
            return
        }
        let peers = Array(self.pendingHeads.prefix(localFeedHistoryBatchSize / localFeedInitialPostsPerChannel))
        self.pendingHeads.subtract(peers)
        self.loadingHeads = true
        let batch = self.postbox.transaction { transaction in
            peers.map { ($0, LocalFeedHead(transaction: transaction, peerId: $0)) }
        }
        self.headsDisposable.set((batch |> deliverOn(self.queue)).start(next: { [weak self] heads in
            guard let self else { return }
            for (peerId, head) in heads {
                guard let channel = self.channels[peerId], !self.pendingHeads.contains(peerId) else { continue }
                // Preserve the bottom of a paged window when new posts push a quiet channel's
                // old edge out of its head. A second connection may have supplied no ID delta.
                if channel.older == nil, self.windowSize > localFeedWindowPage, let old = channel.head,
                   let bottom = self.state.entries.last?.position, let edge = head.page.frontier,
                   bottom < edge || (bottom == edge && head.history.first?.groupingKey != nil) {
                    channel.older = self.olderHistory(peerId: peerId, page: old.page)
                    channel.older?.refresh(ids: nil, holesChanged: true)
                }
                channel.head = head
                self.updateStoredHistory(peerId: peerId, channel: channel)
            }
            self.loadingHeads = false
            self.loadHeads()
        }))
    }

    private func updateStoredHistory(peerId: PeerId, channel: LocalFeedChannel, changes: Set<MessageId> = [], holesChanged: Bool = false) {
        guard channel.head?.page.hasOlder == true,
              let cloud = channel.readState?.states.first(where: { $0.0 == Namespaces.Message.Cloud })?.1,
              case let .idBased(readId, _, _, count, _) = cloud, count > 0, readId < Int32.max - 1 else {
            channel.scan = nil
            return
        }
        if channel.scan == nil || readId < (channel.scan?.chatReadId ?? 0) {
            channel.scan = LocalFeedHistoryScan(postbox: self.postbox, queue: self.queue, peerId: peerId, chatReadId: max(0, readId), updated: { [weak self] in
                self?.scheduleUnreadCount()
            })
        }
        channel.scan?.refresh(ids: changes, holesChanged: holesChanged)
    }

    /// Many scans can finish in the same turn. Recount the whole selection once for the burst.
    private func scheduleUnreadCount() {
        guard self.countTimer == nil else { return }
        let timer = SwiftSignalKit.Timer(timeout: 0.05, repeat: false, completion: { [weak self] in
            guard let self else { return }
            self.countTimer = nil
            let previous = self.state.unreadCount
            self.updateUnreadCount()
            if self.state.unreadCount != previous { self.pushState() }
        }, queue: self.queue)
        self.countTimer = timer
        timer.start()
    }

    private var unreadChannels: [LocalFeedUnreadChannel] {
        return self.channels.map { peerId, channel in
            let head = channel.head
            return LocalFeedUnreadChannel(peerId: peerId, readState: channel.readState, posts: head?.posts ?? [], history: head?.history ?? [], isHistoryComplete: head?.page.hasOlder == false, dialogPosition: channel.newestKnownPosition, hasNewerHole: head?.history.first == nil, storedHistory: channel.scan?.snapshot)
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
        if self.loadingHeads || !self.pendingHeads.isEmpty || self.channels.values.contains(where: { $0.older?.inFlight == true }) {
            // An older merge may already be running when a new range starts rebuilding.
            self.mergeGeneration += 1
            return
        }
        if self.state.isLoadingInitial || self.state.isLoadingOlder || self.coalesceTimer == nil {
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

    /// Only the channel bounding the chronological merge needs to advance.
    private func mergePosts() {
        self.mergeGeneration += 1
        let generation = self.mergeGeneration
        let pages = self.channels.values.compactMap(\.page)
        // A channel with only a hole has no date to place in the merge. Its missing head loads
        // independently of paging the dated ranges, so cached posts remain available offline.
        let undated = self.channels.compactMap { peerId, channel -> PeerId? in
            guard let page = channel.page, page.hasOlder, page.oldest == nil else { return nil }
            return peerId
        }.max()
        self.workQueue.async { [weak self] in
            let merged = localFeedWindow(pages)
            self?.queue.async {
                guard let self, self.mergeGeneration == generation else {
                    return
                }
                self.merged = merged.entries
                self.nextPeer = merged.nextPeer ?? undated
                // A whole page can be service events or the rest of an album. There would be no
                // new row for the list to reach, so continue until it grows or hits a real gap.
                let needsOlder = self.olderThan.map { bottom in
                    self.merged.last.map { $0.position >= bottom } ?? true
                } ?? false
                if (self.merged.isEmpty || needsOlder), self.extendHistory() {
                    return
                }
                self.updateHole()
                self.applyWindow(waitingForOlder: needsOlder && self.nextPeer != nil)
            }
        }
    }

    private func applyWindow(waitingForOlder: Bool = false) {
        // New posts at the top must not evict the reader's bottom row during an older load.
        if self.windowSize > localFeedWindowPage, self.merged.count > self.windowSize,
           let bottom = self.state.entries.last?.position, self.merged[self.windowSize - 1].position > bottom,
           let index = self.merged.firstIndex(where: { $0.position <= bottom }) {
            self.windowSize = index + 1
        }
        let entries = Array(self.merged.prefix(self.windowSize))
        let isFirstWindow = self.state.isLoadingInitial
        self.lastVisiblePosition = nil
        self.state.entries = entries
        self.state.isLoadingInitial = false
        self.state.isLoadingOlder = waitingForOlder
        if !waitingForOlder { self.olderThan = nil }
        self.state.isLoadingNewer = false
        self.state.hasError = false
        self.state.hasNewer = false
        self.state.hasOlder = self.merged.count > entries.count || self.nextPeer != nil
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
        self.state.isLoadingOlder = false
        self.olderThan = nil
        self.state.hasError = false
        self.pushState()
        self.windowSize = localFeedWindowPage
        self.nextPeer = nil
        self.trackHole(nil)
        self.mergeGeneration += 1
        for channel in self.channels.values {
            channel.older = nil
        }
        if self.hasCandidates {
            self.postsUpdated()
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
        self.windowSize = max(self.windowSize, self.state.entries.count + localFeedWindowPage)
        if self.merged.count > self.state.entries.count {
            self.applyWindow()
        } else {
            self.olderThan = self.state.entries.last?.position
            self.state.isLoadingOlder = true
            self.pushState()
            // A change to the older range may already be in flight. Its completion rechecks
            // the requested position just like a page fetched here.
            if !self.extendHistory() { self.postsUpdated() }
        }
    }

    private func olderHistory(peerId: PeerId, page: LocalFeedChannelPage) -> LocalFeedOlderHistory {
        return LocalFeedOlderHistory(postbox: self.postbox, queue: self.queue, peerId: peerId, page: page, updated: { [weak self] in
            self?.postsUpdated()
        })
    }

    private func extendHistory() -> Bool {
        guard let peerId = self.nextPeer, let channel = self.channels[peerId], let page = channel.page, page.hasOlder else { return false }
        if channel.older == nil {
            channel.older = self.olderHistory(peerId: peerId, page: page)
        }
        guard channel.older?.loadOlder() == true else { return false }
        self.mergeGeneration += 1
        return true
    }

    /// The badge can open the context before the screen is visited. Only a reader can request
    /// missing history, and only one gap may be registered across the entire selection.
    private func updateHole() {
        guard self.hasReader else { return }
        let waiting = self.channels.compactMap { peerId, channel -> MessageId? in
            // With no continuous head, the initial lookup already reached the gap. Don't wait
            // for the reader to exhaust the other channels before asking for this one's top.
            let id: Int32
            if let hole = channel.older?.waitingForHole {
                id = hole
            } else if let head = channel.head, head.history.isEmpty, head.page.hasOlder {
                id = head.page.lowerBound - 1
            } else {
                return nil
            }
            return MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: id)
        }
        if let active = self.activeHole, waiting.contains(active) { return }
        self.trackHole(waiting.first(where: { $0.peerId == self.nextPeer }) ?? waiting.max())
    }

    private func trackHole(_ anchor: MessageId?) {
        guard self.activeHole != anchor else { return }
        self.activeHole = anchor
        self.holeDisposable.set(nil)
        guard let anchor else { return }
        self.holeDisposable.set(self.postbox.trackMessageHistoryHole(at: anchor))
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
        self.hasReader = true
        self.updateHole()
    }

    func suspendHistoryLoading() {
        self.hasReader = false
        self.trackHole(nil)
    }

    func markRead(upTo position: EngineFeedPosition) {
        guard self.hasReader else { return }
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
