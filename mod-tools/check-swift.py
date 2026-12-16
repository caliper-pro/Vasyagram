"""Parse changed app sources and run the standalone feature and packaging tests on macOS."""
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
paths = [
    "submodules/AccountContext/Sources/ChatMediaV2Routing.swift",
    "submodules/TelegramUI/Components/ChatMediaSend/Tests/ChatMediaV2RoutingTests.swift",
    "submodules/Display/Source/Navigation/NavigationLayout.swift",
    "submodules/Display/Source/Navigation/NavigationSplitContainer.swift",
    "submodules/Display/Source/NavigationTransitionCoordinator.swift",
    "submodules/Display/Source/NavigationExpansion.swift",
    "submodules/Display/Tests/NavigationExpansionTests.swift",
    "submodules/SettingsUI/Sources/Themes/ThemeSettingsAppIconItem.swift",
    "submodules/TelegramUI/Sources/Chat/ChatControllerMediaRecording.swift",
    "submodules/TelegramCore/Sources/TelegramEngine/Resources/TelegramEngineResources.swift",
    "submodules/TelegramCore/Sources/TelegramEngine/Messages/Transcription.swift",
    "submodules/TelegramCore/Tests/LocalAudioTranscriptionTargetTests.swift",
    "submodules/Media/ConvertOpusToAAC/Sources/ConvertOpusToAAC.swift",
    "submodules/Media/ConvertOpusToAAC/Sources/AACWriter.swift",
    "submodules/MediaPlayer/Sources/SoftwareVideoSource.swift",
    "submodules/MediaPlayer/Tests/VoiceConversionTests.swift",
    "Telegram/NotificationService/Sources/NotificationService.swift",
    "submodules/TelegramCore/Sources/TelegramEngine/Messages/TelegramEngineMessages.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageItemCommon/Sources/ChatMessageStickerTimeLayout.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageItemCommon/Tests/StickerTimeLayoutTests.swift",
    "submodules/Camera/CameraNeo/Sources/VideoRecorder.swift",
    "submodules/Camera/CameraNeo/Sources/CameraPreviewView.swift",
    "submodules/Camera/CameraNeo/Sources/RoundVideoFrameProcessor.swift",
    "submodules/Camera/CameraLegacy/Sources/CameraPreviewView.swift",
    "submodules/Camera/CameraLegacy/Sources/CameraRoundLegacyVideoFilter.swift",
    "submodules/Camera/Sources/RoundVideoControls.swift",
    "submodules/Camera/Sources/RoundVideoCapture.swift",
    "submodules/TelegramUI/Components/VideoMessageCameraScreen/Sources/RoundVideoControlsView.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageItemImpl/Sources/ChatMessageDateHeader.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageDateAndStatusNode/Sources/StringForMessageTimestampStatus.swift",
    "submodules/TelegramCore/Sources/State/ApplyUpdateMessage.swift",
    "submodules/TelegramCore/Sources/State/SynchronizeRecentlyUsedMediaOperations.swift",
    "submodules/TelegramCore/Sources/State/Sync/StateReplay+Finalize.swift",
    "submodules/TelegramUI/Components/EntityKeyboard/Sources/EmojiPagerContentSignals.swift",
    "submodules/MediaPickerUI/Sources/MediaPickerScreen.swift",
    "submodules/MediaPickerUI/Sources/MediaPickerChatMediaSend.swift",
    "submodules/TelegramUI/Components/ChatMediaSend/Sources/ChatMediaSendPlan.swift",
    "submodules/TelegramUI/Components/ChatMediaSend/Tests/ChatMediaSendMessagesTests.swift",
    "submodules/ChatListUI/Sources/Node/ChatListNode.swift",
    "submodules/ChatListUI/Sources/Node/ChatListNodeEntries.swift",
    "submodules/TelegramUI/Sources/Chat/ChatControllerExteraDoubleTap.swift",
    "submodules/TelegramUI/Components/ChatControllerInteraction/Sources/ChatControllerInteraction.swift",
    "submodules/TelegramUniversalVideoContent/Sources/UniversalVideoContentManager.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageItemCommon/Sources/ChatMessageReactionVisibility.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageWidgetBubbleContentNode/Sources/ChatMessageWidgetBubbleContentNode.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageTodoBubbleContentNode/Sources/ChatMessageTodoBubbleContentNode.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageTextBubbleContentNode/Sources/ChatMessageTextBubbleContentNode.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageStickerItemNode/Sources/ChatMessageStickerItemNode.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageRichDataBubbleContentNode/Sources/ChatMessageRichDataBubbleContentNode.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageRestrictedBubbleContentNode/Sources/ChatMessageRestrictedBubbleContentNode.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageReactionsFooterContentNode/Sources/ChatMessageReactionsFooterContentNode.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessagePollBubbleContentNode/Sources/ChatMessagePollBubbleContentNode.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageMediaBubbleContentNode/Sources/ChatMessageMediaBubbleContentNode.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageMapBubbleContentNode/Sources/ChatMessageMapBubbleContentNode.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageInteractiveInstantVideoNode/Sources/ChatMessageInteractiveInstantVideoNode.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageInteractiveFileNode/Sources/ChatMessageInteractiveFileNode.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageInstantVideoItemNode/Sources/ChatMessageInstantVideoItemNode.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageGiveawayBubbleContentNode/Sources/ChatMessageGiveawayBubbleContentNode.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageFactCheckBubbleContentNode/Sources/ChatMessageFactCheckBubbleContentNode.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageContactBubbleContentNode/Sources/ChatMessageContactBubbleContentNode.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageAttachedContentNode/Sources/ChatMessageAttachedContentNode.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageAnimatedStickerItemNode/Sources/ChatMessageAnimatedStickerItemNode.swift",
    "Swiftgram/SGSimpleSettings/Sources/SGModBuildInfo.swift",
    "submodules/GalleryUI/Sources/SecretMediaPreviewController.swift",

    "submodules/TelegramUI/Sources/AccountContext.swift",
    "submodules/ChatListUI/Sources/Node/ChatListItem.swift",
    "submodules/TelegramUI/Components/ChatTitleView/Sources/ChatTitleView.swift",
    "submodules/TelegramCore/Sources/PendingMessages/EnqueueMessage.swift",
    "submodules/TelegramUI/Sources/ChatInterfaceStateContextMenus.swift",
    "submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/PeerInfoHeaderNode.swift",
    "submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/PeerInfoEmojiRainOverlay.swift",
    "submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/PeerInfoEmojiRainEligibility.swift",
    "submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/PeerInfoProfileItems.swift",
    "Swiftgram/SGSimpleSettings/Sources/SGPushEnvironment.swift",
    "submodules/TelegramUI/Sources/SharedAccountContext.swift",
    "Swiftgram/SGSimpleSettings/Sources/SGVoiceChanger.swift",
    "submodules/TelegramUI/Sources/ManagedAudioRecorder.swift",
    "mod-tools/tests/PeerInfoEmojiRainUIKitTests.swift",
    "submodules/SettingsUI/Sources/Themes/ThemeSettingsController.swift",
    "Swiftgram/SGSettingsUI/Sources/SGModIconsController.swift",
    "Swiftgram/SGProUI/Sources/SGProUI.swift",
    "Swiftgram/SGProUI/Sources/AppBadgeSelectorController.swift",
    "submodules/TelegramUI/Sources/OpenUrl.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageItemView/Sources/ChatMessageItemView.swift",
    "submodules/TelegramUI/Components/Chat/ChatTextInputPanelNode/Sources/ChatTextInputPanelNode.swift",
    "submodules/TelegramUI/Components/MessageInputPanelComponent/Sources/MessageInputPanelComponent.swift",
    "submodules/Camera/CameraLegacy/Sources/CameraUtils.swift",
    "submodules/TelegramCore/Sources/State/PendingMessageManager.swift",
    "submodules/TelegramCore/Sources/State/ManagedAutoremoveMessageOperations.swift",
    "submodules/TelegramUI/Components/Resources/FetchVideoMediaResource/Sources/FetchVideoMediaResource.swift",
    "submodules/Display/Source/WindowContent.swift",
    "submodules/Camera/Sources/Camera.swift",
    "submodules/Camera/CameraLegacy/Sources/CameraDevice.swift",
    "submodules/Camera/Sources/CameraOutput.swift",
    "submodules/ICloudResources/Sources/ICloudFileAccess.swift",
    "submodules/ICloudResources/Sources/ICloudResources.swift",
    "submodules/TelegramUI/Sources/ChatControllerOpenAttachmentMenu.swift",
    "submodules/TelegramCore/Sources/State/ManagedSynchronizeViewStoriesOperations.swift",
    "submodules/TelegramCore/Sources/TelegramEngine/Messages/Stories.swift",
    "Swiftgram/SGSimpleSettings/Sources/SGAppStorage.swift",
    "submodules/TelegramUI/Sources/AppDelegate.swift",
    "Swiftgram/SGSettingsUI/Sources/SGModSettingsController.swift",
    "submodules/TelegramCore/Sources/Account/AccountManager.swift",
    "submodules/TelegramCore/Sources/State/HistoryViewStateValidation.swift",
    "submodules/TelegramPresentationData/Sources/Resources/PresentationResourcesSettings.swift",
    "submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/PeerInfoScreen.swift",
    "submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/PeerInfoScreenSettingsActions.swift",
    "submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/PeerInfoSettingsItems.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageBubbleItemNode/Sources/ChatMessageBubbleItemNode.swift",
    "Swiftgram/SGItemListUI/Sources/SGItemListUI.swift",
    "Swiftgram/SGSettingsUI/Sources/SGDeletedMessagesController.swift",
    "Swiftgram/SGSettingsUI/Sources/SGSettingsController.swift",
    "Swiftgram/SGSimpleSettings/Sources/SGPrivacySettings.swift",
    "submodules/TelegramCore/Sources/Settings/SGDeletedMessages.swift",
    "submodules/TelegramCore/Sources/State/Sync/StateReplay+Messages.swift",
    "submodules/TelegramCore/Sources/State/AccountViewTracker.swift",
    "submodules/TelegramCore/Sources/State/ManagedAccountPresence.swift",
    "submodules/TelegramCore/Sources/State/ManagedConsumePersonalMessagesActions.swift",
    "submodules/TelegramCore/Sources/State/ManagedLocalInputActivities.swift",
    "submodules/TelegramCore/Sources/State/ManagedSynchronizeConsumeMessageContentsOperations.swift",
    "submodules/TelegramCore/Sources/State/ManagedSynchronizeMarkAllUnseenPersonalMessagesOperations.swift",
    "submodules/TelegramCore/Sources/State/SynchronizePeerReadState.swift",
    "submodules/TelegramCore/Sources/TelegramEngine/Messages/ApplyMaxReadIndexInteractively.swift",
    "submodules/TelegramCore/Sources/TelegramEngine/Messages/MarkAllChatsAsRead.swift",
    "submodules/TelegramCore/Sources/TelegramEngine/Messages/ReplyThreadHistory.swift",
]
paths += [
    "Swiftgram/SGSimpleSettings/Sources/SGPortablePlugin.swift",
    "Swiftgram/SGSimpleSettings/Sources/SGExteraSettings.swift",
    "Swiftgram/SGSimpleSettings/Sources/SGInlineResults.swift",
    "Swiftgram/SGSimpleSettings/Sources/SGPollResultsPreview.swift",
    "mod-tools/tests/SGInlineResultsTests.swift",
    "submodules/TelegramUI/Sources/ChatInterfaceInputContextPanels.swift",
    "submodules/TelegramUI/Sources/InlineResultChatInputContextPanelNode.swift",
    "Swiftgram/SGSettingsUI/Sources/SGExteraHubController.swift",
    "Swiftgram/SGSettingsUI/Sources/SGExteraAttributionCell.swift",
    "Swiftgram/SGSettingsUI/Sources/SGExteraOptions.swift",
    "Swiftgram/SGSettingsUI/Sources/SGPluginScriptRuntime.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageDateAndStatusNode/Sources/ChatMessageDateAndStatusNode.swift",
    "submodules/Camera/CameraLegacy/Sources/LegacyCamera.swift",
    "submodules/Camera/CameraLegacy/Sources/LegacyCameraImpl.swift",
    "submodules/Camera/CameraLegacy/Sources/CameraOutput.swift",
    "Swiftgram/SGPeerInfoRows/Sources/SGPeerInfoRows.swift",
    "Swiftgram/SGTelegramUIExtensions/Sources/SGTelegramUIExtensions.swift",
]
paths += [
    "mod-tools/tests/PortablePluginTests.swift",
    "mod-tools/tests/PluginRuntimeTestApp.swift",
    "mod-tools/tests/MessageImageExportTests.swift",
    "mod-tools/tests/SimulatorTestSceneDelegate.swift",
]
paths += [
    "submodules/ChatListUI/Sources/ChatListSearchContainerNode.swift",
    "submodules/ChatPresentationInterfaceState/Sources/ChatTextFormat.swift",
    "submodules/Display/Source/HapticFeedback.swift",
    "submodules/GalleryUI/Sources/Items/UniversalVideoGalleryItem.swift",
    "submodules/LegacyMediaPickerUI/Sources/LegacyMediaPickers.swift",
    "submodules/TelegramPresentationData/Sources/NumericFormat.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageItemImpl/Sources/ChatMessageItemImpl.swift",
    "submodules/TelegramUI/Components/ChatMediaSend/Sources/ChatMediaSendMessages.swift",
    "submodules/TelegramUI/Components/MediaEditorScreen/Sources/MediaEditorStoryCompletion.swift",
    "submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/PeerInfoScreenMessageActions.swift",
    "submodules/TelegramUI/Sources/Chat/ChatControllerLoadDisplayNode.swift",
    "submodules/TelegramUI/Sources/ChatController.swift",
    "submodules/TelegramUI/Sources/ChatControllerForwardMessages.swift",
    "submodules/TextFormat/Sources/ChatComposerSendPlan.swift",
    "submodules/TextFormat/Sources/ChatTextInputAttributes.swift"
]
paths += ["submodules/TelegramUI/Sources/MentionChatInputContextPanelNode.swift"]
paths += [
    "submodules/TelegramUI/Components/Chat/ChatEmptyNode/Sources/ChatEmptyNode.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageReplyInfoNode/Sources/ChatMessageReplyInfoNode.swift"
]
paths += [
    "Swiftgram/SGSimpleSettings/Sources/SGZalgoFilter.swift",
    "submodules/TelegramStringFormatting/Sources/PresenceStrings.swift",
    "submodules/TextFormat/Sources/StringWithAppliedEntities.swift",
    "mod-tools/tests/ExteraTextFilterTests.swift"
]
paths += [
    "submodules/Postbox/Sources/MediaBox.swift",
    "submodules/Postbox/Tests/MediaBoxStalePartialFilesTests.swift",
    "submodules/TelegramCore/Sources/TelegramEngine/Resources/CollectCacheUsageStats.swift",
    "submodules/TelegramUI/Sources/SharedMediaPlayer.swift"
]
paths += [
    "submodules/Camera/CameraNeo/Sources/CameraNeo.swift",
    "submodules/Camera/CameraNeo/Sources/NeoCameraImpl.swift",
    "submodules/Camera/Sources/CameraDeviceCompatibility.swift",
    "submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/PeerInfoPaneContainerNode.swift",
    "submodules/TelegramUI/Components/VideoMessageCameraScreen/Sources/VideoMessageCameraScreen.swift"
]
paths += [
    "Swiftgram/SGSimpleSettings/Sources/SGLocalFeedSettings.swift",
    "mod-tools/tests/SGLocalFeedSettingsTests.swift",
    "submodules/Postbox/Sources/AdditionalMessageHistoryViewData.swift",
    "submodules/Postbox/Sources/ChatListPeerIndexView.swift",
    "submodules/Postbox/Sources/Postbox.swift",
    "submodules/Postbox/Sources/PostboxTransaction.swift",
    "submodules/Postbox/Sources/ViewTracker.swift",
    "submodules/Postbox/Sources/MessageHistoryView.swift",
    "submodules/Postbox/Sources/MessageHistoryViewState.swift",
    "submodules/Postbox/Tests/MessageHistoryViewHoleTests.swift",
    "submodules/TelegramCore/Sources/TelegramEngine/Feed/LocalChannelsFeedContext.swift",
    "submodules/TelegramCore/Sources/TelegramEngine/Feed/FeedEntryGrouping.swift",
    "submodules/TelegramCore/Sources/TelegramEngine/Feed/FeedCache.swift",
    "submodules/TelegramCore/Sources/TelegramEngine/Feed/AddedFeedContext.swift",
    "submodules/TelegramCore/Tests/FeedEntryGroupingTests.swift",
    "submodules/TelegramCore/Tests/FeedReadStateTests.swift",
    "submodules/TelegramCore/Tests/LocalChannelsFeedContextTests.swift",
    "submodules/TelegramCore/Tests/LocalFeedHistoryFillTests.swift",
    "submodules/TelegramUI/Components/News/NewsFeedSupport/Sources/NewsLocalFeedPaging.swift",
    "submodules/TelegramUI/Components/News/NewsFeedSupport/Tests/NewsLocalFeedPagingTests.swift",
    "submodules/TelegramCore/Tests/StateSync/StateSyncFixture.swift",
    "Tests/ComposerHarness/AppContext/HarnessSharedAccountContext+Generated.swift",
    "submodules/TelegramUI/Sources/ApplicationContext.swift",
    "submodules/TelegramUI/Sources/TelegramRootController.swift",
    "submodules/AttachmentTextInputPanelNode/Sources/AttachmentTextInputPanelNode.swift",
    "submodules/TelegramUI/Components/Chat/ChatMessageShareButton/Sources/ChatMessageShareButton.swift",
    "submodules/TelegramUI/Components/LegacyMessageInputPanel/Sources/LegacyMessageInputPanel.swift",
    "submodules/TelegramUI/Components/RichTextAttachmentScreen/Sources/RichTextAttachmentScreen.swift",
    "submodules/TelegramUI/Sources/ChatControllerNode.swift",
    "submodules/TelegramCore/Sources/TelegramEngine/Messages/Summarize.swift",
    "Tests/WidgetHarness/Sources/AppDelegate.swift",
    "Tests/WidgetHarness/UITests/WidgetHarnessUITests.swift",
    "submodules/TelegramUI/Sources/Chat/ChatControllerMessageImageExport.swift",
    "submodules/TelegramUI/Sources/Chat/ChatControllerOpenMessageContextMenu.swift",
    "submodules/TelegramUI/Sources/Chat/SGGroupedMessageMenu.swift",
    "submodules/TelegramUI/Sources/Chat/SGMessageMenuBar.swift",
    "submodules/TelegramUI/Sources/Chat/ChatControllerMessageGeneration.swift",
    "submodules/TelegramUI/Sources/Chat/SGMessageGeneration.swift",
    "submodules/TelegramUI/Sources/Chat/SGMessageGenerationController.swift",
    "submodules/TelegramUI/Sources/Chat/SGMessageImageExport.swift",
    "submodules/TelegramUI/Sources/Chat/SGMessageImagePreview.swift",
    "Swiftgram/SGSimpleSettings/Sources/SGHistoryExportOptions.swift",
    "mod-tools/tests/SGHistoryExportOptionsTests.swift",
    "submodules/AccountContext/Sources/AccountContext.swift",
    "submodules/TelegramCore/Sources/TelegramEngine/Messages/AccountExport.swift",
    "submodules/TelegramCore/Sources/TelegramEngine/Messages/AccountExportTakeout.swift",
    "submodules/TelegramUI/Sources/Chat/SGAccountExportSource.swift",
    "submodules/TelegramCore/Sources/TelegramEngine/Messages/SearchMessages.swift",
    "submodules/TelegramUI/Sources/Chat/ChatControllerHistoryExport.swift",
    "submodules/TelegramUI/Sources/Chat/SGHistoryExport.swift",
    "submodules/TelegramUI/Sources/Chat/SGHistoryExportController.swift",
    "mod-tools/tests/MessageImageExportTests.swift",
    "submodules/AccountContext/Sources/UniversalVideoNode.swift",
    "submodules/GalleryUI/Sources/GalleryController.swift",
    "submodules/TelegramUniversalVideoContent/Sources/HLSVideoContent.swift",
    "submodules/TelegramUniversalVideoContent/Sources/HLSVideoNativeContentNode.swift",
    "submodules/TelegramUniversalVideoContent/Sources/HLSNative/HLSNativePlayerSource.swift",
    "submodules/MediaPlayer/Sources/ChunkMediaPlayerV2.swift",
    "submodules/MediaPlayer/Sources/ChunkMediaPlayerDirectFetchSourceImpl.swift",
    "submodules/MediaPlayer/Sources/FFMpegFileReader.swift",
    "submodules/MediaPlayer/Sources/FFMpegMediaVideoFrameDecoder.swift",
    "submodules/MediaPlayer/Sources/MediaDataReader.swift",
    "submodules/MediaPlayer/Tests/FFMpegFileReaderStartTests.swift",
    "submodules/MediaPlayer/Tests/ChunkMediaPlayerV2CustomSourceTests.swift",
    "mod-tools/tests/VideoQualityTests.swift",
    "mod-tools/tests/SGSpeechSettingsTests.swift",
    "Swiftgram/SGSimpleSettings/Sources/SGSpeechSettings.swift",
    "Swiftgram/SGSettingsUI/Sources/SGSpeechLanguageController.swift",
    "submodules/Media/LocalAudioTranscription/Sources/LocalAudioTranscription.swift",
    "submodules/Media/LocalAudioTranscription/Sources/TranscriptPostprocessing.swift",
]
video_quality = ["submodules/AccountContext/Sources/UniversalVideoQuality.swift",
                 "submodules/MediaPlayer/Sources/DirectVideoReadWindow.swift"]
