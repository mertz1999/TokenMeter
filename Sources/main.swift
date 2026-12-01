// TokenMeter — macOS menu-bar app showing Claude Code & Codex CLI subscription usage.
// Reads local OAuth credentials (never displayed/logged) and queries each provider's
// usage endpoint, then renders remaining % in the status bar.
//
// Data sources (verified):
//   Claude: `security find-generic-password -s "Claude Code-credentials" -w`
//           -> claudeAiOauth.accessToken -> GET api.anthropic.com/api/oauth/usage
//   Codex : ~/.codex/auth.json -> tokens.access_token + account_id
//           -> GET chatgpt.com/backend-api/codex/usage

import Cocoa
import ServiceManagement
import Security

// MARK: - Diagnostics (never logs tokens)

let logURL: URL = {
    let dir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs", isDirectory: true)
    return dir.appendingPathComponent("TokenMeter.log")
}()
func log(_ msg: String) {
    let ts = ISO8601DateFormatter().string(from: Date())
    let line = "[\(ts)] \(msg)\n"
    if let data = line.data(using: .utf8) {
        if let fh = try? FileHandle(forWritingTo: logURL) {
            fh.seekToEndOfFile(); fh.write(data); try? fh.close()
        } else {
            try? data.write(to: logURL)
        }
    }
}

// MARK: - Models

struct Usage {
    var label: String          // "Claude Code" / "Codex"
    var plan: String           // "Max 20x" / "Pro"
    var primaryPct: Double?    // 0-100 used
    var primaryReset: Date?
    var primaryName: String    // "Weekly" / "5-hour"
    var secondaryPct: Double?
    var secondaryReset: Date?
    var secondaryName: String?
    var extra: String?         // e.g. "Credits 34,434"
    var error: String?
}

// MARK: - Credential helpers

func runProcess(_ path: String, _ args: [String]) -> String? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
    do { try p.run() } catch { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { return nil }
    return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
}

// Read the Claude Code keychain item natively so the OS permission prompt is
// attributed to TokenMeter (a one-time "Always Allow" then persists).
// Returns (status, parsedJSON). Falls back to `security` CLI if the native
// lookup can't find the item.
func claudeCredentials() -> (status: OSStatus, json: [String: Any]?) {
    let q: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "Claude Code-credentials",
        kSecReturnData as String: true,
        kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var out: AnyObject?
    let st = SecItemCopyMatching(q as CFDictionary, &out)
    if st == errSecSuccess, let d = out as? Data,
       let json = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
        return (st, json)
    }
    // Fallback: CLI (covers items the native query can't match directly).
    if st == errSecItemNotFound,
       let raw = runProcess("/usr/bin/security",
            ["find-generic-password", "-s", "Claude Code-credentials", "-w"]),
       let data = raw.data(using: .utf8),
       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        log("claude: native miss, CLI fallback succeeded")
        return (errSecSuccess, json)
    }
    return (st, nil)
}

func claudePlan(from json: [String: Any]?) -> String {
    guard let oauth = json?["claudeAiOauth"] as? [String: Any],
          let sub = oauth["subscriptionType"] as? String else { return "" }
    return sub.replacingOccurrences(of: "max", with: "Max").capitalized
}

func codexAuth() -> (token: String, account: String)? {
    let path = ("~/.codex/auth.json" as NSString).expandingTildeInPath
    guard let data = FileManager.default.contents(atPath: path),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let tokens = json["tokens"] as? [String: Any],
          let tok = tokens["access_token"] as? String,
          let acct = tokens["account_id"] as? String
    else { return nil }
    return (tok, acct)
}

func codexPlan() -> String {
    let path = ("~/.codex/auth.json" as NSString).expandingTildeInPath
    if let data = FileManager.default.contents(atPath: path),
       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let tokens = json["tokens"] as? [String: Any],
       let _ = tokens["account_id"] as? String { /* plan comes from /usage */ }
    return ""
}

// MARK: - Fetchers

let isoFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
}()
func parseISO(_ s: String?) -> Date? {
    guard let s = s else { return nil }
    if let d = isoFormatter.date(from: s) { return d }
    let f2 = ISO8601DateFormatter(); f2.formatOptions = [.withInternetDateTime]
    return f2.date(from: s)
}

