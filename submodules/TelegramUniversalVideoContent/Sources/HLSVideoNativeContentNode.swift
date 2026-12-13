import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramAudio
import UniversalMediaPlayer
import AccountContext
import UIKitRuntimeUtils
import RangeSet
import HLSPlayback

// Plays an adaptive (HLS) video with the native playback controller: qualities chosen per segment, cache first,
// every byte through MediaBox's own file contexts, parts rendered by ChunkMediaPlayerV2.
final class HLSVideoNativeContentNode: ASDisplayNode, UniversalVideoContentNode {
    private struct VideoQualityState: Equatable {
        var current: Int
        var preferred: UniversalVideoContentVideoQuality
        var available: [Int]
    }

    // A stopped controller cannot be restarted. Keep all callbacks, downloads and temporary files of one
    // adaptive run together, and create a fresh run at the player's clock when returning from the original.
    private final class AdaptivePlayback {
        let partStore: HLSNativePartStore
        let environment: HLSNativeEnvironment
        let playlistLoader: HLSNativePlaylistLoader
        let controller: HLSPlaybackController
        let source = HLSNativePlayerSource()

        init(engine: TelegramEngine, userLocation: MediaResourceUserLocation, levels: [HLSLevel], files: [HLSNativeQualityFile], preloadLevel: Int) {
            self.partStore = HLSNativePartStore(engine: engine, files: files)
            self.environment = HLSNativeEnvironment(engine: engine, userLocation: userLocation, files: files, partStore: self.partStore)
            self.playlistLoader = HLSNativePlaylistLoader(engine: engine, userLocation: userLocation, files: files, startLevel: preloadLevel)
            self.controller = HLSPlaybackController(levels: levels, preloadLevel: preloadLevel, environment: self.environment)
        }

        deinit {
            self.controller.stop()
            self.playlistLoader.cancel()
            self.source.onSeek = nil
            self.source.onPlaybackState = nil
        }
    }
    
    // The qualities of `file` in `HLSLevels.sorted` order, or nil when there is nothing to play adaptively.
    static func qualityFiles(file: FileMediaReference, codecConfiguration: HLSCodecConfiguration) -> (levels: [HLSLevel], files: [HLSNativeQualityFile])? {
        guard let qualitySet = HLSQualitySet(baseFile: file, codecConfiguration: codecConfiguration) else {
            return nil
        }
        var candidates: [(level: HLSLevel, file: FileMediaReference, playlist: FileMediaReference, size: Int64)] = []
        for (key, qualityFile) in qualitySet.qualityFiles {
            guard let playlistFile = qualitySet.playlistFiles[key], let size = qualityFile.media.size, size > 0 else {
                continue
            }
            let dimensions = qualityFile.media.dimensions?.cgSize ?? CGSize(width: 1280.0, height: 720.0)
            let bandwidth: Int
            if let duration = qualityFile.media.duration ?? file.media.duration, duration > 0.0 {
                bandwidth = Int(Double(size) / duration) * 8
            } else {
                bandwidth = 1_000_000
            }
            let level = HLSLevel(key: key, width: Int(dimensions.width), height: Int(dimensions.height), bandwidth: bandwidth)
            candidates.append((level, qualityFile, playlistFile, size))
        }
        if candidates.isEmpty {
            return nil
        }
        let levels = HLSLevels.sorted(candidates.map(\.level))
        var files: [HLSNativeQualityFile] = []
        for (index, level) in levels.enumerated() {
            guard let candidate = candidates.first(where: { $0.level == level }) else {
                return nil
            }
            files.append(HLSNativeQualityFile(level: index, file: candidate.file, playlistFile: candidate.playlist, size: candidate.size))
        }
        return (levels, files)
    }
    
    private let fileReference: FileMediaReference
    private let approximateDuration: Double
    private let intrinsicDimensions: CGSize
    private let captureProtected: Bool
    
    private var enableSound: Bool
    private var requestedBaseRate: Double
    
    private let playbackCompletedListeners = Bag<() -> Void>()
    
    private var initializedStatus = false
    private var seekId: Int = 0
    private let _status = ValuePromise<MediaPlayerStatus>()
    var status: Signal<MediaPlayerStatus, NoError> {
        return self._status.get()
    }
    