paths += video_quality
paths += [str(p.relative_to(root)) for p in (root / "submodules/TelegramUI/Components/News/NewsScreen/Sources").glob("*.swift")]
paths += [
    "submodules/ActivityIndicator/Sources/ActivityIndicator.swift",
    "submodules/AvatarNode/Sources/AvatarNode.swift",
    "submodules/AvatarNode/Sources/PeerAvatar.swift",
    "submodules/BrowserUI/Sources/BrowserWebContent.swift",
    "submodules/ChatListUI/Sources/ChatListController.swift",
    "submodules/ChatListUI/Sources/TabBarChatListFilterController.swift",
    "submodules/ChatListUI/Sources/ChatListControllerNode.swift",
    "submodules/Display/Source/Font.swift",
    "submodules/Display/Source/SwitchNode.swift",
    "submodules/MediaPlayer/Sources/MediaPlayerAudioRenderer.swift",
    "submodules/TelegramCore/Sources/Account/Account.swift",
    "submodules/TelegramPresentationData/Sources/Resources/PresentationResourcesItemList.swift",
    "submodules/TelegramUI/Components/Chat/ChatChannelSubscriberInputPanelNode/Sources/ChatChannelSubscriberInputPanelNode.swift",
    "submodules/TelegramUI/Components/ChatListHeaderComponent/Sources/ChatListNavigationBar.swift",
    "submodules/TelegramUI/Components/ChatListTitleView/Sources/ChatListTitleView.swift",
    "submodules/TelegramUI/Components/GlassBackgroundComponent/Sources/GlassBackgroundComponent.swift",
    "submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/PeerInfoHeaderButtonNode.swift",
    "submodules/TelegramUI/Components/SliderComponent/Sources/SliderComponent.swift",
    "submodules/TelegramUI/Sources/NotificationItemContainerNode.swift",
    "submodules/TelegramUI/Sources/OverlayAudioPlayerControllerNode.swift",
    "submodules/TelegramUI/Sources/OverlayAudioPlayerControlsNode.swift",
]
paths += [
    "submodules/Display/Source/TransformImageNode.swift",
    "submodules/TelegramUI/Sources/MediaManager.swift",
    "submodules/TelegramBaseController/Sources/MediaNavigationAccessoryHeaderNode.swift",
    "submodules/TelegramUI/Components/MediaPlaybackHeaderPanelComponent/Sources/MediaNavigationAccessoryHeaderNode.swift",
]
paths += [
    "submodules/TelegramCore/Sources/AccountManager/AccountManagerImpl.swift",
    "submodules/TelegramCore/Tests/NetworkEngineStateTests.swift",
    "submodules/TelegramCore/Tests/StateSync/StateSyncFixture.swift",
    "submodules/TelegramCore/Tests/StateSync/StateSyncFixtureTests.swift",
    "Tests/WidgetHarness/Sources/Conformance/ConformanceRunner.swift",
    "Tests/WidgetHarness/Tests/ConformanceRunnerTests.swift",
    "Tests/WidgetHarness/Tests/ConformanceSetTests.swift",
    "submodules/Postbox/Sources/SqliteValueBox.swift",
    "submodules/Postbox/Tests/SqliteValueBoxExistsTests.swift",
]
for path in sorted(set(paths)):
    subprocess.run(["xcrun", "swiftc", "-frontend", "-parse", str(root / path)], check=True, cwd=root)
    print("Parsed:", path)
