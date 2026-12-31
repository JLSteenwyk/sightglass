import AppKit
import Security
import SwiftUI

// A plain executable, because XCTest needs full Xcode. `./build.sh test` runs it.
// `./build.sh live` also prints what the real CLIs report. Pass a folder to save panel pictures.

var failures = 0
func check<T: Equatable>(_ name: String, _ got: T, _ want: T) {
    if got == want { print("ok    \(name)") } else { failures += 1; print("FAIL  \(name)\n      got  \(got)\n      want \(want)") }
}
func json(_ s: String) -> JSONObject { parseJSONObject(s)! }

let iso = ISO8601DateFormatter()
let now = iso.date(from: "2026-12-31T06:00:00Z")!
let pacific = TimeZone(identifier: "America/Los_Angeles")!

// MARK: Claude

let claudeIn = json(#"{"loggedIn":true,"authMethod":"claude.ai","subscriptionType":"max","planTier":"max_20x"}"#)
let claudeText = """
You are currently using your subscription to power your Claude Code usage

Current session: 12.5% used · resets 1:30am (America/Los_Angeles)
Current week (all models): 36% used · day 1 of 7 · resets Jan 6, 2027 at 4am (America/Los_Angeles)
Current week (Fable): 100% used · resets Jan 6, 2027 at 4am (America/Los_Angeles)

What's contributing to your usage?
  72%  Start fresh when you switch tasks · run /clear
"""
let weekly = iso.date(from: "2027-01-06T12:00:00Z")!
let claude = ClaudeParser.status(auth: claudeIn, usage: claudeText, now: now)
if case .ready(let usage)? = claude {
    check("claude labels", usage.windows.map(\.label), ["Session", "Weekly", "Weekly, Fable"])
    check("claude left", usage.windows.map(\.leftPercent), [87.5, 64, 0])
    check("claude resets", usage.windows.map(\.resetsAt), [iso.date(from: "2026-12-31T09:30:00Z")!, weekly, weekly])
    check("claude plan", usage.plan, "Max 20x")
    check("claude headline ignores a single-model limit", usage.headline?.label, "Weekly")
} else { check("claude ready", "\(String(describing: claude))", "ready") }
let overages = "You are currently using your overages to power your Claude Code usage. We will automatically switch you back\n\nCurrent week (all models): 100% used · resets Jan 6, 2027 at 4am (America/Los_Angeles)"
if case .ready(let usage)? = ClaudeParser.status(auth: claudeIn, usage: overages, now: now) {
    check("claude on credits, balance unknown", usage.creditsInUse, Credits())
} else { check("claude overages", "no", "ready") }
check("claude signed out", ClaudeParser.status(auth: json(#"{"loggedIn":false,"authMethod":"none"}"#), usage: nil), .signedOut)
check("claude needs usage text", ClaudeParser.status(auth: claudeIn, usage: nil), nil)
check("claude free", ClaudeParser.status(auth: json(#"{"loggedIn":true,"authMethod":"claude.ai","subscriptionType":"free"}"#), usage: ""), .noSubscription(plan: "Free"))
check("claude api key", ClaudeParser.status(auth: json(#"{"loggedIn":true,"authMethod":"console"}"#), usage: ""), .noSubscription(plan: "API key"))
check("claude paid but no limits", ClaudeParser.status(auth: claudeIn, usage: "nope"), .failed("Claude didn't report any limits."))
for (text, want) in ["Jan 6 at 4:30am": "2027-01-06T12:30:00Z", "Jan 6, 4am": "2027-01-06T12:00:00Z",
                     "10pm": "2027-01-01T06:00:00Z", "11:59 PM": "2026-12-31T07:59:00Z", "Jan 6, 2027, 4:05 pm": "2027-01-07T00:05:00Z"] {
    check("claude date \(text)", ClaudeParser.parseResetDate(text, zone: pacific, now: now), iso.date(from: want))
}
check("claude unreadable date", ClaudeParser.parseResetDate("soon", zone: pacific, now: now), nil)

// MARK: Codex

let codexIn = json(#"{"account":{"type":"chatgpt","planType":"promax"},"requiresOpenaiAuth":true}"#)
let codexLimits = json("""
{"rateLimits":{"limitId":"codex","primary":{"usedPercent":79,"windowDurationMins":10080,"resetsAt":1799199718},"secondary":null,
 "credits":{"hasCredits":true,"unlimited":false,"balance":"1250.5000000000"}},
 "rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":79,"windowDurationMins":10080,"resetsAt":1799199718}},
  "mini":{"limitId":"mini","limitName":"Mini","primary":{"usedPercent":95,"windowDurationMins":300,"resetsAt":1799199718}}},
 "rateLimitResetCredits":{"availableCount":2,"credits":[{"id":"a","expiresAt":1799900000},{"id":"b","expiresAt":1799800000}]}}
""")
if case .ready(let usage)? = CodexParser.status(account: codexIn, limits: codexLimits) {
    check("codex labels", usage.windows.map(\.label), ["Weekly", "5-hour, Mini"])
    check("codex left", usage.windows.map(\.leftPercent), [21, 5])
    check("codex reset", usage.windows[0].resetsAt, Date(timeIntervalSince1970: 1_799_199_718))
    check("codex headline", usage.headline?.label, "Weekly")
    check("codex plan", usage.plan, "Pro Max")
    check("codex credits", usage.credits, Credits(amount: 1250.5))
    check("credits wait until the plan runs out", usage.creditsInUse, nil)
    check("codex early resets", usage.bankedResets, 2)
    check("codex earliest expiry", usage.bankedResetExpiry, Date(timeIntervalSince1970: 1_799_800_000))
} else { check("codex ready", "no", "ready") }
func codexUsedUp(_ credits: String) -> Usage? {
    let limits = json("{\"rateLimits\":{\"limitId\":\"codex\",\"primary\":{\"usedPercent\":100,\"windowDurationMins\":10080},\"credits\":\(credits)}}")
    guard case .ready(let usage)? = CodexParser.status(account: codexIn, limits: limits) else { return nil }
    return usage
}
check("codex used up switches to credits", codexUsedUp(#"{"hasCredits":true,"unlimited":false,"balance":"1250.5"}"#)?.creditsInUse, Credits(amount: 1250.5))
check("codex used up without credits stays used up", [#"{"hasCredits":false,"balance":"0"}"#, #"{"hasCredits":true,"balance":"0.4"}"#, "null"].map { codexUsedUp($0)?.credits }, [nil, nil, nil])
check("codex signed out", CodexParser.status(account: json(#"{"account":null,"requiresOpenaiAuth":true}"#), limits: nil), .signedOut)
check("codex free", CodexParser.status(account: json(#"{"account":{"type":"chatgpt","planType":"free"}}"#), limits: nil), .noSubscription(plan: "Free"))
check("codex api key", CodexParser.status(account: json(#"{"account":{"type":"apiKey"}}"#), limits: nil), .noSubscription(plan: "API key"))
check("codex empty limits", CodexParser.status(account: codexIn, limits: [:]), .failed("Codex didn't report any limits."))

// MARK: Grok

let period = #""currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY","end":"2027-01-03T00:00:00+00:00"}"#
check("grok free", GrokParser.status(response: json("{\"result\":{\"config\":{\(period)},\"subscription_tier\":\"Free\"}}")), .noSubscription(plan: "Free"))
check("grok signed out", GrokParser.status(response: json(#"{"error":{"code":-32000,"message":"Authentication required"}}"#)), .signedOut)
check("grok paid", GrokParser.status(response: json("{\"result\":{\"config\":{\"creditUsagePercent\":40.5,\(period)},\"subscription_tier\":\"SuperGrok\"}}")),
      .ready(Usage(plan: "SuperGrok", windows: [UsageWindow(id: "grok", label: "Weekly", usedPercent: 40.5, resetsAt: iso.date(from: "2027-01-03T00:00:00Z"))])))
if case .ready(let usage) = GrokParser.status(response: json("{\"result\":{\"config\":{\"creditUsagePercent\":100,\"prepaidBalance\":{\"val\":1240},\(period)},\"subscription_tier\":\"SuperGrok\"}}")) {
    check("grok credits are in cents", usage.creditsInUse, Credits(amount: 12.4, currency: "USD"))
} else { check("grok credits", "no", "ready") }
let grokUnreported = GrokParser.status(response: json("{\"result\":{\"config\":{\(period),\"prepaidBalance\":{\"val\":0}},\"subscription_tier\":\"SuperGrok Heavy\"}}"))
check("grok paid without a number keeps the plan and reset", grokUnreported,
      .ready(Usage(plan: "SuperGrok Heavy", windows: [UsageWindow(id: "grok", label: "Weekly", usedPercent: 0, resetsAt: iso.date(from: "2027-01-03T00:00:00Z"), isReported: false)])))
check("grok paid without anything", GrokParser.status(response: json(#"{"result":{"config":{},"subscription_tier":"SuperGrok"}}"#)), .failed("Grok didn't report how much you've used."))

// MARK: Kimi

let kimiPaid = json(#"{"kind":"ok","userInfo":{"userLevel":20,"userLevelName":"Allegretto","goodsVersion":2}}"#)
let kimiUsage = json(#"{"kind":"ok","quota":{"usages":{"limit5h":{"usedRatio":0.25,"resetAt":"2026-12-31T09:00:00.000Z"},"limit7d":{"usedRatio":0.5,"resetAt":"2027-01-03T00:00:00Z"},"monthCode":{"usedRatio":0.9}},"extraUsage":null}}"#)
let kimiCards = json(#"{"kind":"ok","available_cards":[{"id":"a","expired_at":"2027-01-09T00:00:00Z"},{"id":"b","expired_at":"2027-01-05T00:00:00Z"}],"history_cards":[{"id":"c","expired_at":"2026-01-05T00:00:00Z"}]}"#)
check("kimi paid", KimiParser.status(usage: kimiUsage, user: kimiPaid, cards: kimiCards),
      .ready(Usage(plan: "Allegretto", windows: [UsageWindow(id: "limit5h", label: "5-hour", usedPercent: 25, resetsAt: iso.date(from: "2026-12-31T09:00:00Z")),
                                                 UsageWindow(id: "limit7d", label: "Weekly", usedPercent: 50, resetsAt: iso.date(from: "2027-01-03T00:00:00Z"))],
                   bankedResets: 2, bankedResetExpiry: iso.date(from: "2027-01-05T00:00:00Z"))))
let kimiExtra = json(#"{"kind":"ok","quota":{"usages":{"limit5h":{"usedRatio":1}},"extraUsage":{"balanceCents":2500,"totalCents":5000,"currency":"CNY"}}}"#)
if case .ready(let usage) = KimiParser.status(usage: kimiExtra, user: kimiPaid, cards: nil) {
    check("kimi extra usage", usage.creditsInUse, Credits(amount: 25, currency: "CNY"))
} else { check("kimi extra usage", "no", "ready") }
check("kimi without account details still reads", { if case .ready = KimiParser.status(usage: kimiUsage, user: nil, cards: nil) { return true } else { return false } }(), true)
check("kimi signed out", KimiParser.status(usage: json(#"{"kind":"error","status":401,"message":"No token"}"#), user: nil, cards: nil), .signedOut)
check("kimi server trouble", KimiParser.status(usage: json(#"{"kind":"error","status":500,"message":"Busy"}"#), user: nil, cards: nil), .failed("Kimi: Busy"))
check("kimi free", [(10, 1), (15, 2), (15, 1)].map { level, version in
    KimiParser.status(usage: kimiUsage, user: json("{\"userInfo\":{\"userLevel\":\(level),\"goodsVersion\":\(version)}}"), cards: nil) == .noSubscription(plan: "Free")
}, [true, true, false])
check("kimi no limits", KimiParser.status(usage: json(#"{"kind":"ok","quota":{"usages":{}}}"#), user: kimiPaid, cards: nil), .failed("Kimi didn't report any limits."))

// MARK: Antigravity

func agy(_ groups: String) -> String { "Checking…\n{\"status\":\"SUCCESS\",\"command\":{\"name\":\"usage\",\"data\":{\"groups\":[\(groups)]}}}\n" }
let gemini = #"{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","window":"weekly","remaining_fraction":0.75,"reset_time":"2027-01-07T06:49:13Z"},{"id":"gemini-5h","window":"5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}]}"#
let others = #"{"name":"Other Models","buckets":[{"id":"o","window":"weekly","remaining_fraction":0,"reset_time":"2027-01-07T06:49:13Z"}]}"#
if case .ready(let usage) = AntigravityParser.status(output: agy(gemini)) {
    check("antigravity labels", usage.windows.map(\.label), ["Weekly", "5-hour"])
    check("antigravity left", usage.windows.map(\.leftPercent), [75, 100])
    check("antigravity resets", usage.windows.map(\.resetsAt), [iso.date(from: "2027-01-07T06:49:13Z"), nil])
} else { check("antigravity ready", "no", "ready") }
if case .ready(let usage) = AntigravityParser.status(output: agy(gemini + "," + others)) {
    check("antigravity names its groups", usage.windows.map(\.label), ["Weekly, Gemini", "5-hour, Gemini", "Weekly, Other"])
    check("antigravity headline is the main group", usage.headline?.label, "Weekly, Gemini")
} else { check("antigravity groups", "no", "ready") }
check("antigravity signed out", AntigravityParser.status(output: "Error: Please sign in to view account usage. Launch the CLI without arguments to sign in.\n"), .signedOut)
check("antigravity unreadable", AntigravityParser.status(output: "boom"), .failed("Antigravity's usage was unreadable."))
check("antigravity no limits", AntigravityParser.status(output: agy("")), .failed("Antigravity didn't report any limits."))

// MARK: Nexus

func nexus(_ auth: String, _ usage: String?, credit: String = "null", age: Double = 5) -> ProviderStatus {
    let saved = usage.map { json("{\"fetchedAt\":\(Int((now.timeIntervalSince1970 - age) * 1000)),\($0)}") }
    return NexusParser.status(report: json("{\"auth\":{\"signedIn\":\(auth)},\"creditStanding\":\(credit)}"), usage: saved, now: now)
}
let nexusUsage = #""status":"ok","monthlyUsedPercent":48.87,"sessionUsedPercent":2.4"#
let nexusOut = #""status":"ok","monthlyUsedPercent":100,"sessionUsedPercent":3"#
func nexusWindows(_ session: Double?, _ monthly: Double) -> [UsageWindow] {
    [session.map { UsageWindow(id: "sessionUsedPercent", label: "5-hour", usedPercent: $0) }, UsageWindow(id: "monthlyUsedPercent", label: "Monthly", usedPercent: monthly)].compactMap { $0 }
}
check("nexus limits", nexus("true", nexusUsage), .ready(Usage(plan: nil, windows: nexusWindows(2.4, 48.87))))
check("nexus with no session open", nexus("true", #""status":"ok","monthlyUsedPercent":30,"sessionUsedPercent":null"#), .ready(Usage(plan: nil, windows: nexusWindows(nil, 30))))
check("nexus on credits", nexus("true", nexusOut, credit: #"{"status":"available","limit":"monthly"}"#), .ready(Usage(plan: nil, windows: nexusWindows(3, 100), credits: Credits())))
check("nexus out of credits too", nexus("true", nexusOut, credit: #"{"status":"depleted","limit":"monthly"}"#), .ready(Usage(plan: nil, windows: nexusWindows(3, 100))))
check("nexus signed out", nexus("false", nexusUsage), .signedOut)
check("nexus without a plan", nexus("true", #""status":"none""#), .noSubscription(plan: nil))
check("nexus offline", nexus("null", nil), .failed("Nexus couldn't reach Fireworks."))
check("nexus never passes off old numbers as new", [nexus("true", nexusUsage, age: 600), nexus("true", nil)], [.failed("Nexus didn't report your usage."), .failed("Nexus didn't report your usage.")])
check("nexus plan without limits", nexus("true", #""status":"ok","monthlyUsedPercent":null,"sessionUsedPercent":null"#), .failed("Nexus doesn't report limits for this plan."))

// MARK: Keys, and the two things read directly

/// Stands in for the internet: answers from `replies` and notes every request.
final class StubServer: URLProtocol {
    nonisolated(unsafe) static var replies: [String: (code: Int, body: String)] = [:]
    nonisolated(unsafe) static var requests: [URLRequest] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        Self.requests.append(request)
        guard let reply = Self.replies[url.host! + url.path] else { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
        let isRedirect = reply.code == 302
        let response = HTTPURLResponse(url: url, statusCode: reply.code, httpVersion: nil, headerFields: isRedirect ? ["Location": reply.body] : nil)!
        if isRedirect { client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: reply.body)!), redirectResponse: response) }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: isRedirect ? Data() : Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
API.session = API.makeSession(protocols: [StubServer.self])

func openRouter(_ code: Int, _ body: String) -> ProviderStatus {
    StubServer.replies = ["openrouter.ai/api/v1/credits": (code, body)]
    return API.openRouter(key: "test-key")
}
func dollars(_ amount: Double, full: Double? = nil) -> ProviderStatus { .ready(Usage(plan: nil, windows: [], credits: Credits(amount: amount, currency: "USD", full: full))) }
check("openrouter balance", openRouter(200, #"{"data":{"total_credits":50,"total_usage":37.75}}"#), dollars(12.25))
check("openrouter gets the key", StubServer.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
check("openrouter overdrawn", openRouter(200, #"{"data":{"total_credits":10,"total_usage":10.4}}"#), dollars(0))
check("openrouter never topped up", openRouter(200, #"{"data":{"total_credits":0,"total_usage":0}}"#), .noSubscription(plan: nil))
check("openrouter with only a free grant", openRouter(200, #"{"data":{"total_credits":0,"total_usage":0,"grant_credits":25,"grant_usage":5}}"#), dollars(20))
check("openrouter wrong key", openRouter(401, #"{"error":{"message":"User not found.","code":401}}"#), .failed("OpenRouter didn't accept the key."))
check("openrouter key without access", openRouter(403, "{}"), .failed("This key can't see your balance. Use a read-only management key."))
check("openrouter trouble", [openRouter(500, "oops"), openRouter(200, "oops")], [.failed("OpenRouter had a problem (500)."), .failed("OpenRouter's balance was unreadable.")])
StubServer.replies = [:]
check("openrouter offline", API.openRouter(key: "test-key"), .failed("Couldn't reach OpenRouter."))
StubServer.requests = []
_ = openRouter(302, "https://elsewhere.example/api")
check("a key never follows a redirect", StubServer.requests.map { $0.url!.host! }, ["openrouter.ai"])

let nexusReady = ProviderStatus.ready(Usage(plan: nil, windows: nexusWindows(2.4, 48.87)))
StubServer.replies = ["api.fireworks.ai/v1/accounts/acme/users": (200, #"{"users":[{"name":"accounts/acme/users/dev"}]}"#),
                      "api.fireworks.ai/v1/accounts/acme/users/dev/nexusPlanUsage": (200, #"{"monthly":{"endTime":"2027-01-29T00:00:00Z","usedPercent":48.87},"rollingWindow":{"endTime":"2026-12-31T21:16:17Z","usedPercent":2.4}}"#)]
if case .ready(let usage) = NexusParser.adding(resets: API.nexusUsage(key: "fw_test", account: "acme", email: "dev+a@example.com"), to: nexusReady) {
    check("nexus reset times", usage.windows.map(\.resetsAt), [iso.date(from: "2026-12-31T21:16:17Z"), iso.date(from: "2027-01-29T00:00:00Z")])
} else { check("nexus reset times", "no", "ready") }
check("nexus looks up the right person", StubServer.requests.first { $0.url!.path.hasSuffix("/users") }?.url?.query, "filter=email%3D%22dev%2Ba%40example%2Ecom%22&pageSize=2")
StubServer.replies["api.fireworks.ai/v1/accounts/acme/users"] = (200, #"{"users":[{"name":"accounts/acme/users/a"},{"name":"accounts/acme/users/b"}]}"#)
check("nexus doesn't guess between people", API.nexusUsage(key: "fw_test", account: "acme", email: "dev@example.com") == nil, true)
check("nexus keeps its limits without reset times", NexusParser.adding(resets: nil, to: nexusReady), nexusReady)
check("nexus reset times are off by default", UserDefaults.standard.bool(forKey: API.nexusResetsKey), false)

// A real Keychain item, under a name of its own and gone afterwards.
KeyStore.service = "com.jlsteenwyk.sightglass.checks"
try? KeyStore.remove(.openrouter)
check("no key yet", try? KeyStore.read(.openrouter), .some(nil))
check("without a key it asks for one", Fetcher.fetch(.openrouter), .signedOut)
try? KeyStore.save("first", for: .openrouter)
try? KeyStore.save("second", for: .openrouter)
check("a new key replaces the old one", try? KeyStore.read(.openrouter), "second")
try? KeyStore.remove(.openrouter)
check("a removed key is gone", SecItemCopyMatching([kSecClass: kSecClassGenericPassword, kSecAttrService: KeyStore.service] as CFDictionary, nil), errSecItemNotFound)

// MARK: Helpers

check("countdown days", countdown(to: now.addingTimeInterval(5 * 86400 + 6 * 3600), from: now), "5d 6h")
check("countdown hours", countdown(to: now.addingTimeInterval(3 * 3600 + 720), from: now), "3h 12m")
check("countdown past", countdown(to: now.addingTimeInterval(-60), from: now), "now")
check("percent rounds down", percentText(20.9), "20%")
let us = Locale(identifier: "en_US")
let balances = [Credits(amount: 12543.9), Credits(amount: 940.7), Credits(amount: 1_299_999), Credits(amount: 12.4, currency: "USD"), Credits(amount: 0.29, currency: "USD"), Credits()]
check("credit balances", balances.map { $0.figure(locale: us) }, ["12,543", "940", "1.29M", "$12.40", "$0.29", nil])
check("credit balances in the menu bar", balances.map { $0.shortText(locale: us) }, ["12.5K", "940 cr", "1.29M", "$12", "$0.29", "cr"])
check("services that sell credits", ProviderID.allCases.filter { $0.creditsURL != nil }, [.claude, .codex, .grok, .kimi, .nexus, .openrouter])
check("the shell's PATH is searched too", CLI.searchPaths.contains("/usr/bin"), true)
check("missing CLI", CLI.find("claude", in: ["/nonexistent"]), nil)
check("output is read in full", try! CLI.run("/bin/sh", ["-c", "head -c 300000 /dev/zero | tr '\\0' a"], timeout: 10).count, 300_000)
let started = Date()
check("a hung command times out", (try? CLI.run("/bin/sleep", ["30"], timeout: 1)) == nil && Date().timeIntervalSince(started) < 3, true)

// Runs the real sign-in script with a stand-in for the CLI, in a folder whose name has a space and a quote.
let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("it's a test \(UUID().uuidString)")
try! FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
let fake = sandbox.appendingPathComponent("claude"), script = sandbox.appendingPathComponent("s.command")
let marker = sandbox.appendingPathComponent("done"), record = sandbox.appendingPathComponent("args")
try! "#!/bin/sh\necho \"$@\" > \"$(dirname \"$0\")/args\"\n".write(to: fake, atomically: true, encoding: .utf8)
try! FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
try! MainActor.assumeIsolated { Store.signInScript(.claude, path: fake.path, marker: marker.path) }.write(to: script, atomically: true, encoding: .utf8)
_ = try! CLI.run("/bin/zsh", [script.path], timeout: 10)
check("sign-in runs the CLI login", try? String(contentsOf: record, encoding: .utf8), "auth login\n")
check("sign-in reports back", FileManager.default.fileExists(atPath: marker.path), true)
try? FileManager.default.removeItem(at: sandbox)

// MARK: Store and pictures

@MainActor func storeChecks() {
    let good = Usage(plan: "Max", windows: [UsageWindow(id: "w", label: "Weekly", usedPercent: 40, resetsAt: weekly)])
    let store = Store()
    store.apply(.ready(good), to: .claude)
    store.apply(.failed("Offline."), to: .claude)
    check("a failed refresh keeps the last reading", store.state(.claude).status, .ready(good))
    check("and says so", store.state(.claude).refreshProblem, "Offline.")
    store.apply(.signedOut, to: .claude)
    check("signing out clears the reading", store.state(.claude).status, .signedOut)
    store.apply(.ready(good), to: .grok)
    check("menu bar shows only providers with a reading", menuBarReadings(store), [MenuBarReading(id: .grok, left: 60)])
    check("a hidden service leaves the menu bar", menuBarReadings(Store(states: [.grok: ProviderState(status: .ready(good))], hidden: [.grok])), [])
    let ordered = Store(states: [.claude: ProviderState(status: .ready(good)), .grok: ProviderState(status: .ready(good))], order: [.grok, .grok, .claude])
    check("the menu bar follows the order", menuBarReadings(ordered).map(\.id), [.grok, .claude])
    check("services missing from a saved order are added", ordered.order, [.grok, .claude, .codex, .kimi, .antigravity, .nexus, .openrouter])
    var spent = good
    spent.windows[0].usedPercent = 100
    spent.credits = Credits(amount: 5000)
    let onCredits = menuBarReadings(Store(states: [.codex: ProviderState(status: .ready(spent))]))
    check("the menu bar switches to credits", onCredits, [MenuBarReading(id: .codex, left: 0, credits: Credits(amount: 5000))])
    check("being on credits isn't a warning", menuBarImage(onCredits, showsNumbers: true).isTemplate, true)
    let unreported = menuBarReadings(Store(states: [.grok: ProviderState(status: grokUnreported)]))
    check("a missing number is a dash, not 100% or a warning", unreported.map { [$0.number, $0.level.warning ?? "fine", $0.summary] }, [["–", "fine", "Grok didn't report how much is left"]])
    let balances = [12.25, 0].map { menuBarReadings(Store(states: [.openrouter: ProviderState(status: dollars($0))])) }
    check("openrouter's balance is in the menu bar", balances.map { $0.map(\.number) }, [["$12"], ["$0.00"]])
    check("an empty balance is a warning", balances.map { $0[0].level.warning }, [nil, "Used up"])
    check("every logo loads", ProviderID.allCases.filter { $0.logo.representations.isEmpty }, [])
    check("warning colors survive in the menu bar", [60.0, 20].map { menuBarImage([MenuBarReading(id: .grok, left: $0)], showsNumbers: true).isTemplate }, [true, false])
    check("levels", [100, 25.5, 25, 10, 0.4].map { Level(left: $0).warning }, [nil, nil, "Running low", "Nearly out", "Used up"])
}

/// Feeds a store a series of balances and reads back how much of the pile it says is left.
@MainActor func creditChecks() {
    let saved = UserDefaults.standard.object(forKey: Store.pilesKey)
    defer { UserDefaults.standard.set(saved, forKey: Store.pilesKey) }
    func usage(_ credits: Credits?) -> ProviderStatus { .ready(Usage(plan: "Pro", windows: [UsageWindow(id: "w", label: "Weekly", usedPercent: 100)], credits: credits)) }
    func shares(_ balances: [Double?], _ store: Store) -> [Double?] {
        balances.map { balance in
            store.apply(usage(balance.map { Credits(amount: $0) }), to: .codex)
            guard case .ready(let usage) = store.state(.codex).status else { return -1 }
            return usage.credits?.share
        }
    }
    check("coins go out as credits are spent", shares([1000, 750, 100], Store()), [1, 0.75, 0.1])
    check("buying more fills them again", shares([1000, 200, 1200, 600], Store()), [1, 0.2, 1, 0.5])
    check("a small refund doesn't", shares([1000, 500, 510], Store()), [1, 0.5, 0.51])
    check("buying after running out does", shares([1000, 400, nil, 300], Store()), [1, 0.4, nil, 1])
    _ = shares([1000, 800], Store())
    check("the pile is remembered after a restart", shares([400], Store(piles: Store.savedPiles())), [0.4])
    let store = Store(piles: [.openrouter: CreditPile(full: 50, last: 20, currency: "USD")])
    store.apply(dollars(10), to: .openrouter)
    check("each service has its own pile", store.state(.openrouter).status, dollars(10, full: 50))
    store.apply(.ready(Usage(plan: nil, windows: [], credits: Credits(amount: 10, currency: "CNY"))), to: .openrouter)
    check("another currency starts a new pile", store.state(.openrouter).status, .ready(Usage(plan: nil, windows: [], credits: Credits(amount: 10, currency: "CNY", full: 10))))
    store.apply(usage(Credits()), to: .claude)
    check("an unknown balance has no coins", store.state(.claude).status, usage(Credits()))
    check("half a pile lights half the coins", Coins.lit(0.5), Array(repeating: 1, count: 10) + Array(repeating: 0, count: 10))
    check("the last coin dims before it goes out", Coins.lit(0.125).prefix(4).map { $0 }, [1, 1, 0.5, 0])
    check("one coin stays until they're gone", [0.001, 0].map { Coins.lit($0).filter { $0 > 0 }.count }, [1, 0])
}

/// macOS drops the first click in an inactive window, and a test's window is never active.
final class ActiveWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var canBecomeKey: Bool { true }
}
final class ClickableView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Drags a row with real mouse events, sent straight to an offscreen copy of the panel.
@MainActor func dragChecks() {
    let saved = UserDefaults.standard.object(forKey: Store.orderKey)
    defer { UserDefaults.standard.set(saved, forKey: Store.orderKey) }
    let store = Store(hidden: [.grok])
    let view = ClickableView(rootView: PanelView(store: store, animates: false, isCustomizing: true))
    let window = ActiveWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: 0), size: view.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = view
    window.orderFrontRegardless()
    func settle(_ seconds: Double = 0.05) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    settle(0.3)
    func drag(row: Int, by rows: Double) {
        let height = CustomizeView.rowHeight, start = view.bounds.height - 8 - height * (Double(row) + 0.5)
        func send(_ type: NSEvent.EventType, _ y: Double) {
            NSApp.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: 200, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            settle()
        }
        send(.leftMouseDown, start)
        for step in 1...8 { send(.leftMouseDragged, start - rows * height * Double(step) / 8) }
        send(.leftMouseUp, start - rows * height)
        settle(0.3)
    }
    drag(row: 0, by: 2)
    check("drag down two places", store.order, [.codex, .grok, .claude, .kimi, .antigravity, .nexus, .openrouter])
    drag(row: 4, by: -9)
    check("drag past the top stops at the top", store.order, [.antigravity, .codex, .grok, .claude, .kimi, .nexus, .openrouter])
    drag(row: 1, by: 0.3)
    check("a small nudge changes nothing", store.order, [.antigravity, .codex, .grok, .claude, .kimi, .nexus, .openrouter])
    check("hidden services stay hidden", store.shown, [.antigravity, .codex, .claude, .kimi, .nexus, .openrouter])
    check("the order is saved", Store.savedOrder(), store.order)
    window.orderOut(nil)
}

/// Types a key into the real field and presses Return.
@MainActor func keyEntryChecks() {
    StubServer.replies = ["openrouter.ai/api/v1/credits": (200, #"{"data":{"total_credits":50,"total_usage":37.75}}"#)]
    let store = Store(states: [.openrouter: ProviderState(status: .signedOut)])
    let view = NSHostingView(rootView: ProviderView(id: .openrouter, state: store.state(.openrouter), store: store, now: Date(), animates: false, isAddingKey: true).frame(width: 284))
    let window = ActiveWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: 0), size: view.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = view
    window.orderFrontRegardless()
    func settle(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    settle(0.3)
    let field = window.firstResponder as? NSTextView
    check("the key field is ready to type in", field != nil, true)
    field?.insertText("  typed-key\n".trimmingCharacters(in: .newlines), replacementRange: field!.selectedRange())
    settle(0.1)
    field?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    settle(1)
    check("the typed key is saved without stray spaces", try? KeyStore.read(.openrouter), "typed-key")
    check("and the balance appears", store.state(.openrouter).status, dollars(12.25, full: 12.25))
    store.removeKey(.openrouter)
    check("removing the key clears the balance", [store.state(.openrouter).status, Fetcher.fetch(.openrouter)], [.signedOut, .signedOut])
    check("and its pile", Store.savedPiles()[.openrouter], nil)
    window.orderOut(nil)
}

struct MenuBarSample: NSViewRepresentable {
    let view: NSImageView
    func makeNSView(context: Context) -> NSImageView { view }
    func updateNSView(_ view: NSImageView, context: Context) {}
}

@MainActor func picture(_ states: [ProviderID: ProviderState], _ name: String, _ folder: String, dark: Bool) {
    picture(AnyView(PanelView(store: Store(states: states, hidden: Set(ProviderID.allCases).subtracting(states.keys)), animates: false)
        .background(Color(nsColor: .windowBackgroundColor))), name, folder, dark: dark)
}

@MainActor func picture(_ content: AnyView, _ name: String, _ folder: String, dark: Bool) {
    let view = NSHostingView(rootView: content)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
    // Drawn as if on the sharpest display attached.
    if let screen = NSScreen.screens.max(by: { $0.backingScaleFactor < $1.backingScaleFactor }) { window.setFrameOrigin(screen.frame.origin) }
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentView = view
    view.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    // Always 2x, so the pictures are sharp whichever display is attached.
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * 2, pixelsHigh: Int(view.bounds.height) * 2,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = view.bounds.size
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    storeChecks()
    creditChecks()
    dragChecks()
    keyEntryChecks()
    let arguments = CommandLine.arguments.dropFirst()
    if arguments.contains("live") {
        let lock = NSLock()
        // Not OpenRouter: its key belongs to the app, and macOS would ask before letting this read it.
        let tools = ProviderID.allCases.filter { !$0.usesKey }
        DispatchQueue.concurrentPerform(iterations: tools.count) { i in
            let id = tools[i], start = Date(), status = Fetcher.fetch(id)
            lock.lock(); print("live  \(id.name) (\(String(format: "%.1f", Date().timeIntervalSince(start)))s): \(status)"); lock.unlock()
        }
    }
    if let folder = arguments.first(where: { $0.hasPrefix("/") }) {
        func shown(_ status: ProviderStatus, problem: String? = nil, signingIn: Bool = false) -> ProviderState {
            ProviderState(status: status, updatedAt: Date(), isSigningIn: signingIn, refreshProblem: problem)
        }
        let soon = Date().addingTimeInterval(9000), later = Date().addingTimeInterval(5.2 * 86400)
        let claude = Usage(plan: "Max 20x", windows: [UsageWindow(id: "a", label: "Session", usedPercent: 93, resetsAt: soon),
                                                      UsageWindow(id: "b", label: "Weekly", usedPercent: 28, resetsAt: later)])
        let calm = Usage(plan: "Max 20x", windows: [UsageWindow(id: "b", label: "Weekly", usedPercent: 28, resetsAt: later),
                                                    UsageWindow(id: "f", label: "Weekly, Fable", usedPercent: 0, resetsAt: later, isPlanWide: false)])
        let codex = Usage(plan: "Pro Max", windows: [UsageWindow(id: "c", label: "Weekly", usedPercent: 82, resetsAt: later)],
                          credits: Credits(amount: 1250), bankedResets: 1, bankedResetExpiry: later)
        let kimi = Usage(plan: "Allegretto", windows: [UsageWindow(id: "k", label: "Weekly", usedPercent: 50, resetsAt: later),
                                                       UsageWindow(id: "h", label: "5-hour", usedPercent: 12, resetsAt: soon)])
        let antigravity = Usage(plan: nil, windows: [UsageWindow(id: "g", label: "Weekly", usedPercent: 0, resetsAt: later)])
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            picture([.claude: shown(.ready(calm)), .codex: shown(.ready(codex)), .kimi: shown(.ready(kimi)), .antigravity: shown(.ready(antigravity)), .grok: shown(.noSubscription(plan: "Free"))], "typical-\(mode)", folder, dark: dark)
            picture([.claude: shown(.signedOut), .codex: shown(.failed("Codex didn't respond.")), .kimi: shown(.notInstalled)], "missing-\(mode)", folder, dark: dark)
        }
        for dark in [false, true] {
            let mode = dark ? "dark" : "light", heavy = Usage(plan: "SuperGrok Heavy", windows: [UsageWindow(id: "g", label: "Weekly", usedPercent: 0, resetsAt: later, isReported: false)])
            picture([.claude: shown(.ready(calm)), .grok: shown(.ready(heavy))], "unreported-\(mode)", folder, dark: dark)
            let strip = NSImageView(image: menuBarImage([MenuBarReading(id: .claude, left: 44), MenuBarReading(id: .grok, left: nil), MenuBarReading(id: .antigravity, left: 98)], showsNumbers: true))
            picture(AnyView(HStack { MenuBarSample(view: strip) }.padding(8).background(dark ? Color(red: 0.12, green: 0.4, blue: 0.66) : Color(white: 0.93))), "menubar-unreported-\(mode)", folder, dark: dark)
        }
        func usedUp(_ credits: Credits, _ label: String, resets: Int? = nil) -> ProviderState {
            shown(.ready(Usage(plan: "Pro Max", windows: [UsageWindow(id: "u", label: label, usedPercent: 100, resetsAt: later)], credits: credits, bankedResets: resets)))
        }
        for dark in [false, true] {
            picture([.claude: usedUp(Credits(), "Session"), .codex: usedUp(Credits(amount: 12_500, full: 20_000), "Weekly", resets: 0), .grok: usedUp(Credits(amount: 2.4, currency: "USD", full: 25), "Weekly"),
                     .nexus: shown(.ready(Usage(plan: nil, windows: nexusWindows(2.4, 48.87))))], "credits-\(dark ? "dark" : "light")", folder, dark: dark)
            let strip = NSImageView(image: menuBarImage([MenuBarReading(id: .claude, left: 50), MenuBarReading(id: .codex, left: 0, credits: Credits(amount: 12_500)),
                                                         MenuBarReading(id: .grok, left: 18), MenuBarReading(id: .kimi, left: 0, credits: Credits(amount: 940))], showsNumbers: true))
            picture(AnyView(HStack { MenuBarSample(view: strip) }.padding(8).background(dark ? Color(red: 0.12, green: 0.4, blue: 0.66) : Color(white: 0.93))), "menubar-credits-\(dark ? "dark" : "light")", folder, dark: dark)
        }
        for dark in [false, true] {
            var nexusLimits = Usage(plan: nil, windows: nexusWindows(2.4, 48.87))
            nexusLimits.windows[0].resetsAt = soon
            nexusLimits.windows[1].resetsAt = later
            for (name, status) in [("balance", dollars(12.25, full: 20)), ("empty", dollars(0)), ("nokey", .signedOut), ("nocredits", .noSubscription(plan: nil)),
                                   ("badkey", .failed("This key can't see your balance. Use a read-only management key."))] {
                picture([.nexus: shown(.ready(nexusLimits)), .openrouter: shown(status)], "openrouter-\(name)-\(dark ? "dark" : "light")", folder, dark: dark)
            }
            let entry = ProviderView(id: .openrouter, state: shown(.signedOut), store: Store(), now: Date(), animates: false, isAddingKey: true)
            picture(AnyView(entry.padding(18).frame(width: 320).background(Color(nsColor: .windowBackgroundColor))), "openrouter-entry-\(dark ? "dark" : "light")", folder, dark: dark)
        }
        let readings = [MenuBarReading(id: .claude, left: 72), MenuBarReading(id: .codex, left: 18), MenuBarReading(id: .grok, left: 6),
                        MenuBarReading(id: .kimi, left: 50), MenuBarReading(id: .antigravity, left: 100), MenuBarReading(id: .nexus, left: 51)]
        for dark in [false, true] {
            let strip = NSImageView(image: menuBarImage(readings, showsNumbers: true))
            picture(AnyView(HStack(spacing: 20) { MenuBarSample(view: strip) }.padding(8).background(dark ? Color(red: 0.12, green: 0.4, blue: 0.66) : Color(white: 0.93))), "menubar-\(dark ? "dark" : "light")", folder, dark: dark)
        }
        for dark in [false, true] {
            picture(AnyView(PanelView(store: Store(hidden: [.grok], order: [.codex, .claude]), animates: false, isCustomizing: true)
                .background(Color(nsColor: .windowBackgroundColor))), "customize-\(dark ? "dark" : "light")", folder, dark: dark)
        }
        picture([.claude: shown(.ready(claude), problem: "Claude didn't respond."), .codex: shown(.signedOut, signingIn: true), .grok: ProviderState()], "recovering-dark", folder, dark: true)
    }
}
print(failures == 0 ? "\nAll checks passed." : "\n\(failures) check(s) failed.")
exit(failures == 0 ? 0 : 1)