    private let _bufferingStatus = Promise<(RangeSet<Int64>, Int64)?>()
    var bufferingStatus: Signal<(RangeSet<Int64>, Int64)?, NoError> {
        return self._bufferingStatus.get()
    }
    
    var isNativePictureInPictureActive: Signal<Bool, NoError> {
        return .single(false)
    }
    
    private let _ready = Promise<Void>()
    var ready: Signal<Void, NoError> {
        return self._ready.get()
    }
    
    private let imageNode: TransformImageNode
    private let player: ChunkMediaPlayerV2
    private let playerNode: MediaPlayerNode
    
    private var dimensions: CGSize?
    private let dimensionsPromise = ValuePromise<CGSize>(CGSize())
    private var validLayout: (size: CGSize, actualSize: CGSize)?
    
    private let levels: [HLSLevel]
    private let preloadLevel: Int
    private let userLocation: MediaResourceUserLocation
    private let qualityFiles: [HLSNativeQualityFile]
    private let original: ChunkMediaPlayerV2.SourceDescription.ResourceDescription?
    private var adaptive: AdaptivePlayback?
    private var isNetworkAvailable = true
    private var rejectedLevels = Set<Int>()
    
    private var preferredVideoQuality: UniversalVideoContentVideoQuality = .auto
    private var videoQualityStateValue: VideoQualityState?
    private let videoQualityStatePromise = Promise<VideoQualityState?>(nil)
    private var lastPosition: Double = 0.0
    
    private var playerStatusDisposable: Disposable?
    private var connectionStatusDisposable: Disposable?
    private var networkTypeDisposable: Disposable?
    
    private let startInitTime = CFAbsoluteTimeGetCurrent()
    // The same moment on the controller's clock (`HLSNativeEnvironment.now`).
    private let controllerInitTime = CACurrentMediaTime()
    private var startPlayTime: Double?
    private var didLogStart = false
    private var stats = HLSPlaybackStats()
    private var isEffectivelyPlaying = false
    private var isPlayRequested = false

    // While the user watches with sound (the gallery, not muted inline autoplay) and the buffer ahead is short, the
    // quality files' requests go ahead of other downloads in the queue. Above `priorityBufferHigh` the queue is shared
    // as usual, so a video filling a long buffer does not hold back the photos and files around it.
    private static let priorityBufferLow: Double = 10.0
    private static let priorityBufferHigh: Double = 20.0
    private let engine: TelegramEngine
    private let qualityResourceIds: [String]
    private var downloadPriorityDisposables: [Disposable]?
    private var networkClass = "unknown"
    