print(f"All {len(set(paths))} Swift files parsed. Running host tests.", flush=True)
subprocess.run([sys.executable, "-B", "-m", "unittest", "discover", "-s", "mod-tools/tests", "-v"], cwd=root, check=True)

settings = root / "Swiftgram/SGSimpleSettings/Sources"
ios_sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
ios_typecheck = ["xcrun", "--sdk", "iphoneos", "swiftc", "-typecheck", "-warnings-as-errors",
                 "-sdk", ios_sdk, "-target", "arm64-apple-ios15.0"]
print("Checking standalone settings against the app's iOS 15 deployment target", flush=True)
subprocess.run([*ios_typecheck, *sorted(settings.glob("SG*.swift"))], cwd=root, check=True)
print("Checking gallery video selection and direct read windows against iOS 15", flush=True)
subprocess.run([*ios_typecheck, *video_quality], cwd=root, check=True)
print("Checking Camera and video-message controls against iOS 15", flush=True)
with tempfile.TemporaryDirectory(prefix="vasyagram-camera-") as directory:
    for module, sources in [
        ("SwiftSignalKit", sorted((root / "submodules/SSignalKit/SwiftSignalKit/Source").rglob("*.swift")) +
                           sorted((root / "Swiftgram/SGSwiftSignalKit/Sources").rglob("*.swift"))),
        ("DeviceModel", sorted((root / "submodules/Utils/DeviceModel/Sources").rglob("*.swift"))),
        ("Camera", sorted((root / "submodules/Camera/Sources").rglob("*.swift"))),
        ("LocalAudioTranscription", sorted((root / "submodules/Media/LocalAudioTranscription/Sources").glob("*.swift"))),
        ("SGSimpleSettings", [settings / "SGSpeechSettings.swift"]),
    ]:
        subprocess.run(["xcrun", "--sdk", "iphoneos", "swiftc", "-sdk", ios_sdk, "-target", "arm64-apple-ios15.0",
                        "-warnings-as-errors", "-I", directory, "-module-name", module, "-emit-module",
                        "-emit-module-path", Path(directory) / f"{module}.swiftmodule", *sources], cwd=root, check=True)
    subprocess.run([*ios_typecheck, "-I", directory,
                    root / "submodules/TelegramUI/Components/VideoMessageCameraScreen/Sources/RoundVideoControlsView.swift"], cwd=root, check=True)
    print("Checking on-device transcription and language selection against iOS 15", flush=True)
    subprocess.run([*ios_typecheck, "-I", directory,
                    root / "submodules/Media/ConvertOpusToAAC/Sources/AACWriter.swift",
                    root / "Swiftgram/SGSettingsUI/Sources/SGSpeechLanguageController.swift"], cwd=root, check=True)
