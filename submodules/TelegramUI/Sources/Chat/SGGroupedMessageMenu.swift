import AsyncDisplayKit
import ContextUI
import Display
import TelegramPresentationData
import UIKit

func sgGroupedMessageMenu(_ items: [ContextMenuItem], presentationData: PresentationData) -> [ContextMenuItem] {
    let commands = items.compactMap { item -> ContextMenuActionItem? in
        guard case let .action(command) = item, command.action != nil, command.textColor != .disabled else { return nil }
        return command
    }
    let indices = SGMessageMenuBar.groupedIndices(commands.map { $0.longPressAction == nil ? $0.id : nil })
    let grouped = indices.map { commands[$0] }
    guard !grouped.isEmpty, grouped.allSatisfy({ $0.icon(presentationData.theme) != nil }) else { return items }

    var result: [ContextMenuItem] = []
    var inserted = false
    var pendingSeparator = false
    for item in items {
        if case .separator = item {
            pendingSeparator = !result.isEmpty
            continue
        }
        let isGrouped: Bool
        if case let .action(action) = item, grouped.contains(where: { $0 === action }) {
            if inserted { continue }
            isGrouped = true
        } else {
            isGrouped = false
        }
        if pendingSeparator {
            result.append(.separator)
            pendingSeparator = false
        }
        if isGrouped {
            result.append(.custom(SGMessageMenuItem(commands: grouped), false))
            inserted = true
        } else {
            result.append(item)
        }
    }
    return result
}

private struct SGMessageMenuItem: ContextMenuCustomItem {
    let commands: [ContextMenuActionItem]

    func node(presentationData: PresentationData, getController: @escaping () -> ContextControllerProtocol?, actionSelected: @escaping (ContextMenuActionResult) -> Void) -> ContextMenuCustomNode {
        return SGMessageMenuNode(commands: self.commands, presentationData: presentationData, getController: getController)
    }
}

private final class SGMessageMenuNode: ASDisplayNode, ContextMenuCustomNode {
    private let commands: [ContextMenuActionItem]
    private let bar: SGMessageMenuBar

    init(commands: [ContextMenuActionItem], presentationData: PresentationData, getController: @escaping () -> ContextControllerProtocol?) {
        self.commands = commands
        self.bar = SGMessageMenuBar(titles: commands.map(\.text), perform: { index in
            guard let controller = getController() else { return }
            // The generic custom-item callback drops the .custom transition used when entering edit mode.
            commands[index].action?(ContextMenuActionItem.Action(controller: controller, dismissWithResult: { [weak controller] result in
                controller?.dismiss(result: result, completion: nil)
            }, updateAction: { _, _ in }))
        })
        super.init()
        self.view.addSubview(self.bar)
        self.updateTheme(presentationData: presentationData)
    }

    func updateTheme(presentationData: PresentationData) {
        self.bar.updateIcons(self.commands.map { $0.icon(presentationData.theme) })
    }

    func updateLayout(constrainedWidth: CGFloat, constrainedHeight: CGFloat) -> (CGSize, (CGSize, ContainedViewLayoutTransition) -> Void) {
        return (CGSize(width: min(constrainedWidth, 220), height: 48), { [weak self] size, transition in
            guard let self else { return }
            transition.updateFrame(view: self.bar, frame: CGRect(origin: .zero, size: size).insetBy(dx: 8, dy: 0))
        })
    }

    // Dragging across the list must never trigger a command (especially Delete) for the whole row.
    func canBeHighlighted() -> Bool { false }
    func updateIsHighlighted(isHighlighted: Bool) {}
    func performAction() {}
}