    init(context: AccountContext, audioSessionManager: ManagedAudioSession, userLocation: MediaResourceUserLocation, fileReference: FileMediaReference, original: ChunkMediaPlayerV2.SourceDescription.ResourceDescription?, levels: [HLSLevel], qualityFiles: [HLSNativeQualityFile], loopVideo: Bool, enableSound: Bool, baseRate: Double, captureProtected: Bool, startTimestamp: Double?, thumbnail: Signal<(() -> CGSize?, (TransformImageArguments) -> DrawingContext?), NoError>) {
        self.fileReference = fileReference
        self.original = original
        self.userLocation = userLocation
        self.qualityFiles = qualityFiles
        self.approximateDuration = fileReference.media.duration ?? 0.0
        self.captureProtected = captureProtected
        self.enableSound = enableSound
        self.requestedBaseRate = baseRate
        self.levels = levels
        self.preloadLevel = HLSLevels.preloadQualityKey(keys: levels.map(\.key)).flatMap({ key in levels.firstIndex(where: { $0.key == key }) }) ?? 0
        
        if var dimensions = fileReference.media.dimensions {
            if let thumbnail = fileReference.media.previewRepresentations.first {
                let dimensionsVertical = dimensions.width < dimensions.height
                let thumbnailVertical = thumbnail.dimensions.width < thumbnail.dimensions.height
                if dimensionsVertical != thumbnailVertical {
                    dimensions = PixelDimensions(width: dimensions.height, height: dimensions.width)
                }
            }
            self.dimensions = dimensions.cgSize
        } else {
            self.dimensions = CGSize(width: 128.0, height: 128.0)
        }
        
        let mediaDimensions = fileReference.media.dimensions?.cgSize ?? CGSize(width: 480.0, height: 320.0)
        var intrinsicDimensions = mediaDimensions.aspectFittedOrSmaller(CGSize(width: 1280.0, height: 1280.0))
        intrinsicDimensions.width = floor(intrinsicDimensions.width / UIScreenScale)
        intrinsicDimensions.height = floor(intrinsicDimensions.height / UIScreenScale)
        self.intrinsicDimensions = intrinsicDimensions
        
        self.imageNode = TransformImageNode()
        self.playerNode = MediaPlayerNode(captureProtected: captureProtected)
        
        let engine = context.engine
        self.engine = engine
        self.qualityResourceIds = qualityFiles.map { EngineMediaResource($0.file.media.resource).id.stringRepresentation }
        let adaptive = AdaptivePlayback(engine: engine, userLocation: userLocation, levels: levels, files: qualityFiles, preloadLevel: self.preloadLevel)
        self.adaptive = adaptive
        
        self.player = ChunkMediaPlayerV2(
            params: ChunkMediaPlayerV2.MediaDataReaderParams(context: context),
            audioSessionManager: audioSessionManager,
            source: .custom(adaptive.source),
            video: true,
            enableSound: enableSound,
            baseRate: baseRate,
            playerNode: self.playerNode
        )
        
        super.init()
        
        if loopVideo {
            self.player.actionAtEnd = .loop(nil)
        }
        
        self.playerNode.frame = CGRect(origin: CGPoint(), size: self.intrinsicDimensions)
        
        var didProcessFramesToDisplay = false
        self.playerNode.isHidden = true
        self.playerNode.hasSentFramesToDisplay = { [weak self] in
            guard let self, !didProcessFramesToDisplay else {
                return
            }
            didProcessFramesToDisplay = true
            self.playerNode.isHidden = false
            if self.adaptive != nil {
                self.stats.noteFirstFrame(now: CACurrentMediaTime())
                self.logStartIfNeeded()
            }
        }
        
        if captureProtected {
            setLayerDisableScreenshots(self.imageNode.layer, true)
        }
        self.imageNode.setSignal(thumbnail |> map { [weak self] getSize, getData in
            Queue.mainQueue().async {
                if let self, self.dimensions == nil {
                    if let dimensions = getSize() {
                        self.dimensions = dimensions
                        self.dimensionsPromise.set(dimensions)
                        if let validLayout = self.validLayout {
                            self.updateLayout(size: validLayout.size, actualSize: validLayout.actualSize, transition: .immediate)
                        }
                    }
                }
            }
            return getData
        })
        
        self.addSubnode(self.imageNode)
        self.addSubnode(self.playerNode)
        
        self.imageNode.imageUpdated = { [weak self] _ in
            self?._ready.set(.single(Void()))
        }
        
        self._bufferingStatus.set(.single(nil))
        
        self.playerStatusDisposable = (self.player.status
        |> deliverOnMainQueue).startStrict(next: { [weak self] status in
            guard let self else {
                return
            }
            self._status.set(status)
            self.noteStatus(status.status)
        })
        
        let fileId = fileReference.media.fileId.id
        self.networkTypeDisposable = (context.account.networkType
        |> deliverOnMainQueue).startStrict(next: { [weak self] networkType in
            guard let self else {
                return
            }
            let networkClass = HLSVideoNativeContentNode.networkClass(networkType)
            self.networkClass = networkClass.rawValue
            // The first video on a network starts from what the account's other downloads measured there. The store
            // takes it only for a class that has not sampled, replacing an older seed.
            if networkType != .none, let estimate = self.engine.resources.downloadThroughputEstimate(isWifi: networkType == .wifi), HLSBandwidthStore.shared.seedPrior(bitsPerSecond: estimate, networkClass: networkClass) {
                Logger.shared.log("HLSNative", "\(fileId): seeded estimate=\(Int(estimate)) from downloads")
            }
            self.adaptive?.controller.setNetworkClass(networkClass)
        })
        self.connectionStatusDisposable = (context.account.network.connectionStatus
        |> deliverOnMainQueue).startStrict(next: { [weak self] status in
            switch status {
            case .online, .updating:
                self?.isNetworkAvailable = true
            case .waitingForNetwork, .connecting:
                self?.isNetworkAvailable = false
            }
            if let self { self.adaptive?.controller.setNetworkAvailable(self.isNetworkAvailable) }
        })
        
        // A start position known up front (a tapped timecode, a stored one) is where the controller starts, so a resumed open
        // does not first load or append the opening. The player moves there too: its position reports would otherwise
        // take the controller back to 0 until the gallery's own seek arrives.
        if let startTimestamp, startTimestamp > 0.0 {
            self.lastPosition = startTimestamp
            self.player.seek(timestamp: startTimestamp, play: nil)
        }
        self.startAdaptivePlayback(adaptive, manualLevel: nil)
        self.updateVideoQualityState()
    }
    