func fetchClaude(completion: @escaping (Usage) -> Void) {
    let (status, creds) = claudeCredentials()
    var u = Usage(label: "Claude Code", plan: claudePlan(from: creds),
                  primaryPct: nil, primaryReset: nil, primaryName: "Weekly",
                  secondaryPct: nil, secondaryReset: nil, secondaryName: "5-hour",
                  extra: nil, error: nil)
    let tok = (creds?["claudeAiOauth"] as? [String: Any])?["accessToken"] as? String
    guard let tok = tok, !tok.isEmpty else {
        switch status {
        case errSecItemNotFound:
            u.error = "Not signed in (run `claude`)"
        case errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed:
            u.error = "Keychain blocked — reopen & click “Always Allow”"
        default:
            u.error = "Keychain error \(status)"
        }
        log("claude: no token (OSStatus \(status)) -> \(u.error ?? "")")
        completion(u); return
    }
    var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
    req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
    req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
    req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
    req.setValue("TokenMeter (macOS menu bar)", forHTTPHeaderField: "User-Agent")
    req.timeoutInterval = 15
    URLSession.shared.dataTask(with: req) { data, resp, err in
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        log("claude: HTTP \(code) token-len \(tok.count)")
        if let err = err { u.error = err.localizedDescription; completion(u); return }
        guard let data = data,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            u.error = "Bad response"; completion(u); return
        }
        if let e = json["error"] as? [String: Any], let m = e["message"] as? String {
            u.error = m; completion(u); return
        }
        if let seven = json["seven_day"] as? [String: Any] {
            u.primaryPct = (seven["utilization"] as? NSNumber)?.doubleValue
            u.primaryReset = parseISO(seven["resets_at"] as? String)
        }
        if let five = json["five_hour"] as? [String: Any] {
            u.secondaryPct = (five["utilization"] as? NSNumber)?.doubleValue
            u.secondaryReset = parseISO(five["resets_at"] as? String)
        } else {
            u.secondaryName = nil // no active 5h window
        }
        completion(u)
    }.resume()
}

func fetchCodex(completion: @escaping (Usage) -> Void) {
    var u = Usage(label: "Codex", plan: "",
                  primaryPct: nil, primaryReset: nil, primaryName: "Weekly",
                  secondaryPct: nil, secondaryReset: nil, secondaryName: nil,
                  extra: nil, error: nil)
    guard let auth = codexAuth() else {
        u.error = "Not signed in (run `codex login`)"; completion(u); return
    }
    var req = URLRequest(url: URL(string: "https://chatgpt.com/backend-api/codex/usage")!)
    req.setValue("Bearer \(auth.token)", forHTTPHeaderField: "Authorization")
    req.setValue(auth.account, forHTTPHeaderField: "chatgpt-account-id")
    req.setValue("TokenMeter (macOS menu bar)", forHTTPHeaderField: "User-Agent")
    req.timeoutInterval = 15
    URLSession.shared.dataTask(with: req) { data, resp, err in
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        log("codex: HTTP \(code)")
        if let err = err { u.error = err.localizedDescription; completion(u); return }
        guard let data = data,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            u.error = "Bad response"; completion(u); return
        }
        if let plan = json["plan_type"] as? String { u.plan = plan.capitalized }
        if let rl = json["rate_limit"] as? [String: Any] {
            if let pw = rl["primary_window"] as? [String: Any] {
                u.primaryPct = (pw["used_percent"] as? NSNumber)?.doubleValue
                if let secs = (pw["limit_window_seconds"] as? NSNumber)?.doubleValue {
                    u.primaryName = windowName(secs)
                }
                if let ra = (pw["reset_at"] as? NSNumber)?.doubleValue {
                    u.primaryReset = Date(timeIntervalSince1970: ra)
                }
            }
            if let sw = rl["secondary_window"] as? [String: Any] {
                u.secondaryPct = (sw["used_percent"] as? NSNumber)?.doubleValue
                if let secs = (sw["limit_window_seconds"] as? NSNumber)?.doubleValue {
                    u.secondaryName = windowName(secs)
                }
                if let ra = (sw["reset_at"] as? NSNumber)?.doubleValue {
                    u.secondaryReset = Date(timeIntervalSince1970: ra)
                }
            }
        }
        if let credits = json["credits"] as? [String: Any],
           let bal = credits["balance"] as? String, let d = Double(bal) {
            let nf = NumberFormatter(); nf.numberStyle = .decimal; nf.maximumFractionDigits = 0
            u.extra = "Credits " + (nf.string(from: NSNumber(value: d)) ?? bal)
        }
        completion(u)
    }.resume()
}

