import Foundation
import MtProtoKit
import Postbox
import SwiftSignalKit
internal import TelegramApi

/// A short-lived Takeout restricted to Telegram's supplemental JSON file. Its id stays in Core.
public final class AccountExportTakeout {
    public enum Start {
        case ready(AccountExportTakeout)
        case delayed(Int32)
        case unavailable
    }

    public enum Part {
        case bytes(Data)
        case tooLarge
        case unavailable
    }

    private let network: Network
    private let id: Int64
    private let closed = Atomic(value: false)

    fileprivate init(network: Network, id: Int64) {
        self.network = network
        self.id = id
    }

    deinit {
        self.cancel()
    }

    // SwiftTL skips generic functions. Prefix the serialized query with invokeWithTakeout#aca9fd2e
    // and retain the inner response parser and metadata (no takeout id in the description).
    private func wrapped<T>(_ query: (FunctionDescription, Buffer, DeserializeFunctionResponse<T>)) -> (FunctionDescription, Buffer, DeserializeFunctionResponse<T>) {
        let payload = Buffer()
        payload.appendInt32(Int32(bitPattern: 0xaca9fd2e))
        payload.appendInt64(self.id)
        query.1.makeData().withUnsafeBytes { bytes in
            if let base = bytes.baseAddress { payload.appendBytes(base, length: UInt(bytes.count)) }
        }
        return (query.0, payload, query.2)
    }

    /// Read sequential, aligned chunks. An empty file is distinct from an interrupted download.
    public func part(offset: Int64, limit: Int32) -> Signal<Part, NoError> {
        guard !self.closed.with({ $0 }), offset >= 0, limit > 0, limit <= 1024 * 1024,
              limit % 4096 == 0, (1024 * 1024) % limit == 0, offset % Int64(limit) == 0 else { return .single(.unavailable) }
        let query = Api.functions.upload.getFile(flags: 0, location: .inputTakeoutFileLocation, offset: offset, limit: limit)
        return self.network.request(self.wrapped(query), automaticFloodWait: false)
        |> map { file -> Part in
            switch file {
            case let .file(data): return .bytes(data.bytes.makeData())
            case .fileCdnRedirect: return .unavailable
            }
        }
        |> `catch` { error -> Signal<Part, NoError> in
            if error.errorDescription == "TAKEOUT_FILE_EMPTY" && offset == 0 { return .single(.bytes(Data())) }
            if error.errorDescription == "TAKEOUT_FILE_TOO_BIG" { return .single(.tooLarge) }
            return .single(.unavailable)
        }
    }

    /// Let the final RPC run to completion even when its observer goes away.
    public func finish() -> Signal<Bool, NoError> {
        return Signal { subscriber in
            guard !self.closed.swap(true) else {
                subscriber.putNext(false)
                subscriber.putCompletion()
                return EmptyDisposable
            }
            let query = self.wrapped(Api.functions.account.finishTakeoutSession(flags: 1))
            // The handle is already closed to callers. If Telegram didn't acknowledge success,
            // make one best-effort abort even if the export task has since been cancelled.
            let complete: (Bool) -> Void = { success in
                if !success { self.abortSession() }
                subscriber.putNext(success)
                subscriber.putCompletion()
            }
            let _ = self.network.request(query, automaticFloodWait: false).startStandalone(next: { result in
                if case .boolTrue = result { complete(true) } else { complete(false) }
            }, error: { _ in complete(false) })
            return EmptyDisposable
        }
    }

    /// Also used if cancellation races with delivery of a newly opened session.
    public func cancel() {
        guard !self.closed.swap(true) else { return }
        self.abortSession()
    }

    private func abortSession() {
        let query = self.wrapped(Api.functions.account.finishTakeoutSession(flags: 0))
        let _ = self.network.request(query, automaticFloodWait: false).startStandalone()
    }
}

public extension TelegramEngine.Messages {
    /// Check the signed-in user before starting. The supplemental JSON needs no media or chat flags.
    func accountExportOtherData() -> Signal<AccountExportTakeout.Start, NoError> {
        typealias Start = AccountExportTakeout.Start
        let network = self.account.network
        let id = self.account.peerId
        return network.request(Api.functions.users.getUsers(id: [.inputUserSelf]), automaticFloodWait: false)
        |> map(Optional.init)
        |> `catch` { _ -> Signal<[Api.User]?, NoError> in .single(nil) }
        |> mapToSignal { users -> Signal<Start, NoError> in
            guard let users, users.count == 1, case let .user(user) = users[0], users[0].peerId == id,
                  user.flags & (1 << 10) != 0 else { return .single(.unavailable) }
            return Signal { subscriber in
                // Once sent, keep listening for the id even if Stop is pressed. An undelivered
                // handle then closes itself, without downloading anything for the cancelled task.
                let _ = initTakeoutSession(network: network, contents: [], fileMaxSize: nil).startStandalone(next: { id in
                    subscriber.putNext(.ready(AccountExportTakeout(network: network, id: id)))
                    subscriber.putCompletion()
                }, error: { error in
                    let prefix = "TAKEOUT_INIT_DELAY_"
                    let text = error.errorDescription ?? ""
                    if text.hasPrefix(prefix), let seconds = Int32(text.dropFirst(prefix.count)), seconds >= 0 {
                        subscriber.putNext(.delayed(seconds))
                    } else {
                        subscriber.putNext(.unavailable)
                    }
                    subscriber.putCompletion()
                })
                return EmptyDisposable
            }
        }
    }
}