    deinit {
        self.logSession()
        self.playerStatusDisposable?.dispose()
        self.connectionStatusDisposable?.dispose()
        self.networkTypeDisposable?.dispose()
        self.downloadPriorityDisposables?.forEach { $0.dispose() }
    }
    
    // MARK: Controller
    
    private func startAdaptivePlayback(_ adaptive: AdaptivePlayback, manualLevel: Int?) {
        let fileId = self.fileReference.media.fileId.id
        let controller = adaptive.controller
        controller.onLog = { line in
            Logger.shared.log("HLSNative", "\(fileId): \(line)")
        }
        controller.onBufferChanged = { [weak self, weak adaptive] parts, duration in
            guard let self, let adaptive, self.adaptive === adaptive else { return }
            self.bufferChanged(adaptive, parts: parts, duration: duration)
        }
        adaptive.playlistLoader.onLog = controller.onLog
        adaptive.playlistLoader.onPlaylist = { [weak controller] level, playlist in
            controller?.setPlaylist(playlist, level: level)
        }
        adaptive.playlistLoader.onPlaylistUnavailable = { [weak controller] level in
            controller?.setPlaylistUnavailable(level: level)
        }
        adaptive.playlistLoader.onPlaylistRejected = { [weak self, weak adaptive] level in
            guard let self, let adaptive, self.adaptive === adaptive else { return }
            self.rejectedLevels.insert(level)
            adaptive.controller.setPlaylistRejected(level: level)
            if self.preferredVideoQuality == .quality(self.levels[level].key) {
                self.setVideoQuality(.auto)
            }
            self.updateVideoQualityState()
        }
        adaptive.source.onSeek = { [weak self, weak adaptive] position in
            guard let self, let adaptive, self.adaptive === adaptive else { return }
            self.lastPosition = position
            adaptive.controller.seek(to: position)
        }
        adaptive.source.onPlaybackState = { [weak self, weak adaptive] position, isPlaying in
            guard let self, let adaptive, self.adaptive === adaptive else { return }
            self.lastPosition = position
            adaptive.controller.updatePlayback(position: position, isPlaying: isPlaying, rate: self.requestedBaseRate)
            self.stats.notePlayhead(level: adaptive.controller.level(at: position), isPlaying: self.isEffectivelyPlaying, now: CACurrentMediaTime())
            self.updateVideoQualityState()
            self.updateDownloadPriority()
        }
        adaptive.environment.onDiskStateKnown = { [weak self, weak adaptive] in
            guard let self, let adaptive, self.adaptive === adaptive else { return }
            Logger.shared.log("HLSNative", "\(fileId): disk state known ms=\(Int((CFAbsoluteTimeGetCurrent() - self.startInitTime) * 1000.0))")
            adaptive.controller.start()
        }
        controller.setNetworkClass(HLSNetworkClass(self.networkClass))
        controller.setNetworkAvailable(self.isNetworkAvailable)
        if self.lastPosition > 0.0 { controller.seek(to: self.lastPosition) }
        controller.setManualLevel(manualLevel)
        self.applyCap()
        adaptive.playlistLoader.start()
        if adaptive.environment.isDiskStateKnown { controller.start() }
    }

    private func bufferChanged(_ adaptive: AdaptivePlayback, parts: [HLSBufferedPart], duration: Double?) {
        let playerParts = adaptive.partStore.parts(for: parts)
        // The controller's clock is the player's (`CACurrentMediaTime`).
        adaptive.source.partsPromise.set(.single(ChunkMediaPlayerPartsState(duration: duration, content: .parts(playerParts), startNotBefore: adaptive.controller.startNotBefore)))
        
        if let duration, duration > 0.0 {
            // Widened by 0.2 s each way, as the JavaScript player reported it; the scrubber reads only the ratio.
            var ranges = RangeSet<Int64>()
            for part in parts {
                let lower = max(0.0, part.start - 0.2)
                let upper = min(duration, part.end + 0.2)
                if lower < upper {
                    ranges.formUnion(RangeSet<Int64>(Int64(lower * 1000.0) ..< Int64(upper * 1000.0)))
                }
            }
            self._bufferingStatus.set(.single((ranges, Int64(duration * 1000.0))))
        }
        self.updateVideoQualityState()
        self.updateDownloadPriority()
    }