func windowName(_ secs: Double) -> String {
    switch secs {
    case 0..<7200: return "Hourly"
    case 7200..<86400: return "\(Int(secs/3600))-hour"
    case 86400..<172800: return "Daily"
    case 604800: return "Weekly"
    default: return "\(Int(secs/86400))-day"
    }
}

// MARK: - Rendering helpers

func bar(_ pct: Double?, width: Int = 10) -> String {
    guard let pct = pct else { return String(repeating: "·", count: width) }
    let filled = max(0, min(width, Int((pct / 100.0 * Double(width)).rounded())))
    return String(repeating: "█", count: filled) + String(repeating: "░", count: width - filled)
}

func relReset(_ d: Date?) -> String {
    guard let d = d else { return "" }
    let s = d.timeIntervalSinceNow
    if s <= 0 { return "now" }
    let days = Int(s) / 86400, hrs = (Int(s) % 86400) / 3600, mins = (Int(s) % 3600) / 60
    if days > 0 { return "\(days)d \(hrs)h" }
    if hrs > 0 { return "\(hrs)h \(mins)m" }
    return "\(mins)m"
}

// MARK: - App

class AppDelegate: NSObject, NSApplicationDelegate {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    var timer: Timer?
    var claude = Usage(label: "Claude Code", plan: "", primaryPct: nil, primaryReset: nil,
                       primaryName: "Weekly", secondaryPct: nil, secondaryReset: nil,
                       secondaryName: nil, extra: nil, error: "Loading…")
    var codex = Usage(label: "Codex", plan: "", primaryPct: nil, primaryReset: nil,
                      primaryName: "Weekly", secondaryPct: nil, secondaryReset: nil,
                      secondaryName: nil, extra: nil, error: "Loading…")
    let monoFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if let b = statusItem.button {
            b.image = NSImage(systemSymbolName: "gauge.with.dots.needle.33percent",
                              accessibilityDescription: "Usage")
            b.imagePosition = .imageLeading
            b.title = " …"
        }
        statusItem.menu = menu
        rebuildMenu()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func refresh() {
        // Credential reads can block on a Keychain permission prompt, so never
        // run them on the main thread — that would freeze the menu + UI.
        DispatchQueue.global(qos: .utility).async {
            fetchClaude { u in DispatchQueue.main.async { self.claude = u; self.render() } }
        }
        DispatchQueue.global(qos: .utility).async {
            fetchCodex { u in DispatchQueue.main.async { self.codex = u; self.render() } }
        }
    }

    func color(forUsed pct: Double?) -> NSColor {
        guard let p = pct else { return .secondaryLabelColor }
        if p >= 90 { return .systemRed }
        if p >= 75 { return .systemOrange }
        return .systemGreen
    }

    func render() {
        // Status bar title: remaining for both (lower remaining = more alarming)
        func short(_ u: Usage) -> String {
            if u.error != nil { return "–" }
            guard let p = u.primaryPct else { return "–" }
            return "\(Int((100 - p).rounded()))%"
        }
        if let b = statusItem.button {
            b.title = "  C \(short(claude)) · X \(short(codex))"
        }
        rebuildMenu()
    }

