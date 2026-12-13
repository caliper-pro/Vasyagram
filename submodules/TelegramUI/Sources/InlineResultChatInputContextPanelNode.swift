import Foundation
import UIKit
import AccountContext
import ChatControllerInteraction
import Display
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
import ChatPresentationInterfaceState
import ChatInputContextPanelNode
import SGSimpleSettings

final class InlineResultChatInputContextPanelNode: ChatInputContextPanelNode {
    private let button = UIButton(type: .system)
    private var currentExpression: String?
    private var result: String?
    private var options: SGInlineResults.Options?
    private var currencyRatesObserver: NSObjectProtocol?

    override init(context: AccountContext, theme: PresentationTheme, strings: PresentationStrings, fontSize: PresentationFontSize, chatPresentationContext: ChatPresentationContext) {
        super.init(context: context, theme: theme, strings: strings, fontSize: fontSize, chatPresentationContext: chatPresentationContext)
        self.isOpaque = false
        self.button.layer.cornerRadius = 8.0
        self.button.titleLabel?.font = UIFont.preferredFont(forTextStyle: .body)
        self.button.titleLabel?.adjustsFontSizeToFitWidth = true
        self.button.titleLabel?.minimumScaleFactor = 0.75
        self.button.addTarget(self, action: #selector(self.insertResult), for: .touchUpInside)
        self.view.addSubview(self.button)
        self.currencyRatesObserver = NotificationCenter.default.addObserver(forName: SGInlineResults.currencyRatesUpdated, object: nil, queue: .main) { [weak self] notification in
            self?.currencyRatesDidUpdate(notification)
        }
    }

    static func expression(in state: ChatTextInputState) -> String? {
        let text = state.inputText.string as NSString
        let caret = state.selectionRange.lowerBound
        guard state.selectionRange.isEmpty, caret == text.length, caret > 0, text.character(at: caret - 1) == 61 else { return nil }
        let range = text.lineRange(for: NSRange(location: caret - 1, length: 1))
        guard range.length <= 160 else { return nil }
        return text.substring(with: range)
    }

    func updateResult(_ result: String?, for expression: String, options: SGInlineResults.Options) {
        self.currentExpression = expression
        self.result = result
        self.options = options
        self.button.isEnabled = result != nil
        let fallbackText = SGInlineResults.isCurrencyRateRequestInFlight ? self.loadingCurrencyText : self.unavailableCurrencyText
        self.button.setTitle(result ?? fallbackText, for: .normal)
    }

    private var isRussian: Bool {
        self.strings.baseLanguageCode.hasPrefix("ru")
    }

    private var loadingCurrencyText: String {
        self.isRussian ? "Загружаю курс валют…" : "Loading currency rates…"
    }

    private var unavailableCurrencyText: String {
        self.isRussian ? "Курс валют недоступен" : "Currency rate unavailable"
    }

    private func currencyRatesDidUpdate(_ notification: Notification) {
        guard let expression = self.currentExpression, let options = self.options else { return }
        let result = SGInlineResults.evaluate(expression, options: options)
        self.result = result
        self.button.isEnabled = result != nil
        let available = notification.userInfo?["available"] as? Bool ?? false
        let message: String
        if let result {
            message = result
        } else if available {
            message = self.unavailableCurrencyText
        } else {
            message = self.isRussian ? "Не удалось загрузить курсы валют" : "Currency rates unavailable"
        }
        self.button.setTitle(message, for: .normal)
    }

    @objc private func insertResult() {
        guard let expression = self.currentExpression, let result = self.result else { return }
        self.interfaceInteraction?.updateTextInputStateAndMode { state, mode in
            guard Self.expression(in: state) == expression else { return (state, mode) }
            let range = NSRange(location: state.selectionRange.lowerBound, length: 0)
            return (state.replacingFlatRange(range, with: " " + result), mode)
        }
    }

    override func updateLayout(size: CGSize, leftInset: CGFloat, rightInset: CGFloat, bottomInset: CGFloat, transition: ContainedViewLayoutTransition, interfaceState: ChatPresentationInterfaceState) {
        self.button.backgroundColor = interfaceState.theme.list.itemBlocksBackgroundColor
        self.button.setTitleColor(interfaceState.theme.list.itemAccentColor, for: .normal)
        self.button.accessibilityHint = interfaceState.strings.baseLanguageCode.hasPrefix("ru") ? "Вставить результат" : "Insert result"
        let height: CGFloat = 44.0
        let width = max(0.0, min(320.0, size.width - leftInset - rightInset - 24.0))
        let frame = CGRect(x: leftInset + (size.width - leftInset - rightInset - width) / 2.0, y: max(0.0, size.height - bottomInset - height), width: width, height: height)
        transition.updateFrame(view: self.button, frame: frame)
    }

    override var topItemFrame: CGRect? { self.button.frame }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        return self.button.hitTest(self.view.convert(point, to: self.button), with: event)
    }

    deinit {
        if let currencyRatesObserver {
            NotificationCenter.default.removeObserver(currencyRatesObserver)
        }
    }
}
