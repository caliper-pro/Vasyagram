import Foundation
import SGSimpleSettings
internal import TelegramApi
import Postbox
import SwiftSignalKit
import MtProtoKit

private typealias SignalKitTimer = SwiftSignalKit.Timer


private final class AccountPresenceManagerImpl {
    private let queue: Queue
    private let network: Network
    let isPerformingUpdate = ValuePromise<Bool>(false, ignoreRepeated: true)
    
    private var shouldKeepOnlinePresenceDisposable: Disposable?
    private let currentRequestDisposable = MetaDisposable()
    private var onlineTimer: SignalKitTimer?
    private var privacyObserver: NSObjectProtocol?
    private var sentObserver: NSObjectProtocol?
    
    private var wasOnline: Bool = false
    private var requestedOnline: Bool?
    
    init(queue: Queue, shouldKeepOnlinePresence: Signal<Bool, NoError>, network: Network) {
        self.queue = queue
        self.network = network
        self.sentObserver = NotificationCenter.default.addObserver(forName: SGPrivacySettings.messageSent, object: nil, queue: nil) { [weak self] note in
            guard let self, let source = note.object as? Network, source === self.network else { return }
            self.queue.async { [weak self] in
                guard let self, SGPrivacySettings.hideOnlineAfterSend else { return }
                // A send can update server presence even when our last explicit
                // request was offline. Bypass the offline-request deduplication.
                self.updatePresence(self.wasOnline, forceOffline: true)
            }
        }
        self.privacyObserver = NotificationCenter.default.addObserver(forName: SGPrivacySettings.changed, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { [weak self] in
                guard let self = self else { return }
                self.updatePresence(self.wasOnline)
            }
        }
        
        self.shouldKeepOnlinePresenceDisposable = (shouldKeepOnlinePresence
        |> distinctUntilChanged
        |> deliverOn(self.queue)).start(next: { [weak self] value in
            guard let `self` = self else {
                return
            }
            if self.wasOnline != value {
                self.wasOnline = value
                self.updatePresence(value)
            }
        })
    }
    
    deinit {
        assert(self.queue.isCurrent())
        self.shouldKeepOnlinePresenceDisposable?.dispose()
        self.currentRequestDisposable.dispose()
        self.onlineTimer?.invalidate()
        if let observer = self.privacyObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = self.sentObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }
    
    private func updatePresence(_ isOnline: Bool, forceOffline: Bool = false) {
        let isOnline = isOnline && !SGPrivacySettings.hideOnline && !forceOffline
        let request: Signal<Api.Bool, MTRpcError>
        self.onlineTimer?.invalidate()
        self.onlineTimer = nil
        // Do not keep updating "last seen" with periodic offline requests in ghost mode.
        if !isOnline && self.requestedOnline == false && !forceOffline {
            return
        }
        self.requestedOnline = isOnline
        if isOnline {
            let timer = SignalKitTimer(timeout: 30.0, repeat: false, completion: { [weak self] in
                guard let strongSelf = self else {
                    return
                }
                strongSelf.updatePresence(true)
            }, queue: self.queue)
            self.onlineTimer = timer
            timer.start()
            request = self.network.request(Api.functions.account.updateStatus(offline: .boolFalse))
        } else {
            self.onlineTimer?.invalidate()
            self.onlineTimer = nil
            request = self.network.request(Api.functions.account.updateStatus(offline: .boolTrue))
        }
        self.isPerformingUpdate.set(true)
        self.currentRequestDisposable.set((request
        |> `catch` { _ -> Signal<Api.Bool, NoError> in
            return .single(.boolFalse)
        }
        |> deliverOn(self.queue)).start(completed: { [weak self] in
            guard let strongSelf = self else {
                return
            }
            strongSelf.isPerformingUpdate.set(false)
        }))
    }
}

final class AccountPresenceManager {
    private let queue = Queue()
    private let impl: QueueLocalObject<AccountPresenceManagerImpl>
    
    init(shouldKeepOnlinePresence: Signal<Bool, NoError>, network: Network) {
        let queue = self.queue
        self.impl = QueueLocalObject(queue: self.queue, generate: {
            return AccountPresenceManagerImpl(queue: queue, shouldKeepOnlinePresence: shouldKeepOnlinePresence, network: network)
        })
    }
    
    func isPerformingUpdate() -> Signal<Bool, NoError> {
        return Signal { subscriber in
            let disposable = MetaDisposable()
            self.impl.with { impl in
                disposable.set(impl.isPerformingUpdate.get().start(next: { value in
                    subscriber.putNext(value)
                }))
            }
            return disposable
        }
    }
}
