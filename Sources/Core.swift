import Foundation

/// Set in build.sh, which writes it into the app bundle.
let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Sightglass"

// Models and parsers. Nothing here touches the network, the disk or the UI, so Tests/ can cover it.

enum ProviderID: String, CaseIterable, Identifiable {
    case claude, codex, grok, kimi, antigravity, nexus, openrouter
    var id: String { rawValue }

    var name: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .grok: return "Grok"
        case .kimi: return "Kimi"
        case .antigravity: return "Antigravity"
        case .nexus: return "Nexus"
        case .openrouter: return "OpenRouter"
        }
    }

    /// Read with a key the user adds, because it has no command-line tool that reports the balance.
    var usesKey: Bool { self == .openrouter }

    var binary: String { self == .antigravity ? "agy" : rawValue }

    var loginArguments: [String] { self == .claude ? ["auth", "login"] : ["login"] }

    var plansURL: URL {
        switch self {
        case .claude: return URL(string: "https://claude.com/pricing")!
        case .codex: return URL(string: "https://chatgpt.com/pricing")!
        case .grok: return URL(string: "https://grok.com/plans")!
        case .kimi: return URL(string: "https://www.kimi.com/code")!
        case .antigravity: return URL(string: "https://antigravity.google/pricing")!
        case .nexus: return URL(string: "https://nexus.fireworks.ai/plans")!
        case .openrouter: return URL(string: "https://openrouter.ai/settings/credits")!
        }
    }

    /// Where a subscriber buys credits. nil for Antigravity, which only sells them on some plans and doesn't say which one you have.
    var creditsURL: URL? {
        switch self {
        case .claude: return URL(string: "https://claude.ai/settings/usage")
        case .codex: return URL(string: "https://chatgpt.com/settings/usage")
        case .grok: return URL(string: "https://grok.com/?_s=usage")
        case .kimi: return URL(string: "https://www.kimi.com/membership/subscription?tab=quota")
        case .antigravity: return nil
        case .nexus: return URL(string: "https://nexus.fireworks.ai/settings/billing")
        case .openrouter: return URL(string: "https://openrouter.ai/settings/credits")
        }
    }

    /// Where to get the command-line tool, or the key.
    var installURL: URL {
        switch self {
        case .claude: return URL(string: "https://code.claude.com/docs/en/setup")!
        case .codex: return URL(string: "https://developers.openai.com/codex/cli")!
        case .grok: return URL(string: "https://docs.x.ai/build/overview")!
        case .kimi: return URL(string: "https://github.com/MoonshotAI/kimi-code")!
        case .antigravity: return URL(string: "https://antigravity.google/docs/cli")!
        case .nexus: return URL(string: "https://docs.fireworks.ai/nexus/cli")!
        case .openrouter: return URL(string: "https://openrouter.ai/settings/management-keys")!
        }
    }
}

struct UsageWindow: Identifiable, Equatable {
    var id: String
    var label: String
    var usedPercent: Double
    var resetsAt: Date?
    /// The provider's own wording, shown when the date could not be parsed.
    var resetText: String? = nil
    /// Limits that cover the whole plan drive the menu bar number; single-model limits do not.
    var isPlanWide = true
    /// false when the service names the limit but leaves out how much is used.
    var isReported = true

    var leftPercent: Double { min(100, max(0, 100 - usedPercent)) }
}

/// Bought usage that takes over when the plan's own limits run out.
struct Credits: Equatable {
    /// nil when the service says credits are in use but not how many are left.
    var amount: Double?
    /// nil when the service counts credits rather than money.
    var currency: String? = nil
    /// The most there's been since the last purchase. Services don't report it, so the store fills it in.
    var full: Double? = nil

    static let coinCount = 20

    /// How much of the pile is left, from 0 to 1. nil when the balance is unknown.
    var share: Double? {
        guard let amount else { return nil }
        guard let full, full > 0 else { return isEmpty ? 0 : 1 }
        return isEmpty ? 0 : min(1, amount / full)
    }

    var unit: String { currency == nil ? "credits" : "in credits" }

    var isEmpty: Bool { amount.map { $0 < 0.01 } ?? false }