    private func updateDownloadPriority() {
        guard let controller = self.adaptive?.controller else {
            self.downloadPriorityDisposables?.forEach { $0.dispose() }
            self.downloadPriorityDisposables = nil
            return
        }
        let isOn: Bool
        if !self.enableSound || !self.isPlayRequested {
            isOn = false
        } else if self.downloadPriorityDisposables != nil {
            isOn = controller.forwardBufferLength < HLSVideoNativeContentNode.priorityBufferHigh
        } else {
            isOn = controller.forwardBufferLength < HLSVideoNativeContentNode.priorityBufferLow
        }
        if isOn == (self.downloadPriorityDisposables != nil) {
            return
        }
        if isOn {
            self.downloadPriorityDisposables = self.qualityResourceIds.map { resourceId in
                return self.engine.resources.pushPriorityDownload(resourceId: resourceId, priority: 2)
            }
        } else {
            self.downloadPriorityDisposables?.forEach { $0.dispose() }
            self.downloadPriorityDisposables = nil
        }
        Logger.shared.log("HLSNative", "\(self.fileReference.media.fileId.id): download priority \(isOn ? "on" : "off") buffered=\(String(format: "%.1f", controller.forwardBufferLength))")
    }
    
    // Without sound the video plays at most at the preload quality.
    private func applyCap() {
        self.adaptive?.controller.setCap(self.enableSound ? nil : self.preloadLevel)
    }
    
    // The bandwidth estimate is kept per kind of network (`HLSBandwidthStore`). Cellular is one class: the radio
    // technology changes under a playing video (LTE and 5G hand over often, and 5G reads as `.unknown`), and a class
    // change drops the samples in flight and starts from another estimator.
    private static func networkClass(_ networkType: NetworkType) -> HLSNetworkClass {
        switch networkType {
        case .none:
            return HLSNetworkClass("none")
        case .wifi:
            return HLSNetworkClass("wifi")
        case .cellular:
            return HLSNetworkClass("cellular")
        }
    }

    // MARK: Metrics
    
    private func noteStatus(_ status: MediaPlayerPlaybackStatus) {
        let now = CACurrentMediaTime()
        switch status {
        case let .buffering(_, whilePlaying, _, _):
            self.isEffectivelyPlaying = false
            self.isPlayRequested = whilePlaying
            if self.adaptive != nil { self.stats.noteStatus(isBuffering: true, isPlayRequested: whilePlaying, now: now) }
        case .playing:
            self.isEffectivelyPlaying = true
            self.isPlayRequested = true
            if self.adaptive != nil { self.stats.noteStatus(isBuffering: false, isPlayRequested: true, now: now) }
        case .paused:
            self.isEffectivelyPlaying = false
            self.isPlayRequested = false
            if self.adaptive != nil { self.stats.noteStatus(isBuffering: false, isPlayRequested: false, now: now) }
        }
        guard let adaptive = self.adaptive else { return }
        self.stats.notePlayhead(level: adaptive.controller.level(at: self.lastPosition), isPlaying: self.isEffectivelyPlaying, now: now)
        self.updateDownloadPriority()
    }
    
    // Milliseconds from the node's creation to a controller timeline moment, -1 when it has not happened.
    private func sinceInitMs(_ time: Double?) -> Int {
        return time.map { Int(($0 - self.controllerInitTime) * 1000.0) } ?? -1
    }
    
