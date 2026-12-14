import Foundation
import UIKit
import AccountContext
import ComponentFlow
import Display
import EmojiStatusSelectionComponent
import EntityKeyboard
import SGSimpleSettings
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData

/// The Telegram emoji grid inside the native channel editor. Picking an icon only edits its draft.
final class NewsCategoryIconController: UIViewController {
    private let context: AccountContext
    private let selected: (SGLocalFeedSettings.Category.Icon) -> Void
    private let disposable = MetaDisposable()
    private let grid = ComponentView<Empty>()
    private var content: EmojiPagerContentComponent?

    init(context: AccountContext, selected: @escaping (SGLocalFeedSettings.Category.Icon) -> Void) {
        self.context = context
        self.selected = selected
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        self.disposable.dispose()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let data = self.context.sharedContext.currentPresentationData.with { $0 }
        self.title = data.strings.baseLanguageCode.hasPrefix("ru") ? "Значок категории" : "Category icon"
        self.view.backgroundColor = data.theme.list.itemBlocksBackgroundColor
        let input = EmojiPagerContentComponent.emojiInputData(
            context: self.context, animationCache: self.context.animationCache, animationRenderer: self.context.animationRenderer,
            isStandalone: false, subject: .emoji, hasTrending: false, topReactionItems: [],
            areUnicodeEmojiEnabled: true, areCustomEmojiEnabled: true, chatPeerId: nil, hasSearch: false
        )
        self.disposable.set((input |> deliverOnMainQueue).start(next: { [weak self] input in
            guard let self else { return }
            // Only show Unicode and available installed packs. This picker cannot install or clear packs.
            let groups = input.contentItemGroups.filter { !$0.isFeatured && !$0.isPremiumLocked && !$0.hasClear }
            let content = input.withUpdatedItemGroups(panelItemGroups: groups, contentItemGroups: groups, itemContentUniqueId: nil, emptySearchResults: nil, searchState: input.searchState)
            let interaction = EmojiPagerContentComponent.InputInteraction(
                performItemAction: { [weak self] _, item, _, _, _, preview in
                    guard let self, !preview, self.navigationController?.topViewController === self else { return }
                    if case let .staticEmoji(emoji) = item.content {
                        self.selected(.init(emoji: emoji))
                    } else if let file = item.itemFile, file.isCustomEmoji, file.fileId.id != 0 {
                        let alt = file.customEmojiAlt ?? ""
                        self.selected(.init(emoji: alt.isEmpty ? "⭐️" : alt, fileId: file.fileId.id))
                    } else {
                        return
                    }
                    self.navigationController?.popViewController(animated: true)
                },
                deleteBackwards: nil, openStickerSettings: nil, openFeatured: nil, openSearch: {},
                addGroupAction: { _, _, _ in }, clearGroup: { _, _, _ in }, editAction: { _ in },
                pushController: { _ in }, presentController: { _ in }, presentGlobalOverlayController: { _ in },
                navigationController: { nil }, requestUpdate: { [weak self] _ in self?.view.setNeedsLayout() },
                updateSearchQuery: { _ in }, updateScrollingToItemGroup: {}, onScroll: {}, chatPeerId: nil,
                peekBehavior: nil, customLayout: nil, externalBackground: nil, externalExpansionView: nil,
                customContentView: nil, useOpaqueTheme: false, hideBackground: false, stateContext: nil, addImage: nil
            )
            interaction.exposesItemsToAccessibility = true
            content.inputInteractionHolder.inputInteraction = interaction
            self.content = content
            self.view.setNeedsLayout()
        }))
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let content = self.content, let window = self.view.window, let scene = window.windowScene else { return }
        let frame = self.view.safeAreaLayoutGuide.layoutFrame
        guard !frame.isEmpty else { return }
        let data = self.context.sharedContext.currentPresentationData.with { $0 }
        let metrics = DeviceMetrics(screenSize: scene.screen.bounds.size, scale: scene.screen.scale, statusBarHeight: scene.statusBarManager?.statusBarFrame.height ?? 0.0, onScreenNavigationHeight: window.safeAreaInsets.bottom)
        let _ = self.grid.update(transition: .immediate, component: AnyComponent(EmojiStatusSelectionComponent(
            theme: data.theme, strings: data.strings, deviceMetrics: metrics, emojiContent: content, color: nil,
            backgroundColor: data.theme.list.itemBlocksBackgroundColor, separatorColor: data.theme.list.itemBlocksSeparatorColor,
            hideTopPanel: false, disableTopPanel: false, hideTopPanelUpdated: { _, _ in }, keepsTopPanelVisible: true
        )), environment: {}, containerSize: frame.size)
        if let grid = self.grid.view {
            if grid.superview == nil { self.view.addSubview(grid) }
            grid.frame = frame
        }
    }
}