    /// "12,543", "1.29M" or "$12.40". Rounds down, like the percentages.
    func figure(locale: Locale = .current) -> String? {
        guard let amount else { return nil }
        if let currency { return amount.formatted(.currency(code: currency).rounded(rule: .down).locale(locale)) }
        if amount >= 1_000_000 { return compact(amount, locale) }
        return amount.formatted(.number.precision(.fractionLength(0)).rounded(rule: .down).locale(locale))
    }

    /// For the menu bar: "12.5K", "940 cr" or "$12". Small counts say "cr" so they don't read as a percentage.
    func shortText(locale: Locale = .current) -> String {
        guard let amount, let figure = figure(locale: locale) else { return "cr" }
        if let currency {
            return amount < 10 ? figure : amount.formatted(.currency(code: currency).precision(.fractionLength(0)).rounded(rule: .down).locale(locale))
        }
        return amount < 1000 ? "\(figure) cr" : compact(amount, locale)
    }

    private func compact(_ amount: Double, _ locale: Locale) -> String {
        amount.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)).rounded(rule: .down).locale(locale))
    }
}

/// Remembers what a full pile of credits was, because services report only what's left.
struct CreditPile: Codable, Equatable {
    /// The highest balance since the last purchase.
    var full: Double
    var last: Double
    var currency: String? = nil

    /// The pile after a new reading. A service that reports no credits has none left.
    static func updated(_ pile: CreditPile?, with credits: Credits?) -> CreditPile? {
        guard let pile, credits == nil || credits?.currency == pile.currency else {
            return credits?.amount.map { CreditPile(full: $0, last: $0, currency: credits?.currency) }
        }
        guard let amount = credits.map(\.amount) ?? 0 else { return pile }
        // A rise smaller than one coin is a refund or rounding, not a purchase.
        let bought = amount > pile.last && amount - pile.last >= pile.full / Double(Credits.coinCount)
        return CreditPile(full: bought ? amount : max(pile.full, amount), last: amount, currency: pile.currency)
    }
}

struct Usage: Equatable {
    var plan: String?
    var windows: [UsageWindow]
    var credits: Credits? = nil
    /// Resets the user can choose to spend early. nil when the provider does not report them.
    var bankedResets: Int? = nil
    var bankedResetExpiry: Date? = nil

    /// The tightest plan-wide limit: what actually stops you first.
    var headline: UsageWindow? {
        let planWide = windows.filter(\.isPlanWide)
        return (planWide.isEmpty ? windows : planWide).min { $0.leftPercent < $1.leftPercent }
    }

    /// Set once the plan has run out and credits are what's left, or when there's no plan, only credits.
    var creditsInUse: Credits? { (headline?.leftPercent ?? 0) < 1 ? credits : nil }
}

enum ProviderStatus: Equatable {
    case loading
    case notInstalled
    case signedOut
    case noSubscription(plan: String?)
    case ready(Usage)
    case failed(String)
}

typealias JSONObject = [String: Any]