    private func logSession() {
        guard let controller = self.adaptive?.controller else { return }
        let summary = self.stats.summary
        let levels = summary.secondsPerLevel.sorted(by: { $0.key < $1.key }).compactMap { level, seconds -> String? in
            guard level >= 0 && level < self.levels.count else {
                return nil
            }
            return "\(self.levels[level].key):\(String(format: "%.1f", seconds))"
        }.joined(separator: ",")
        let estimate = controller.estimate.map { "\(Int($0))" } ?? "none"
        Logger.shared.log("HLSSession", "HLSSession file=\(self.fileReference.media.fileId.id) network=\(self.networkClass) stalls=\(summary.stallCount) stallMs=\(Int(summary.stallTime * 1000.0)) seekWaits=\(summary.seekWaitCount) seekWaitMs=\(Int(summary.seekWaitTime * 1000.0)) playedMs=\(Int(summary.playedTime * 1000.0)) levels=\(levels.isEmpty ? "none" : levels) switches=\(summary.levelSwitches) networkBytes=\(controller.networkBytesLoaded) diskBytes=\(controller.diskBytesAppended) abandons=\(controller.abandonCount) estimate=\(estimate)")
    }
    
    // MARK: Start time
    
    private func notePlayRequested() {
        if self.startPlayTime == nil {
            self.startPlayTime = CFAbsoluteTimeGetCurrent()
        }
    }
    
    private func logStartIfNeeded() {
        guard !self.didLogStart, let controller = self.adaptive?.controller else { return }
        self.didLogStart = true
        
        let firstFrameTime = CFAbsoluteTimeGetCurrent()
        let initToPlayMs = self.startPlayTime.map { Int(($0 - self.startInitTime) * 1000.0) } ?? -1
        let playToFirstFrameMs = self.startPlayTime.map { Int((firstFrameTime - $0) * 1000.0) } ?? -1
        let initToFirstFrameMs = Int((firstFrameTime - self.startInitTime) * 1000.0)
        let startQuality = controller.firstSegmentLevel.map { "\(self.levels[$0].key)" } ?? "unknown"
        let firstSegment: String
        switch controller.firstSegmentSource {
        case .disk:
            firstSegment = "disk"
        case .network:
            firstSegment = "network"
        case .none:
            firstSegment = "unknown"
        }
        let timeline = controller.timeline
        let line = "HLSStart file=\(self.fileReference.media.fileId.id) engine=native initToPlayMs=\(initToPlayMs) playToFirstFrameMs=\(playToFirstFrameMs) initToFirstFrameMs=\(initToFirstFrameMs) startQuality=\(startQuality) firstSegment=\(firstSegment) sound=\(self.enableSound ? 1 : 0) startedMs=\(self.sinceInitMs(timeline.started)) firstLoadMs=\(self.sinceInitMs(timeline.firstLoadIssued)) firstLoadDoneMs=\(self.sinceInitMs(timeline.firstLoadCompleted)) firstAppendMs=\(self.sinceInitMs(timeline.firstAppendRequested)) firstAppendDoneMs=\(self.sinceInitMs(timeline.firstAppendCompleted))"
        Logger.shared.log("HLSStart", line)
        #if DEBUG
        NSLog("%@", line)
        #endif
    }
    
    // MARK: UniversalVideoContentNode
    
    func updateLayout(size: CGSize, actualSize: CGSize, transition: ContainedViewLayoutTransition) {
        self.validLayout = (size, actualSize)
        
        transition.updatePosition(node: self.playerNode, position: CGPoint(x: size.width / 2.0, y: size.height / 2.0))
        transition.updateTransformScale(node: self.playerNode, scale: size.width / self.intrinsicDimensions.width)
        
        transition.updateFrame(node: self.imageNode, frame: CGRect(origin: CGPoint(), size: size))
        
        if let dimensions = self.dimensions {
            let imageSize = CGSize(width: floor(dimensions.width / 2.0), height: floor(dimensions.height / 2.0))
            let makeLayout = self.imageNode.asyncLayout()
            let applyLayout = makeLayout(TransformImageArguments(corners: ImageCorners(), imageSize: imageSize, boundingSize: imageSize, intrinsicInsets: UIEdgeInsets(), emptyColor: .clear))
            applyLayout()
        }
    }
    
    func play() {
        assert(Queue.mainQueue().isCurrent())
        self.notePlayRequested()
        if !self.initializedStatus {
            self._status.set(MediaPlayerStatus(generationTimestamp: 0.0, duration: Double(self.approximateDuration), dimensions: CGSize(), timestamp: 0.0, baseRate: self.requestedBaseRate, seekId: self.seekId, status: .buffering(initial: true, whilePlaying: true, progress: 0.0, display: true), soundEnabled: self.enableSound))
        }
        self.player.play()
    }
    
    func pause() {
        assert(Queue.mainQueue().isCurrent())
        self.player.pause()
    }
    
