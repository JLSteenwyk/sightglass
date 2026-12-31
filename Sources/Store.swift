import AppKit
import Combine

struct ProviderState {
    var status: ProviderStatus = .loading
    var updatedAt: Date?
    var isRefreshing = false
    var isSigningIn = false
    /// Set when a refresh failed but an earlier reading is still on screen.
    var refreshProblem: String?
}

@MainActor
final class Store: ObservableObject {
    @Published private(set) var states: [ProviderID: ProviderState]
    /// Services the user turned off. They aren't checked at all.
    @Published private(set) var hidden: Set<ProviderID>
    /// Every service, in the user's order, including hidden ones so they keep their place.
    @Published private(set) var order: [ProviderID]
    private var piles: [ProviderID: CreditPile]
    private var signInTasks: [ProviderID: Task<Void, Never>] = [:]

    init(states: [ProviderID: ProviderState] = [:], hidden: Set<ProviderID> = [],
         order: [ProviderID] = ProviderID.allCases, piles: [ProviderID: CreditPile] = [:]) {
        self.hidden = hidden
        self.piles = piles
        self.order = Self.completed(order)
        self.states = Dictionary(uniqueKeysWithValues: ProviderID.allCases.map { ($0, states[$0] ?? ProviderState()) })
    }

    func state(_ id: ProviderID) -> ProviderState { states[id]! }

    var shown: [ProviderID] { order.filter { !hidden.contains($0) } }

    var isRefreshing: Bool { shown.contains { state($0).isRefreshing } }

    static let hiddenKey = "hiddenServices"
    static let orderKey = "serviceOrder"
    static let pilesKey = "creditPiles"

    static func savedOrder() -> [ProviderID] {
        (UserDefaults.standard.stringArray(forKey: orderKey) ?? []).compactMap(ProviderID.init)
    }

    /// Drops repeats and adds services the saved order doesn't know, such as ones new in an update.
    static func completed(_ order: [ProviderID]) -> [ProviderID] {
        (order + ProviderID.allCases).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    func move(_ id: ProviderID, to index: Int) {
        guard let from = order.firstIndex(of: id) else { return }
        let to = min(max(index, 0), order.count - 1)
        guard from != to else { return }
        order.insert(order.remove(at: from), at: to)
        UserDefaults.standard.set(order.map(\.rawValue), forKey: Self.orderKey)
    }

    static func savedHidden() -> Set<ProviderID> {
        Set((UserDefaults.standard.stringArray(forKey: hiddenKey) ?? []).compactMap(ProviderID.init))
    }

    func setShown(_ id: ProviderID, _ isShown: Bool) {
        if isShown { hidden.remove(id) } else { hidden.insert(id) }
        UserDefaults.standard.set(hidden.map(\.rawValue).sorted(), forKey: Self.hiddenKey)
        if isShown { refresh(id) }
    }

    func refreshAll(ifOlderThan age: TimeInterval = 0) {
        for id in shown {
            if let last = state(id).updatedAt, Date().timeIntervalSince(last) < age { continue }
            refresh(id)
        }
    }

    func refresh(_ id: ProviderID) {
        guard !state(id).isRefreshing else { return }
        states[id]!.isRefreshing = true
        Task {
            let result = await Task.detached(priority: .utility) { Fetcher.fetch(id) }.value
            apply(result, to: id)
        }
    }

    func apply(_ result: ProviderStatus, to id: ProviderID) {
        states[id]!.isRefreshing = false
        if case .failed(let reason) = result, case .ready = state(id).status {
            states[id]!.refreshProblem = reason
            return
        }
        states[id]!.status = measured(result, for: id)
        states[id]!.updatedAt = Date()
        states[id]!.refreshProblem = nil
    }

    // MARK: Credits

    /// Adds what a full pile of credits was, so the panel can show how much of it is left.
    private func measured(_ status: ProviderStatus, for id: ProviderID) -> ProviderStatus {
        guard case .ready(var usage) = status else { return status }
        setPile(CreditPile.updated(piles[id], with: usage.credits), for: id)
        usage.credits?.full = piles[id]?.full
        return .ready(usage)
    }

    /// nil forgets it, for when the account may have changed.
    private func setPile(_ pile: CreditPile?, for id: ProviderID) {
        guard piles[id] != pile else { return }
        piles[id] = pile
        let saved = Dictionary(uniqueKeysWithValues: piles.map { ($0.key.rawValue, $0.value) })
        UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: Self.pilesKey)
    }

