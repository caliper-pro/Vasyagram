import UIKit

final class SGExteraAttributionCell: UITableViewCell {
    let heading = UILabel()
    let source = UILabel()

    init(russian: Bool) {
        super.init(style: .default, reuseIdentifier: nil)
        accessoryType = .disclosureIndicator
        heading.text = russian ? "Адаптация функций exteraGram для iOS" : "Features adapted from exteraGram for iOS"
        heading.font = .preferredFont(forTextStyle: .body)
        source.text = "github.com/exteraSquad/exteraGram"
        source.font = .preferredFont(forTextStyle: .subheadline)
        source.textColor = .secondaryLabel
        for label in [heading, source] {
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
            label.setContentCompressionResistancePriority(.required, for: .vertical)
        }
        source.lineBreakMode = .byCharWrapping
        let stack = UIStackView(arrangedSubviews: [heading, source])
        stack.axis = .vertical
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        let margins = contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