    func togglePlayPause() {
        assert(Queue.mainQueue().isCurrent())
        self.player.togglePlayPause(faded: false)
    }
    
    func setSoundEnabled(_ value: Bool) {
        assert(Queue.mainQueue().isCurrent())
        if self.enableSound != value {
            self.enableSound = value
            if value {
                self.player.playOnceWithSound(playAndRecord: false, seek: .none)
            } else {
                self.player.continuePlayingWithoutSound(seek: .none)
            }
            self.applyCap()
        }
    }
    
    func seek(_ timestamp: Double) {
        assert(Queue.mainQueue().isCurrent())
        self.stats.noteSeek(now: CACurrentMediaTime())
        self.seekId += 1
        self.player.seek(timestamp: timestamp, play: nil)
    }
    
    func playOnceWithSound(playAndRecord: Bool, seek: MediaPlayerSeek, actionAtEnd: MediaPlayerPlayOnceWithSoundActionAtEnd) {
        assert(Queue.mainQueue().isCurrent())
        self.notePlayRequested()
        let action = { [weak self] in
            Queue.mainQueue().async {
                self?.performActionAtEnd()
            }
        }
        self.enableSound = true
        switch actionAtEnd {
        case .loop:
            self.player.actionAtEnd = .loop({})
        case .loopDisablingSound:
            self.player.actionAtEnd = .loopDisablingSound(action)
        case .stop:
            self.player.actionAtEnd = .action(action)
        case .repeatIfNeeded:
            let _ = (self.player.status
            |> deliverOnMainQueue
            |> take(1)).start(next: { [weak self] status in
                guard let self else {
                    return
                }
                if status.timestamp > status.duration * 0.1 {
                    self.player.actionAtEnd = .loop({ [weak self] in
                        guard let self else {
                            return
                        }
                        self.player.actionAtEnd = .loopDisablingSound(action)
                    })
                } else {
                    self.player.actionAtEnd = .loopDisablingSound(action)
                }
            })
        }
        
        if case .none = seek {
        } else {
            self.stats.noteSeek(now: CACurrentMediaTime())
        }
        self.player.playOnceWithSound(playAndRecord: playAndRecord, seek: seek)
        self.applyCap()
    }
    
    func setSoundMuted(soundMuted: Bool) {
        self.player.setSoundMuted(soundMuted: soundMuted)
    }
    
    func continueWithOverridingAmbientMode(isAmbient: Bool) {
        self.player.continueWithOverridingAmbientMode(isAmbient: isAmbient)
    }
    
    func setForceAudioToSpeaker(_ forceAudioToSpeaker: Bool) {
        assert(Queue.mainQueue().isCurrent())
        self.player.setForceAudioToSpeaker(forceAudioToSpeaker)
    }
    
    func continuePlayingWithoutSound(actionAtEnd: MediaPlayerPlayOnceWithSoundActionAtEnd) {
        assert(Queue.mainQueue().isCurrent())
        self.notePlayRequested()
        let action = { [weak self] in
            Queue.mainQueue().async {
                self?.performActionAtEnd()
            }
        }
        self.enableSound = false
        switch actionAtEnd {
        case .loop:
            self.player.actionAtEnd = .loop({})
        case .loopDisablingSound, .repeatIfNeeded:
            self.player.actionAtEnd = .loopDisablingSound(action)
        case .stop:
            self.player.actionAtEnd = .action(action)
        }
        self.player.continuePlayingWithoutSound(seek: .none)
        self.applyCap()
    }
    
    func setContinuePlayingWithoutSoundOnLostAudioSession(_ value: Bool) {
        self.player.setContinuePlayingWithoutSoundOnLostAudioSession(value)
    }
    
    func setBaseRate(_ baseRate: Double) {
        self.requestedBaseRate = baseRate
        self.player.setBaseRate(baseRate)
    }
    
    var supportsOriginalVideoQuality: Bool {
        return self.original != nil && !self.captureProtected
    }