    static func savedPiles() -> [ProviderID: CreditPile] {
        let saved = UserDefaults.standard.data(forKey: pilesKey).flatMap { try? JSONDecoder().decode([String: CreditPile].self, from: $0) } ?? [:]
        return Dictionary(uniqueKeysWithValues: saved.compactMap { name, pile in ProviderID(rawValue: name).map { ($0, pile) } })
    }

    // MARK: Keys

    func saveKey(_ key: String, for id: ProviderID) {
        do { try KeyStore.save(key, for: id) } catch {
            states[id]!.status = .failed("macOS didn't let \(appName) save the key in your Keychain.")
            return
        }
        states[id]!.status = .loading // the previous key's balance must not outlive it
        setPile(nil, for: id)
        refresh(id)
    }

    func removeKey(_ id: ProviderID) {
        guard (try? KeyStore.remove(id)) != nil else { return }
        states[id] = ProviderState(status: .signedOut)
        setPile(nil, for: id)
    }

    func setNexusResets(_ isOn: Bool) {
        UserDefaults.standard.set(isOn, forKey: API.nexusResetsKey)
        refresh(.nexus)
    }

    // MARK: Sign-in

    /// Runs the CLI's own login in a Terminal window, because some logins ask for a code to be pasted back.
    /// The script drops a marker file when it ends, which tells the app to refresh.
    func signIn(_ id: ProviderID) {
        guard let path = CLI.find(id.binary) else {
            states[id]!.status = .notInstalled
            return
        }
        let folder = CLI.workFolder.deletingLastPathComponent()
        let script = folder.appendingPathComponent("sign-in-\(id.rawValue).command")
        let marker = folder.appendingPathComponent("sign-in-\(id.rawValue).done")
        try? FileManager.default.removeItem(at: marker)
        do {
            try Self.signInScript(id, path: path, marker: marker.path).write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        } catch {
            states[id]!.status = .failed("Couldn't start sign-in: \(error.localizedDescription)")
            return
        }
        NSWorkspace.shared.open([script], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                configuration: NSWorkspace.OpenConfiguration())

        states[id]!.isSigningIn = true
        signInTasks[id]?.cancel()
        signInTasks[id] = Task {
            for _ in 0..<600 where !FileManager.default.fileExists(atPath: marker.path) {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            try? FileManager.default.removeItem(at: marker)
            states[id]!.isSigningIn = false
            // The previous account's numbers must not outlive it if the next read fails.
            states[id]!.status = .loading
            setPile(nil, for: id)
            refresh(id)
        }
    }

    func cancelSignIn(_ id: ProviderID) {
        signInTasks[id]?.cancel()
        states[id]!.isSigningIn = false
        refresh(id)
    }

    static func signInScript(_ id: ProviderID, path: String, marker: String) -> String {
        func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }
        let command = ([path] + id.loginArguments).map(quoted).joined(separator: " ")
        return """
        #!/bin/zsh
        finish() { touch \(quoted(marker)); }
        trap finish EXIT
        trap 'exit 1' HUP INT TERM
        clear
        echo "\(appName): signing in to \(id.name)"
        echo
        if \(command); then
          echo
          echo "Done. You can close this window."
        else
          echo
          echo "Sign-in didn't finish. Close this window and try again from \(appName)."
        fi

        """
    }
}
