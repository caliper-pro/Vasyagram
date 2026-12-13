import UIKit

/// The four-command row from exteraGram's ActionRow, using only actions available in the iOS menu.
final class SGMessageMenuBar: UIStackView {
    /// Each entry represents one actionable menu item. Commands without an id still count towards the threshold.
    static func groupedIndices(_ ids: [AnyHashable?]) -> [Int] {
        guard ids.count > 5 else { return [] }
        let copy = ids.contains("sg.message.copy") ? "sg.message.copy" : "sg.message.copyPhoto"
        let order = ["sg.message.reply", "sg.message.delete", copy, "sg.message.edit", "sg.message.copyLink", "sg.message.forward"]
        let indices = order.compactMap { ids.firstIndex(of: AnyHashable($0)) }
        return indices.count >= 2 ? Array(indices.prefix(4)) : []
    }

    init(titles: [String], perform: @escaping (Int) -> Void) {
        super.init(frame: .zero)
        self.axis = .horizontal
        self.distribution = .fillEqually
        for (index, title) in titles.enumerated() {
            let button = UIButton(type: .system)
            button.isExclusiveTouch = true
            button.accessibilityLabel = title
            button.addAction(UIAction { _ in perform(index) }, for: .touchUpInside)
            self.addArrangedSubview(button)
        }
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func updateIcons(_ icons: [UIImage?]) {
        for (view, icon) in zip(self.arrangedSubviews, icons) {
            (view as? UIButton)?.setImage(icon?.withRenderingMode(.alwaysOriginal), for: .normal)
        }
    }
}