    func setVideoQuality(_ videoQuality: UniversalVideoContentVideoQuality) {
        assert(Queue.mainQueue().isCurrent())
        guard videoQuality != self.preferredVideoQuality else { return }
        if videoQuality == .original {
            guard self.supportsOriginalVideoQuality, let original = self.original else { return }
            self.logSession()
            self.preferredVideoQuality = .original
            self.adaptive = nil
            self.updateDownloadPriority()
            self._bufferingStatus.set(self.engine.resources.resourceRangesStatus(resource: EngineMediaResource(self.fileReference.media.resource))
            |> map { ranges -> (RangeSet<Int64>, Int64)? in (ranges, original.size) })
            self.lastPosition = self.player.replaceSource(.directFetch(original), onVideoFailure: { [weak self] in
                guard let self, self.preferredVideoQuality == .original else { return }
                self.setVideoQuality(.auto)
            })
        } else {
            let manualLevel: Int?
            if case let .quality(key) = videoQuality {
                manualLevel = self.levels.indices.first { self.levels[$0].key == key && !self.rejectedLevels.contains($0) }
            } else {
                manualLevel = nil
            }
            self.preferredVideoQuality = manualLevel == nil ? .auto : videoQuality
            if let adaptive = self.adaptive {
                adaptive.controller.setManualLevel(manualLevel)
            } else {
                self._bufferingStatus.set(.single(nil))
                self.stats = HLSPlaybackStats()
                if !self.playerNode.isHidden { self.stats.noteFirstFrame(now: CACurrentMediaTime()) }
                let adaptive = AdaptivePlayback(engine: self.engine, userLocation: self.userLocation, levels: self.levels, files: self.qualityFiles, preloadLevel: self.preloadLevel)
                self.adaptive = adaptive
                self.lastPosition = self.player.replaceSource(.custom(adaptive.source))
                self.startAdaptivePlayback(adaptive, manualLevel: manualLevel)
                self.updateDownloadPriority()
            }
        }
        self.updateVideoQualityState()
    }
    
    private func updateVideoQualityState() {
        var videoQualityState: VideoQualityState?
        if let value = self.videoQualityState() {
            videoQualityState = VideoQualityState(current: value.current, preferred: value.preferred, available: value.available)
        }
        if self.videoQualityStateValue != videoQualityState {
            self.videoQualityStateValue = videoQualityState
            self.videoQualityStatePromise.set(.single(videoQualityState))
        }
    }
    
    func videoQualityState() -> (current: Int, preferred: UniversalVideoContentVideoQuality, available: [Int])? {
        if self.levels.isEmpty {
            return nil
        }
        // Rejected levels are left out, unless every level is.
        var keys = self.levels.indices.filter({ !self.rejectedLevels.contains($0) }).map({ self.levels[$0].key })
        if keys.isEmpty {
            keys = self.levels.map(\.key)
        }
        let available = Array(Set(keys)).sorted(by: { $0 > $1 })
        guard let controller = self.adaptive?.controller else { return (0, .original, available) }
        let currentLevel = controller.level(at: self.lastPosition) ?? controller.startLevel ?? self.preloadLevel
        return (self.levels[currentLevel].key, self.preferredVideoQuality, available)
    }
    
    func videoQualityStateSignal() -> Signal<(current: Int, preferred: UniversalVideoContentVideoQuality, available: [Int])?, NoError> {
        return self.videoQualityStatePromise.get()
        |> map { value -> (current: Int, preferred: UniversalVideoContentVideoQuality, available: [Int])? in
            guard let value else {
                return nil
            }
            return (value.current, value.preferred, value.available)
        }
    }
    
    private func performActionAtEnd() {
        for listener in self.playbackCompletedListeners.copyItems() {
            listener()
        }
    }
    
    func addPlaybackCompleted(_ f: @escaping () -> Void) -> Int {
        return self.playbackCompletedListeners.add(f)
    }
    
    func removePlaybackCompleted(_ index: Int) {
        self.playbackCompletedListeners.remove(index)
    }
    
    func fetchControl(_ control: UniversalVideoNodeFetchControl) {
    }
    
    func notifyPlaybackControlsHidden(_ hidden: Bool) {
    }
    
    func setCanPlaybackWithoutHierarchy(_ canPlaybackWithoutHierarchy: Bool) {
        self.playerNode.setCanPlaybackWithoutHierarchy(canPlaybackWithoutHierarchy)
    }
    
    func enterNativePictureInPicture() -> Bool {
        return false
    }
    
    func exitNativePictureInPicture() {
    }
    
    func setNativePictureInPictureIsActive(_ value: Bool) {
        self.imageNode.isHidden = !value
    }
}