    func header(_ text: String) -> NSMenuItem {
        let it = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        it.attributedTitle = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor])
        it.isEnabled = false
        return it
    }

    func row(name: String, pct: Double?, reset: Date?) -> NSMenuItem {
        let used = pct.map { Int($0.rounded()) }
        let remain = pct.map { Int((100 - $0).rounded()) }
        let left = name.padding(toLength: 7, withPad: " ", startingAt: 0)
        let pctStr = remain != nil ? "\(remain!)% left" : "   —"
        let line = "\(left) \(bar(pct))  \(pctStr)"
        let it = NSMenuItem(title: line, action: nil, keyEquivalent: "")
        let attr = NSMutableAttributedString(string: line, attributes: [
            .font: monoFont, .foregroundColor: NSColor.labelColor])
        // colour the bar portion
        if let r = line.range(of: bar(pct)) {
            let ns = NSRange(r, in: line)
            attr.addAttribute(.foregroundColor, value: color(forUsed: pct), range: ns)
        }
        it.attributedTitle = attr
        if let reset = reset, used != nil {
            let sub = NSMenuItem(title: "resets in \(relReset(reset))", action: nil, keyEquivalent: "")
            sub.attributedTitle = NSAttributedString(string: "          resets in \(relReset(reset))",
                attributes: [.font: NSFont.systemFont(ofSize: 10),
                             .foregroundColor: NSColor.tertiaryLabelColor])
            sub.isEnabled = false
        }
        it.isEnabled = false
        return it
    }

    func section(_ u: Usage) {
        let title = u.plan.isEmpty ? u.label : "\(u.label) — \(u.plan)"
        menu.addItem(header(title))
        if let e = u.error {
            let it = NSMenuItem(title: "   \(e)", action: nil, keyEquivalent: "")
            it.attributedTitle = NSAttributedString(string: "   \(e)",
                attributes: [.font: NSFont.systemFont(ofSize: 11),
                             .foregroundColor: NSColor.systemOrange])
            it.isEnabled = false
            menu.addItem(it)
        } else {
            menu.addItem(row(name: u.primaryName, pct: u.primaryPct, reset: u.primaryReset))
            if let sn = u.secondaryName {
                menu.addItem(row(name: sn, pct: u.secondaryPct, reset: u.secondaryReset))
            }
            if let reset = u.primaryReset {
                let sub = NSMenuItem(title: "", action: nil, keyEquivalent: "")
                sub.attributedTitle = NSAttributedString(
                    string: "        \(u.primaryName) resets in \(relReset(reset))",
                    attributes: [.font: NSFont.systemFont(ofSize: 10),
                                 .foregroundColor: NSColor.tertiaryLabelColor])
                sub.isEnabled = false
                menu.addItem(sub)
            }
            if let x = u.extra {
                let it = NSMenuItem(title: "   \(x)", action: nil, keyEquivalent: "")
                it.attributedTitle = NSAttributedString(string: "   \(x)",
                    attributes: [.font: NSFont.systemFont(ofSize: 11),
                                 .foregroundColor: NSColor.secondaryLabelColor])
                it.isEnabled = false
                menu.addItem(it)
            }
        }
    }

    func rebuildMenu() {
        menu.removeAllItems()
        section(claude)
        menu.addItem(.separator())
        section(codex)
        menu.addItem(.separator())

        let df = DateFormatter(); df.dateFormat = "HH:mm:ss"
        let updated = NSMenuItem(title: "Updated \(df.string(from: Date()))", action: nil, keyEquivalent: "")
        updated.attributedTitle = NSAttributedString(string: "Updated \(df.string(from: Date()))",
            attributes: [.font: NSFont.systemFont(ofSize: 10),
                         .foregroundColor: NSColor.tertiaryLabelColor])
        updated.isEnabled = false
        menu.addItem(updated)

        let refreshItem = NSMenuItem(title: "Refresh Now", action: #selector(doRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let launchItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunch), keyEquivalent: "")
        launchItem.target = self
        if #available(macOS 13.0, *) {
            launchItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        }
        menu.addItem(launchItem)

        let quitItem = NSMenuItem(title: "Quit TokenMeter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)
    }

    @objc func doRefresh() { refresh() }

    @objc func toggleLaunch() {
        if #available(macOS 13.0, *) {
            do {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                } else {
                    try SMAppService.mainApp.register()
                }
            } catch { NSSound.beep() }
            rebuildMenu()
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
