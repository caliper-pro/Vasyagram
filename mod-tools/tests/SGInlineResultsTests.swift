import Foundation

@main
struct SGInlineResultsTests {
    static func main() {
        let locale = Locale(identifier: "en_US_POSIX")
        var options = SGInlineResults.Options()

        precondition(SGInlineResults.evaluate("(2 + 3) * 4 =", options: options, locale: locale) == "20")
        precondition(SGInlineResults.evaluate("200 + 10% =", options: options, locale: locale) == "220")
        precondition(SGInlineResults.evaluate("1000 =", options: options, locale: locale) == "1,000")
        precondition(SGInlineResults.evaluate("1 / 0 =", options: options, locale: locale) == nil)
        options.groupDigits = false
        precondition(SGInlineResults.evaluate("1000 =", options: options, locale: locale) == "1000")
        options.groupDigits = true

        options.angleUnit = .radians
        precondition(SGInlineResults.evaluate("sin(pi / 2) =", options: options, locale: locale) == "1")
        options.math = false
        precondition(SGInlineResults.evaluate("2 + 2 =", options: options, locale: locale) == nil)
        options.math = true

        options.timeZones = true
        let fixedNow = Date(timeIntervalSince1970: 1_704_067_200)
        precondition(SGInlineResults.evaluate("3 pm America/Los_Angeles to Europe/Paris =", options: options, locale: locale, now: fixedNow) != nil)
        precondition(SGInlineResults.evaluate("3 pm no_such_zone =", options: options, locale: locale, now: fixedNow) == nil)
        precondition(SGInlineResults.evaluate("сейчас в токио =", options: options, locale: Locale(identifier: "ru_RU"), now: fixedNow) != nil)
        options.timeZones = false

        let mileResult = SGInlineResults.evaluate("10 km to mi =", options: options, locale: locale)
        let mileValue = mileResult.flatMap { Double($0.replacingOccurrences(of: " mi", with: "")) }
        precondition(mileValue.map { abs($0 - 6.2137) < 0.0001 } == true, "Unexpected mile conversion: \(String(describing: mileResult))")
        options.units = false
        precondition(SGInlineResults.evaluate("10 km to mi =", options: options, locale: locale) == nil)
        options.units = true

        let defaults = UserDefaults.standard
        let ratesKey = "sg.extera.currencyRates"
        let dateKey = "sg.extera.currencyRatesDate"
        let oldRates = defaults.object(forKey: ratesKey)
        let oldDate = defaults.object(forKey: dateKey)
        defer {
            if let oldRates { defaults.set(oldRates, forKey: ratesKey) } else { defaults.removeObject(forKey: ratesKey) }
            if let oldDate { defaults.set(oldDate, forKey: dateKey) } else { defaults.removeObject(forKey: dateKey) }
        }
        defaults.set(["USD": 1.0, "EUR": 0.5, "GBP": 0.8, "CAD": 1.25, "BTC": 0.00002, "TON": 0.25], forKey: ratesKey)
        let now = Date()
        defaults.set(now, forKey: dateKey)
        options.targetCurrency = "EUR"
        precondition(SGInlineResults.evaluate("$10 =", options: options, locale: locale, now: now) == "5 EUR")
        precondition(SGInlineResults.evaluate("10 GBP to USD =", options: options, locale: locale, now: now) == "12.5 USD")
        precondition(SGInlineResults.evaluate("100 dollars to euros =", options: options, locale: locale, now: now) == "50 EUR")
        precondition(SGInlineResults.evaluate("€10 to CAD =", options: options, locale: locale, now: now) == "25 CAD")
        precondition(SGInlineResults.evaluate("₿2 to USD =", options: options, locale: locale, now: now) == "100,000 USD")
        options.supplementalCurrencyRates["XTR"] = SGInlineResults.starsCurrencyRate(usdWithdrawRate: 100)!
        precondition(SGInlineResults.evaluate("500 stars to USD =", options: options, locale: locale, now: now) == "0.5 USD")
        precondition(SGInlineResults.evaluate("⭐500 to EUR =", options: options, locale: locale, now: now) == "0.25 EUR")
        options.supplementalCurrencyRates["XTR"] = SGInlineResults.starsCurrencyRate(usdWithdrawRate: 1_200)!
        precondition(SGInlineResults.evaluate("500 stars to USD =", options: options, locale: locale, now: now) == "6 USD")
        precondition(SGInlineResults.starsCurrencyRate(usdWithdrawRate: 0) == nil)
        precondition(SGInlineResults.evaluate("50$ to GRAM =", options: options, locale: locale, now: now) == "12.5 TON")
        precondition(SGInlineResults.evaluate("10 ABC to EUR =", options: options, locale: locale, now: now) == nil)
        options.currencyRates = false
        precondition(SGInlineResults.evaluate("$10 =", options: options, locale: locale, now: now) == nil)
        precondition(!SGInlineResults.isCurrencyExpression("$10 =", options: options, locale: locale))

        func poll(_ isPublic: Bool, creator: Bool = false, enabled: Bool = true, hidden: Bool = false, closed: Bool = false, voted: Bool = false, restricted: Bool = false, total: Int32? = 4, counts: Bool = true) -> SGPollResultsPreview.Action {
            SGPollResultsPreview.action(isPublic: isPublic, isCreator: creator, featureEnabled: enabled, hidesUntilClose: hidden, isClosed: closed, hasVoted: voted, isRestricted: restricted, totalVoters: total, hasOptionCounts: counts)
        }
        for isPublic in [false, true] {
            precondition(poll(isPublic) == .preview)
            precondition(poll(isPublic, enabled: false) == .unavailable)
            precondition(poll(isPublic, hidden: true) == .unavailable)
            precondition(poll(isPublic, creator: true, hidden: true, voted: true) == .unavailable)
            precondition(poll(isPublic, restricted: true) == .unavailable)
            precondition(poll(isPublic, total: 0) == .unavailable)
            precondition(poll(isPublic, total: nil) == .unavailable)
            precondition(poll(isPublic, closed: true, total: nil) == .unavailable)
            precondition(poll(isPublic, closed: true, total: 0) == .unavailable)
            precondition(poll(isPublic, counts: false) == .unavailable)
            precondition(poll(isPublic, voted: true) == (isPublic ? .nativeResults : .unavailable))
            precondition(poll(isPublic, hidden: true, closed: true) == (isPublic ? .nativeResults : .unavailable))
        }
        precondition(poll(false, creator: true, enabled: false) == .preview)
        precondition(poll(true, creator: true, enabled: false) == .nativeResults)
        precondition(SGPollResultsPreview.matchesPreview(messageId: 1, previewMessageId: 1, pollId: 10, previewPollId: 10))
        precondition(!SGPollResultsPreview.matchesPreview(messageId: 1, previewMessageId: 2, pollId: 10, previewPollId: 10))
        precondition(!SGPollResultsPreview.matchesPreview(messageId: 1, previewMessageId: 1, pollId: 11, previewPollId: 10))
        precondition(!SGPollResultsPreview.matchesPreview(messageId: 1, previewMessageId: 1, pollId: nil as Int?, previewPollId: 10))

        print("PASS: arithmetic, percentages, angle units, unit/time/currency conversion, Stars rates, poll preview policy and identity, and invalid input")
    }
}
