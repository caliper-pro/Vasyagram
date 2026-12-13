import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The composer expression stays local; only generic USD-based rates are requested for currency conversions.
public enum SGInlineResults {
    public enum AngleUnit: Int, CaseIterable {
        case degrees, radians
    }

    public enum MeasureSystem: Int, CaseIterable {
        case automatic, metric, imperial
    }

    public struct Options {
        public var math = true
        public var currencyRates = true
        public var units = true
        public var timeZones = false
        public var groupDigits = true
        public var angleUnit = AngleUnit.degrees
        public var measureSystem = MeasureSystem.automatic
        public var targetCurrency = ""
        public var supplementalCurrencyRates: [String: Double] = [:]

        public init() {}
    }

    public static func evaluate(_ line: String, options: Options, locale: Locale = .current, localZone: TimeZone = .current, now: Date = Date()) -> String? {
        guard line.utf8.count <= 160 else { return nil }
        let input = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.last == "=" else { return nil }
        let expression = input.dropLast().trimmingCharacters(in: .whitespaces).lowercased()
        guard !expression.isEmpty else { return nil }

        if options.timeZones, let time = timeResult(expression, locale: locale, localZone: localZone, now: now) {
            return time
        }
        if options.currencyRates, let (amount, source, requestedTarget) = currencyExpression(expression, options: options, locale: locale) {
            let rates = cachedCurrencyRates(now: now)
            requestCurrencyRates(now: now, cachedRates: rates)
            let configuredTarget: String
            if !options.targetCurrency.isEmpty {
                configuredTarget = options.targetCurrency
            } else if #available(iOS 16.0, macOS 13.0, *) {
                configuredTarget = locale.currency?.identifier ?? "USD"
            } else {
                configuredTarget = locale.currencyCode ?? "USD"
            }
            let localTarget = currencyCode(configuredTarget) ?? "USD"
            let target = requestedTarget ?? localTarget
            var combinedRates = rates ?? ["USD": 1]
            for (code, rate) in options.supplementalCurrencyRates where rate.isFinite && rate > 0 {
                if let code = currencyCode(code) { combinedRates[code] = rate }
            }
            if let sourceRate = combinedRates[source], let targetRate = combinedRates[target], sourceRate > 0 {
                return format(amount * targetRate / sourceRate, grouped: options.groupDigits, locale: locale).map { "\($0) \(target)" }
            }
            return nil
        }
        if options.units, let (amount, label) = unitResult(expression, options: options, locale: locale),
            let value = format(amount, grouped: options.groupDigits, locale: locale) {
            return value + " " + label
        }
        if options.math, let amount = arithmetic(expression, options: options, locale: locale) {
            return format(amount, grouped: options.groupDigits, locale: locale)
        }
        return nil
    }

    private static func format(_ value: Double, grouped: Bool, locale: Locale) -> String? {
        guard value.isFinite else { return nil }
        let formatter = NumberFormatter()
        formatter.locale = locale
        let magnitude = abs(value)
        formatter.numberStyle = magnitude >= 1e15 || (magnitude > 0 && magnitude < 1e-8) ? .scientific : .decimal
        formatter.usesGroupingSeparator = grouped
        formatter.maximumFractionDigits = 8
        return formatter.string(from: NSNumber(value: value == 0 ? 0 : value))
    }

    private static func arithmetic(_ text: String, options: Options, locale: Locale) -> Double? {
        var parser = Parser(text, angleUnit: options.angleUnit, decimalComma: locale.decimalSeparator == ",")
        guard let value = parser.expression(), parser.atEnd, value.number.isFinite else { return nil }
        return value.number
    }

    public static let currencyRatesUpdated = Notification.Name("Vasyagram.CurrencyRatesUpdated")

    // NSLocale exposes this same list on iOS 15. Locale's Swift property requires iOS 16.
    private static let currencyCodes = Set(NSLocale.commonISOCurrencyCodes + ["BTC", "ETH", "SOL", "TON", "USDT", "XTR"])
    private static let currencyAliases: [(String, String)] = {
        var aliases: [String: String] = [:]
        for code in currencyCodes { aliases[code.lowercased()] = code }
        let words: [String: [String]] = [
            "USD": ["dollar", "dollars", "buck", "bucks"],
            "EUR": ["euro", "euros"],
            "GBP": ["pound", "pounds", "sterling"],
            "JPY": ["yen"],
            "CNY": ["yuan"],
            "RUB": ["ruble", "rubles", "rouble", "roubles"],
            "CAD": ["canadian dollar", "canadian dollars"],
            "AUD": ["australian dollar", "australian dollars"],
            "BTC": ["bitcoin", "bitcoins"],
            "ETH": ["ethereum", "ether"],
            "SOL": ["solana"],
            "TON": ["gram", "grams", "грам", "грама", "грамов", "грамы", "грамах", "ton", "тон", "тона", "тонов", "тонах", "toncoin", "toncoins", "тонкоин", "тонкоина", "тонкоинов"],
            "USDT": ["tether"],
            "XTR": ["star", "stars", "звезда", "звезды", "звёзды", "звезд", "звёзд", "звездах", "звёздах", "звездами", "звёздами", "звезду"]
        ]
        for (code, names) in words {
            for name in names { aliases[name] = code }
        }
        for (symbol, code) in ["$": "USD", "€": "EUR", "£": "GBP", "¥": "JPY", "₽": "RUB", "₴": "UAH", "₸": "KZT", "₺": "TRY", "₹": "INR", "₪": "ILS", "₩": "KRW", "₾": "GEL", "₼": "AZN", "֏": "AMD", "₫": "VND", "฿": "THB", "₱": "PHP", "₦": "NGN", "₿": "BTC", "⭐": "XTR", "★": "XTR"] {
            aliases[symbol] = code
        }
        return aliases.sorted { $0.key.count > $1.key.count }
    }()

    private static let currencyRateLock = NSLock()
    private static var currencyRateRequestInFlight = false
    private static var lastCurrencyRateRequest = Date.distantPast
    private static let currencyRatesKey = "sg.extera.currencyRates"
    private static let currencyRatesDateKey = "sg.extera.currencyRatesDate"
    private static let currencyRateMaxAge: TimeInterval = 24 * 60 * 60

    public static var isCurrencyRateRequestInFlight: Bool {
        currencyRateLock.lock()
        defer { currencyRateLock.unlock() }
        return currencyRateRequestInFlight
    }

    /// Coinbase rates are units per USD; convert Telegram's USD-per-star rate to the same scale.
    public static func starsCurrencyRate(usdWithdrawRate: Int64) -> Double? {
        guard usdWithdrawRate > 0 else { return nil }
        return 100_000.0 / Double(usdWithdrawRate)
    }

    public static func isCurrencyExpression(_ line: String, options: Options, locale: Locale = .current) -> Bool {
        guard options.currencyRates else { return false }
        let input = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.last == "=" else { return false }
        return currencyExpression(String(input.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines), options: options, locale: locale) != nil
    }

    private static func currencyExpression(_ text: String, options: Options, locale: Locale) -> (Double, String, String?)? {
        let parts = splitTarget(text)
        var amountText = parts.0.trimmingCharacters(in: .whitespaces)
        let requestedTarget = parts.1.flatMap(currencyCode)
        if parts.1 != nil && requestedTarget == nil { return nil }
        var source: String?
        for (alias, code) in currencyAliases {
            if amountText.lowercased().hasSuffix(alias) {
                let end = amountText.index(amountText.endIndex, offsetBy: -alias.count)
                let candidate = String(amountText[..<end]).trimmingCharacters(in: .whitespaces)
                if !candidate.isEmpty {
                    amountText = candidate
                    source = code
                    break
                }
            }
            if amountText.lowercased().hasPrefix(alias) {
                let start = amountText.index(amountText.startIndex, offsetBy: alias.count)
                let candidate = String(amountText[start...]).trimmingCharacters(in: .whitespaces)
                if !candidate.isEmpty {
                    amountText = candidate
                    source = code
                    break
                }
            }
        }
        guard let source else { return nil }
        var arithmeticOptions = options
        arithmeticOptions.math = true
        guard let amount = arithmetic(amountText, options: arithmeticOptions, locale: locale) else { return nil }
        return (amount, source, requestedTarget)
    }

    private static func currencyCode(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespaces).uppercased()
        if value == "GRAM" { return "TON" }
        if currencyCodes.contains(value) { return value }
        return currencyAliases.first(where: { $0.0.caseInsensitiveCompare(value) == .orderedSame })?.1
    }

    private static func cachedCurrencyRates(now: Date) -> [String: Double]? {
        let defaults = UserDefaults.standard
        guard let date = defaults.object(forKey: currencyRatesDateKey) as? Date,
              now.timeIntervalSince(date) <= currencyRateMaxAge,
              let rates = defaults.dictionary(forKey: currencyRatesKey) as? [String: Double],
              rates["USD"] == 1 else { return nil }
        return rates
    }

    private static func requestCurrencyRates(now: Date, cachedRates: [String: Double]?) {
        currencyRateLock.lock()
        guard !currencyRateRequestInFlight, now.timeIntervalSince(lastCurrencyRateRequest) >= 30,
              cachedRates == nil || now.timeIntervalSince(UserDefaults.standard.object(forKey: currencyRatesDateKey) as? Date ?? .distantPast) >= 5 * 60 else {
            currencyRateLock.unlock()
            return
        }
        currencyRateRequestInFlight = true
        lastCurrencyRateRequest = now
        currencyRateLock.unlock()

        var request = URLRequest(url: URL(string: "https://api.coinbase.com/v2/exchange-rates?currency=USD")!)
        request.timeoutInterval = 12
        URLSession.shared.dataTask(with: request) { data, response, error in
            var updatedRates: [String: Double]?
            if error == nil, (response as? HTTPURLResponse)?.statusCode == 200,
               let data,
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let payload = object["data"] as? [String: Any],
               let rawRates = payload["rates"] as? [String: String] {
                var rates = rawRates.reduce(into: [String: Double]()) { result, item in
                    if currencyCodes.contains(item.key), let value = Double(item.value), value.isFinite, value > 0 {
                        result[item.key] = value
                    }
                }
                rates["USD"] = 1
                if rates.count > 1 { updatedRates = rates }
            }
            if let updatedRates {
                UserDefaults.standard.set(updatedRates, forKey: currencyRatesKey)
                UserDefaults.standard.set(Date(), forKey: currencyRatesDateKey)
            }
            currencyRateLock.lock()
            currencyRateRequestInFlight = false
            currencyRateLock.unlock()
            NotificationCenter.default.post(name: currencyRatesUpdated, object: nil, userInfo: ["available": updatedRates != nil])
        }.resume()
    }

    private struct Value {
        let number: Double
        var percent = false
    }

    private struct Parser {
        let characters: [Character]
        let angleUnit: AngleUnit
        let decimalComma: Bool
        var index = 0

        init(_ text: String, angleUnit: AngleUnit, decimalComma: Bool) {
            characters = Array(text)
            self.angleUnit = angleUnit
            self.decimalComma = decimalComma
        }

        var next: Character? { index < characters.count ? characters[index] : nil }
        mutating func skipSpaces() {
            while next?.isWhitespace == true { index += 1 }
        }
        var atEnd: Bool { characters[index...].allSatisfy(\.isWhitespace) }

        mutating func consume(_ tokens: String) -> Character? {
            skipSpaces()
            guard let next, tokens.contains(next) else { return nil }
            index += 1
            return next
        }

        mutating func expression() -> Value? {
            guard var lhs = product() else { return nil }
            while let op = consume("+-−") {
                guard let rhs = product() else { return nil }
                let amount = rhs.percent && !lhs.percent ? lhs.number * rhs.number : rhs.number
                lhs = Value(number: op == "+" ? lhs.number + amount : lhs.number - amount)
            }
            return lhs
        }

        mutating func product() -> Value? {
            guard var lhs = unary() else { return nil }
            while true {
                if let op = consume("*/×÷") {
                    guard let rhs = unary() else { return nil }
                    lhs = Value(number: op == "*" || op == "×" ? lhs.number * rhs.number : lhs.number / rhs.number)
                } else if lhs.percent, consumeWord("of") || consumeWord("от") {
                    guard let rhs = unary() else { return nil }
                    lhs = Value(number: lhs.number * rhs.number)
                } else {
                    return lhs
                }
            }
        }

        mutating func unary() -> Value? {
            if let sign = consume("+-−") {
                guard let value = unary() else { return nil }
                return Value(number: sign == "+" ? value.number : -value.number, percent: value.percent)
            }
            if consume("√") != nil {
                guard let value = unary() else { return nil }
                return Value(number: sqrt(value.number))
            }
            guard var lhs = atom() else { return nil }
            if consume("%") != nil {
                lhs = Value(number: lhs.number / 100, percent: true)
            }
            if consume("^") != nil {
                guard let rhs = unary() else { return nil }
                lhs = Value(number: pow(lhs.number, rhs.number))
            }
            return lhs
        }

        mutating func atom() -> Value? {
            if consume("(") != nil {
                guard let value = expression(), consume(")") != nil else { return nil }
                return value
            }
            if let number = number() { return Value(number: number) }
            let start = index
            while next?.isLetter == true { index += 1 }
            guard start != index else { return nil }
            let name = String(characters[start..<index])
            if name == "pi" || name == "π" { return Value(number: .pi) }
            if name == "e" { return Value(number: exp(1)) }
            guard consume("(") != nil, let first = expression() else { return nil }
            var arguments = [first.number]
            while consume(decimalComma ? ";" : ",;") != nil {
                guard let argument = expression() else { return nil }
                arguments.append(argument.number)
            }
            guard consume(")") != nil, arguments.allSatisfy(\.isFinite) else { return nil }
            if name == "min" { return Value(number: arguments.min() ?? first.number) }
            if name == "max" { return Value(number: arguments.max() ?? first.number) }
            guard arguments.count == 1 else { return nil }
            let x = first.number
            let angle = angleUnit == .degrees ? x * .pi / 180 : x
            switch name {
            case "abs": return Value(number: abs(x))
            case "round": return Value(number: x.rounded())
            case "sqrt": return Value(number: sqrt(x))
            case "log": return Value(number: log10(x))
            case "ln": return Value(number: log(x))
            case "sin": return Value(number: sin(angle))
            case "cos": return Value(number: cos(angle))
            case "tan": return Value(number: tan(angle))
            default: return nil
            }
        }

        mutating func consumeWord(_ word: String) -> Bool {
            skipSpaces()
            guard characters[index...].starts(with: word) else { return false }
            let end = index + word.count
            guard end == characters.count || !characters[end].isLetter else { return false }
            index = end
            return true
        }

        mutating func number() -> Double? {
            let start = index
            if next == "0", index + 1 < characters.count, let radix = ["x": 16, "b": 2, "o": 8][String(characters[index + 1])] {
                index += 2
                let digits = index
                while let next, next.isHexDigit { index += 1 }
                return UInt64(String(characters[digits..<index]), radix: radix).map(Double.init)
            }
            var digits = ""
            func digit(_ c: Character) -> String? { c.isNumber ? c.wholeNumberValue.flatMap { $0 < 10 ? String($0) : nil } : nil }
            while let next, let d = digit(next) { digits += d; index += 1 }
            if next == "." || (decimalComma && next == "," && index + 1 < characters.count && digit(characters[index + 1]) != nil) {
                digits += "."; index += 1
                while let next, let d = digit(next) { digits += d; index += 1 }
            }
            if let value = Double(digits) {
                if next == "e", index + 1 < characters.count {
                    let exponentStart = index
                    index += 1
                    var suffix = "e"
                    if next == "-" || next == "−" { suffix += "-"; index += 1 }
                    else if next == "+" { suffix += "+"; index += 1 }
                    let firstDigit = index
                    while let next, let d = digit(next) { suffix += d; index += 1 }
                    if index > firstDigit { return Double(digits + suffix) }
                    index = exponentStart
                }
                if next == "k" { index += 1; return value * 1_000 }
                return value
            }
            index = start
            return nil
        }
    }

    private enum DimensionKind { case length, mass, speed, temperature, duration }
    private struct Unit {
        let kind: DimensionKind
        let dimension: Dimension
        let label: String
    }

    private static let measures: [String: Unit] = {
        var values: [String: Unit] = [:]
        func add(_ kind: DimensionKind, _ dimension: Dimension, _ label: String, _ aliases: String...) {
            let unit = Unit(kind: kind, dimension: dimension, label: label)
            for alias in [label.lowercased()] + aliases { values[alias] = unit }
        }
        add(.length, UnitLength.millimeters, "mm", "мм")
        add(.length, UnitLength.centimeters, "cm", "см")
        add(.length, UnitLength.meters, "m", "meters", "metres", "м")
        add(.length, UnitLength.kilometers, "km", "kilometers", "kilometres", "км")
        add(.length, UnitLength.inches, "in", "inch", "inches", "дюймов")
        add(.length, UnitLength.feet, "ft", "foot", "feet", "футов")
        add(.length, UnitLength.yards, "yd", "yard", "yards")
        add(.length, UnitLength.miles, "mi", "mile", "miles", "миль")
        add(.mass, UnitMass.grams, "g", "grams", "г")
        add(.mass, UnitMass.kilograms, "kg", "kilograms", "кг")
        add(.mass, UnitMass.ounces, "oz", "ounce", "ounces")
        add(.mass, UnitMass.pounds, "lb", "lbs", "pound", "pounds", "фунтов")
        add(.speed, UnitSpeed.kilometersPerHour, "km/h", "kph", "км/ч")
        add(.speed, UnitSpeed.milesPerHour, "mph", "mi/h")
        add(.speed, UnitSpeed.metersPerSecond, "m/s", "м/с")
        add(.temperature, UnitTemperature.celsius, "°C", "celsius", "°с")
        add(.temperature, UnitTemperature.fahrenheit, "°F", "fahrenheit")
        add(.temperature, UnitTemperature.kelvin, "K", "kelvin")
        add(.duration, UnitDuration.seconds, "s", "sec", "seconds", "сек")
        add(.duration, UnitDuration.minutes, "min", "minutes", "мин")
        add(.duration, UnitDuration.hours, "h", "hr", "hours", "ч")
        return values
    }()

    private static let unitAliases = measures.keys.sorted { $0.count > $1.count }

    private static func unitResult(_ text: String, options: Options, locale: Locale) -> (Double, String)? {
        let parts = splitTarget(text)
        guard let alias = unitAliases.first(where: { parts.0.hasSuffix($0) }), let source = measures[alias],
              let amount = arithmetic(parts.0.dropLast(alias.count).trimmingCharacters(in: .whitespaces), options: options, locale: locale) else { return nil }
        let imperial: Bool
        switch options.measureSystem {
        case .automatic:
            let region: String?
            if #available(iOS 16.0, macOS 13.0, *) {
                region = locale.region?.identifier
            } else {
                region = locale.regionCode
            }
            imperial = ["US", "LR", "MM"].contains(region ?? "")
        case .metric: imperial = false
        case .imperial: imperial = true
        }
        let target: Unit?
        if let name = parts.1 {
            target = measures[name]
        } else {
            switch source.kind {
            case .length: target = measures[imperial ? "mi" : "km"]
            case .mass: target = measures[imperial ? "lb" : "kg"]
            case .speed: target = measures[imperial ? "mph" : "km/h"]
            case .temperature: target = measures[imperial ? "°f" : "°c"]
            case .duration: target = measures[source.label == "h" ? "min" : "h"]
            }
        }
        guard let target, target.kind == source.kind else { return nil }
        let base = source.dimension.converter.baseUnitValue(fromValue: amount)
        return (target.dimension.converter.value(fromBaseUnitValue: base), target.label)
    }

    private static func splitTarget(_ text: String) -> (String, String?) {
        for separator in [" to ", " в ", "→"] {
            if let range = text.range(of: separator) {
                return (text[..<range.lowerBound].trimmingCharacters(in: .whitespaces), text[range.upperBound...].trimmingCharacters(in: .whitespaces))
            }
        }
        return (text, nil)
    }

    private static let zoneIds = Dictionary(uniqueKeysWithValues: TimeZone.knownTimeZoneIdentifiers.map { ($0.lowercased(), $0) })
    private static let zonesByCity = Dictionary(grouping: TimeZone.knownTimeZoneIdentifiers) {
        ($0.split(separator: "/").last.map(String.init) ?? $0).lowercased().replacingOccurrences(of: "_", with: " ")
    }
    private static let localizedZones: [String: String] = [
        "токио": "Asia/Tokyo",
        "нью-йорк": "America/New_York",
        "нью йорк": "America/New_York",
        "лондон": "Europe/London",
        "москва": "Europe/Moscow",
        "париж": "Europe/Paris",
        "лос-анджелес": "America/Los_Angeles",
        "лос анджелес": "America/Los_Angeles",
        "киев": "Europe/Kyiv",
        "київ": "Europe/Kyiv",
        "берлин": "Europe/Berlin",
        "дубай": "Asia/Dubai"
    ]

    private static func zone(_ name: String) -> TimeZone? {
        let key = name.trimmingCharacters(in: .whitespaces)
        if let id = localizedZones[key] { return TimeZone(identifier: id) }
        if let id = zoneIds[key] { return TimeZone(identifier: id) }
        if let matches = zonesByCity[key], matches.count == 1 { return TimeZone(identifier: matches[0]) }
        return TimeZone(abbreviation: key.uppercased())
    }

    private static let timePattern = try! NSRegularExpression(pattern: #"^([0-9]{1,2})(?::([0-9]{2}))?\s*(am|pm)?\s+(?:in\s+|в\s+)?(.+)$"#)

    private static func timeResult(_ text: String, locale: Locale, localZone: TimeZone, now: Date) -> String? {
        let date: Date
        let destination: TimeZone
        if text.hasPrefix("now in ") || text.hasPrefix("сейчас в ") {
            let prefix = text.hasPrefix("now in ") ? "now in " : "сейчас в "
            guard let target = zone(String(text.dropFirst(prefix.count))) else { return nil }
            destination = target
            date = now
        } else {
            let parts = splitTarget(text)
            let sourceText = parts.0 as NSString
            guard let match = timePattern.firstMatch(in: parts.0, range: NSRange(location: 0, length: sourceText.length)) else { return nil }
            func group(_ index: Int) -> String? {
                let range = match.range(at: index)
                return range.location == NSNotFound ? nil : sourceText.substring(with: range)
            }
            guard var hour = group(1).flatMap(Int.init), let sourceName = group(4), let source = zone(sourceName) else { return nil }
            let minute = group(2).flatMap(Int.init) ?? 0
            if let period = group(3) {
                guard (1...12).contains(hour) else { return nil }
                hour = hour % 12 + (period == "pm" ? 12 : 0)
            } else {
                guard group(2) != nil, (0...23).contains(hour) else { return nil }
            }
            guard (0...59).contains(minute) else { return nil }
            if let name = parts.1 {
                guard let target = zone(name) else { return nil }
                destination = target
            } else {
                destination = localZone
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = source
            var components = calendar.dateComponents([.year, .month, .day], from: now)
            components.hour = hour
            components.minute = minute
            guard let localDate = calendar.date(from: components), calendar.component(.hour, from: localDate) == hour else { return nil }
            date = localDate
        }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = destination
        formatter.setLocalizedDateFormatFromTemplate("jmmz")
        return formatter.string(from: date)
    }
}