func parseJSONObject(_ text: String) -> JSONObject? {
    (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? JSONObject
}

private func number(_ value: Any?) -> Double? {
    if let n = value as? NSNumber { return n.doubleValue }
    if let s = value as? String { return Double(s) }
    return nil
}

func parseISODate(_ text: String) -> Date? {
    let parser = ISO8601DateFormatter()
    if let date = parser.date(from: text) { return date }
    parser.formatOptions.insert(.withFractionalSeconds)
    return parser.date(from: text)
}

func isFreePlan(_ plan: String?) -> Bool {
    guard let plan = plan?.lowercased() else { return true }
    return ["", "free", "none"].contains(plan)
}

func displayPlan(_ raw: String?) -> String? {
    guard let raw, !raw.isEmpty, raw != "unknown" else { return nil }
    let known = ["promax": "Pro Max", "prolite": "Pro Lite"]
    if let name = known[raw.lowercased()] { return name }
    return raw.split(whereSeparator: { $0 == "_" || $0 == " " })
        .map { $0.first!.uppercased() + $0.dropFirst() }
        .joined(separator: " ")
}

// MARK: - Claude

enum ClaudeParser {
    /// `auth`: output of `claude auth status`. `usage`: the text of `claude -p /usage`, nil if not run yet.
    /// Returns nil when the auth status alone cannot settle it and the usage text is needed.
    static func status(auth: JSONObject, usage: String?, now: Date = Date()) -> ProviderStatus? {
        guard auth["loggedIn"] as? Bool == true else { return .signedOut }
        guard let usage else { return nil }

        let subscription = auth["subscriptionType"] as? String
        let windows = parseWindows(usage, now: now)
        if !windows.isEmpty {
            // Claude says when it has moved on to credits, which it calls overages here, but not the balance.
            return .ready(Usage(plan: displayPlan(auth["planTier"] as? String ?? subscription), windows: windows,
                                credits: usage.contains("using your overages") ? Credits() : nil))
        }
        if isFreePlan(subscription) {
            let usesAPIKey = auth["authMethod"] as? String != "claude.ai"
            return .noSubscription(plan: usesAPIKey ? "API key" : "Free")
        }
        return .failed("Claude didn't report any limits.")
    }

    // "Current week (all models): 36% used · day 1 of 7 · resets Jan 6, 2027 at 4am (America/Los_Angeles)"
    static func parseWindows(_ text: String, now: Date = Date()) -> [UsageWindow] {
        let line = #/^\s*Current (?<name>[^:]+):\s*(?<used>\d+(?:\.\d+)?)% used(?<rest>.*)$/#
        let reset = #/resets (?<when>.+?)(?:\s*\((?<zone>[^)]+)\))?\s*$/#
        return text.split(separator: "\n").compactMap { raw in
            guard let m = raw.wholeMatch(of: line), let used = Double(m.used) else { return nil }
            let name = String(m.name)
            var date: Date?, wording: String?
            if let r = m.rest.firstMatch(of: reset) {
                let zone = r.zone.flatMap { TimeZone(identifier: String($0)) } ?? .current
                date = parseResetDate(String(r.when), zone: zone, now: now)
                wording = String(r.when)
            }
            return UsageWindow(id: name, label: label(name), usedPercent: used, resetsAt: date,
                               resetText: wording, isPlanWide: name == "session" || name.contains("all models") || name == "week")
        }
    }

    private static func label(_ name: String) -> String {
        if name == "session" { return "Session" }
        if name == "week (all models)" || name == "week" { return "Weekly" }
        if let m = name.wholeMatch(of: #/week \((?<scope>[^)]+)\)/#) { return "Weekly, \(m.scope)" }
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// Accepts "Jan 6, 2027 at 4am", "Jan 6 at 4:30am", "Jan 6, 4am", "4:30pm". Without a year or
    /// a day, it means the next time that moment comes round.
    static func parseResetDate(_ text: String, zone: TimeZone, now: Date) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = zone
        parser.calendar = calendar
        parser.isLenient = false
        // February 29 must parse in formats that carry no year.
        parser.defaultDate = calendar.date(from: DateComponents(year: 2028, month: 1, day: 1))

        let clean = text.replacingOccurrences(of: " at ", with: ", ")
            .replacingOccurrences(of: "\u{202F}", with: "")
            .replacingOccurrences(of: #"(?i)\s+(am|pm)"#, with: "$1", options: .regularExpression)
        for time in ["h:mma", "ha", "HH:mm"] {
            parser.dateFormat = "MMM d, yyyy, " + time
            if let date = parser.date(from: clean) { return date }
            parser.dateFormat = "MMM d, " + time
            if let date = parser.date(from: clean) {
                let parts = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
                return calendar.nextDate(after: now, matching: parts, matchingPolicy: .nextTime)
            }
            parser.dateFormat = time
            if let date = parser.date(from: clean) {
                let parts = calendar.dateComponents([.hour, .minute], from: date)
                return calendar.nextDate(after: now, matching: parts, matchingPolicy: .nextTime)
            }
        }
        return nil
    }
}

// MARK: - Codex

enum CodexParser {
    /// `account`: result of `account/read`. `limits`: result of `account/rateLimits/read`, nil if not asked yet.
    static func status(account: JSONObject, limits: JSONObject?) -> ProviderStatus? {
        guard let info = account["account"] as? JSONObject else { return .signedOut }
        guard info["type"] as? String == "chatgpt" else { return .noSubscription(plan: "API key") }
        let plan = info["planType"] as? String
        if isFreePlan(plan) { return .noSubscription(plan: "Free") }
        guard let limits else { return nil }

        let main = limits["rateLimits"] as? JSONObject ?? [:]
        let mainID = main["limitId"] as? String ?? "codex"
        var windows = parseWindows(main, id: mainID, planWide: true)
        let others = limits["rateLimitsByLimitId"] as? [String: JSONObject] ?? [:]
        for (id, limit) in others.sorted(by: { $0.key < $1.key }) where id != mainID {
            windows += parseWindows(limit, id: id, planWide: false)
        }

        let credits = main["credits"] as? JSONObject
        let hasCredits = credits?["hasCredits"] as? Bool == true && credits?["unlimited"] as? Bool != true
        let balance = hasCredits ? number(credits?["balance"]) ?? 0 : 0
        let banked = limits["rateLimitResetCredits"] as? JSONObject
        let expiries = (banked?["credits"] as? [JSONObject] ?? []).compactMap { number($0["expiresAt"]) }
        guard !windows.isEmpty else { return .failed("Codex didn't report any limits.") }
        return .ready(Usage(plan: displayPlan(plan), windows: windows,
                            credits: balance >= 1 ? Credits(amount: balance) : nil,
                            bankedResets: number(banked?["availableCount"]).map { Int($0) },
                            bankedResetExpiry: expiries.min().map { Date(timeIntervalSince1970: $0) }))
    }

    private static func parseWindows(_ limit: JSONObject, id: String, planWide: Bool) -> [UsageWindow] {
        ["primary", "secondary"].compactMap { slot in
            guard let w = limit[slot] as? JSONObject, let used = number(w["usedPercent"]) else { return nil }
            var label = windowLabel(minutes: number(w["windowDurationMins"]).map { Int($0) })
            if !planWide { label += ", " + (limit["limitName"] as? String ?? id) }
            return UsageWindow(id: "\(id).\(slot)", label: label, usedPercent: used,
                               resetsAt: number(w["resetsAt"]).map { Date(timeIntervalSince1970: $0) },
                               isPlanWide: planWide)
        }
    }

    static func windowLabel(minutes: Int?) -> String {
        guard let minutes, minutes > 0 else { return "Limit" }
        switch minutes {
        case 10080: return "Weekly"
        case 1440: return "Daily"
        case 40320...44640: return "Monthly"
        default:
            if minutes % 1440 == 0 { return "\(minutes / 1440)-day" }
            if minutes % 60 == 0 { return "\(minutes / 60)-hour" }
            return "\(minutes)-minute"
        }
    }
}

// MARK: - Grok

enum GrokParser {
    /// `response`: the whole JSON-RPC reply to `_x.ai/billing`, because signed-out arrives as an error.
    static func status(response: JSONObject) -> ProviderStatus {
        if let error = response["error"] as? JSONObject {
            let message = error["message"] as? String ?? "Unknown error"
            if message.localizedCaseInsensitiveContains("authentication") { return .signedOut }
            return .failed("Grok: \(message)")
        }
        guard let result = response["result"] as? JSONObject else { return .failed("Grok sent an unreadable reply.") }
        let tier = result["subscription_tier"] as? String
        let config = result["config"] as? JSONObject ?? [:]
        let used = number(config["creditUsagePercent"])
        if isFreePlan(tier), tier != nil || used == nil { return .noSubscription(plan: "Free") }
        let period = config["currentPeriod"] as? JSONObject
        let kind = (period?["type"] as? String ?? "").replacingOccurrences(of: "USAGE_PERIOD_TYPE_", with: "")
        let end = (period?["end"] ?? config["billingPeriodEnd"]) as? String
        guard used != nil || end != nil else { return .failed("Grok didn't report how much you've used.") }
        let prepaid = number((config["prepaidBalance"] as? JSONObject)?["val"]) ?? 0 // US cents
        return .ready(Usage(plan: displayPlan(tier),
                            windows: [UsageWindow(id: "grok", label: kind.isEmpty ? "Limit" : kind.capitalized,
                                                  // Never guess 0% used. The number is missing on a new plan, but maybe at other times too.
                                                  usedPercent: used ?? 0, resetsAt: end.flatMap(parseISODate), isReported: used != nil)],
                            credits: prepaid > 0 ? Credits(amount: prepaid / 100, currency: "USD") : nil))
    }
}

// MARK: - Kimi

enum KimiParser {
    /// Each argument is the `data` of a reply from Kimi's local server. `user` and `cards` may be missing.
    static func status(usage: JSONObject, user: JSONObject?, cards: JSONObject?) -> ProviderStatus {
        if usage["kind"] as? String == "error" {
            if number(usage["status"]) == 401 { return .signedOut }
            return .failed("Kimi: \(usage["message"] as? String ?? "unknown error")")
        }
        let info = user?["userInfo"] as? JSONObject
        // The same cut-offs Kimi's own app uses to tell a free account from a paid one.
        if let level = number(info?["userLevel"]), level <= (number(info?["goodsVersion"]) == 2 ? 15 : 10) {
            return .noSubscription(plan: "Free")
        }
        let quota = usage["quota"] as? JSONObject
        let limits = quota?["usages"] as? JSONObject ?? [:]
        let windows = [("limit5h", "5-hour"), ("limit7d", "Weekly"), ("monthTotal", "Monthly")].compactMap { key, label -> UsageWindow? in
            guard let entry = limits[key] as? JSONObject, let ratio = number(entry["usedRatio"]) else { return nil }
            return UsageWindow(id: key, label: label, usedPercent: ratio * 100, resetsAt: (entry["resetAt"] as? String).flatMap(parseISODate))
        }
        guard !windows.isEmpty else { return .failed("Kimi didn't report any limits.") }
        let available = cards?["available_cards"] as? [JSONObject]
        let extra = quota?["extraUsage"] as? JSONObject
        let cents = number(extra?["balanceCents"]) ?? 0
        return .ready(Usage(plan: displayPlan(info?["userLevelName"] as? String), windows: windows,
                            credits: cents > 0 ? Credits(amount: cents / 100, currency: extra?["currency"] as? String ?? "USD") : nil,
                            bankedResets: available?.count,
                            bankedResetExpiry: available?.compactMap { ($0["expired_at"] as? String).flatMap(parseISODate) }.min()))
    }
}

// MARK: - Antigravity

enum AntigravityParser {
    /// `output`: everything `agy usage --json` printed. Signed-out arrives as plain text.
    static func status(output: String) -> ProviderStatus {
        guard let line = output.split(separator: "\n").last(where: { $0.hasPrefix("{") }), let reply = parseJSONObject(String(line)) else {
            if output.localizedCaseInsensitiveContains("sign in") || output.localizedCaseInsensitiveContains("not signed in") { return .signedOut }
            return .failed("Antigravity's usage was unreadable.")
        }
        let data = (reply["command"] as? JSONObject)?["data"] as? JSONObject
        let groups = data?["groups"] as? [JSONObject] ?? []
        var windows: [UsageWindow] = []
        for (index, group) in groups.enumerated() {
            for bucket in group["buckets"] as? [JSONObject] ?? [] {
                guard let left = number(bucket["remaining_fraction"]) else { continue }
                var label = (bucket["window"] as? String ?? "limit").replacingOccurrences(of: "5h", with: "5-hour")
                label = label.prefix(1).uppercased() + label.dropFirst()
                let name = (group["name"] as? String ?? "").replacingOccurrences(of: " Models", with: "")
                if groups.count > 1, !name.isEmpty { label += ", \(name)" }
                // A reset time at or before 1970 means none is scheduled.
                let reset = (bucket["reset_time"] as? String).flatMap(parseISODate).flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
                windows.append(UsageWindow(id: bucket["id"] as? String ?? "\(index).\(label)", label: label, usedPercent: (1 - left) * 100,
                                           resetsAt: reset, isPlanWide: index == 0))
            }
        }
        guard !windows.isEmpty else { return .failed("Antigravity didn't report any limits.") }
        return .ready(Usage(plan: nil, windows: windows))
    }
}

// MARK: - Nexus

enum NexusParser {
    /// `report`: output of `nexus status --json`. `usage`: the percentages that command saves, nil if it saved none.
    static func status(report: JSONObject, usage: JSONObject?, now: Date = Date()) -> ProviderStatus {
        guard let auth = report["auth"] as? JSONObject else { return .failed("Nexus's status was unreadable.") }
        guard let signedIn = auth["signedIn"] as? Bool else { return .failed("Nexus couldn't reach Fireworks.") }
        guard signedIn else { return .signedOut }
        // After a failed read, an old file is still there. Its numbers mustn't pass for new ones.
        guard let usage, let saved = number(usage["fetchedAt"]), abs(now.timeIntervalSince1970 - saved / 1000) < 120 else {
            return .failed("Nexus didn't report your usage.")
        }
        if usage["status"] as? String == "none" { return .noSubscription(plan: nil) }
        let windows = [("sessionUsedPercent", "5-hour"), ("monthlyUsedPercent", "Monthly")].compactMap { key, label in
            number(usage[key]).map { UsageWindow(id: key, label: label, usedPercent: $0, resetsAt: nil) }
        }
        guard !windows.isEmpty else { return .failed("Nexus doesn't report limits for this plan.") }
        let standing = (report["creditStanding"] as? JSONObject)?["status"] as? String
        return .ready(Usage(plan: nil, windows: windows, credits: standing == "available" ? Credits() : nil))
    }
}

extension NexusParser {
    /// Fills in reset times from Fireworks' own reply, which the tool reads but doesn't pass on.
    static func adding(resets reply: JSONObject?, to status: ProviderStatus) -> ProviderStatus {
        guard case .ready(var usage) = status, let reply else { return status }
        for (index, window) in usage.windows.enumerated() {
            let source = reply[window.id == "monthlyUsedPercent" ? "monthly" : "rollingWindow"] as? JSONObject
            usage.windows[index].resetsAt = (source?["endTime"] as? String).flatMap(parseISODate)
        }
        return .ready(usage)
    }
}

// MARK: - OpenRouter

enum OpenRouterParser {
    /// The reply to `/api/v1/credits`. `code` is nil when there was no answer.
    static func status(code: Int?, body: JSONObject) -> ProviderStatus {
        switch code {
        case nil: return .failed("Couldn't reach OpenRouter.")
        case 401: return .failed("OpenRouter didn't accept the key.")
        case 403: return .failed("This key can't see your balance. Use a read-only management key.")
        case 200:
            guard let data = body["data"] as? JSONObject, let bought = number(data["total_credits"]), let used = number(data["total_usage"]) else {
                return .failed("OpenRouter's balance was unreadable.")
            }
            // Free grants can be limited to certain models, so they only count when nothing was bought.
            let granted = number(data["grant_credits"]) ?? 0
            if bought <= 0, granted <= 0 { return .noSubscription(plan: nil) }
            let left = bought > 0 ? bought - used : granted - (number(data["grant_usage"]) ?? 0)
            return .ready(Usage(plan: nil, windows: [], credits: Credits(amount: max(0, left), currency: "USD")))
        case let code?: return .failed("OpenRouter had a problem (\(code)).")
        }
    }
}

// MARK: - Display helpers

/// "5d 6h", "3h 12m", "8m", or "now".
func countdown(to date: Date, from now: Date) -> String {
    let minutes = Int((date.timeIntervalSince(now) / 60).rounded(.up))
    if minutes <= 0 { return "now" }
    let (d, h, m) = (minutes / 1440, minutes % 1440 / 60, minutes % 60)
    if d > 0 { return h > 0 ? "\(d)d \(h)h" : "\(d)d" }
    if h > 0 { return m > 0 ? "\(h)h \(m)m" : "\(h)h" }
    return "\(m)m"
}

/// Rounds down so the app never claims more headroom than there is.
func percentText(_ value: Double) -> String { "\(Int(value.rounded(.down)))%" }