chat = root / "submodules/TelegramUI/Sources/Chat"
print("Checking exports, message actions and local generation against iOS 15", flush=True)
subprocess.run([*ios_typecheck, chat / "SGMessageImageExport.swift", chat / "SGMessageImagePreview.swift",
                chat / "SGMessageMenuBar.swift", chat / "SGMessageGeneration.swift",
                chat / "SGMessageGenerationController.swift", settings / "SGHistoryExportOptions.swift",
                chat / "SGHistoryExport.swift", chat / "SGHistoryExportController.swift"], cwd=root, check=True)

tests = {
    "VideoQuality": video_quality,
    "SGSpeechSettings": [settings / "SGSpeechSettings.swift"],
    "SGExteraSettings": [settings / source for source in (
        "SGExteraSettings.swift", "SGPrivacySettings.swift", "SGVoiceChanger.swift",
        "SGInlineResults.swift", "SGPollResultsPreview.swift",
    )],
    "SGLocalFeedSettings": [settings / "SGLocalFeedSettings.swift"],
    "SGHistoryExportOptions": [settings / "SGHistoryExportOptions.swift"],
    "SGInlineResults": [settings / "SGInlineResults.swift", settings / "SGPollResultsPreview.swift"],
    "SGAppStorage": [settings / "SGAppStorage.swift"],
    "SGPushEnvironment": [settings / "SGPushEnvironment.swift"],
    "SGPrivacySettings": [settings / "SGPrivacySettings.swift", settings / "SGVoiceChanger.swift"],
    "SGVoiceChanger": [settings / "SGVoiceChanger.swift", settings / "SGPrivacySettings.swift"],
    "ExteraTextFilter": [settings / "SGZalgoFilter.swift"],
    "ICloudFileAccess": [root / "submodules/ICloudResources/Sources/ICloudFileAccess.swift"],
}
with tempfile.TemporaryDirectory(prefix="vasyagram-tests-") as directory:
    for name, sources in tests.items():
        print(f"Testing {name}", flush=True)
        binary = Path(directory) / name
        test = root / "mod-tools/tests" / f"{name}Tests.swift"
        subprocess.run(["xcrun", "swiftc", "-warnings-as-errors", *sources, test, "-o", binary], cwd=root, check=True)
        subprocess.run([binary], cwd=root, check=True)
print("Host checks passed. Full iOS type checking requires the IPA build.")

# Extended checks on the dedicated native test branch only.
import os
if os.environ.get("GITHUB_REF") == "refs/heads/checks/native-ios":
    subprocess.run([sys.executable, "-u", "mod-tools/test-native-ios.py"], cwd=root, check=True)
