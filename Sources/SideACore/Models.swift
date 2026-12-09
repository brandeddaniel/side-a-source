import Foundation

public enum AgentProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case claude, codex
    public var id: String { rawValue }
    public var title: String { self == .claude ? "Claude" : "Codex" }
    public var cliName: String { self == .claude ? "Claude Code" : "Codex CLI" }
    public var setupURL: URL {
        URL(string: self == .claude ? "https://code.claude.com/docs/en/setup" : "https://developers.openai.com/codex/cli")!
    }
}

public struct Account: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var name: String
    public var email: String
    public var ready: Bool
    public var allowAuto: Bool
    public var provider: AgentProvider

    public init(id: String = UUID().uuidString.lowercased(), name: String, email: String = "",
                ready: Bool = false, allowAuto: Bool = false, provider: AgentProvider = .claude) {
        self.id = id; self.name = name; self.email = email
        self.ready = ready; self.allowAuto = allowAuto; self.provider = provider
    }
    private enum CodingKeys: String, CodingKey { case id, name, email, ready, allowAuto, provider }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        email = try values.decode(String.self, forKey: .email)
        ready = try values.decode(Bool.self, forKey: .ready)
        allowAuto = try values.decode(Bool.self, forKey: .allowAuto)
        // Existing v1 libraries contain Claude profiles. Never reassign their identity.
        provider = try values.decodeIfPresent(AgentProvider.self, forKey: .provider) ?? .claude
    }
}

public struct Configuration: Codable, Equatable, Sendable {
    public var version = 2
    public var accounts: [Account] = []
    public var selectedID: String?
    /// Autopilot: switch the Mac-wide account and start idle 5-hour windows.
    public var smartMode = true
    public var menuBarOnly = true
    /// Shares token totals with the user's other Macs through iCloud Drive. Nil means off.
    public var sync: Bool?
    /// While Claude Code runs Fable, Autopilot ranks accounts by Fable headroom. Nil means on.
    public var followFable: Bool?
    /// Live limits from Claude Code's statusline; nil means not yet decided (on by default).
    public var liveLimits: Bool?
    /// The 5-hour or weekly percentage at which Autopilot moves off an account. Nil means 95.
    public var swapAt: Double?
    /// The account the user chose for when the selector's account runs out; cleared once used.
    public var nextUp: String?
    public init() {}

    public var selected: Account? { accounts.first { $0.id == selectedID } }
    public mutating func step(_ offset: Int) {
        guard !accounts.isEmpty else { selectedID = nil; return }
        let current = accounts.firstIndex { $0.id == selectedID } ?? 0
        selectedID = accounts[((current + offset) % accounts.count + accounts.count) % accounts.count].id
    }
    public func validated() throws -> Configuration {
        guard version == 1 || version == 2 else { throw StorageError.unsupportedVersion }
        guard Set(accounts.map(\.id)).count == accounts.count,
              accounts.allSatisfy({ UUID(uuidString: $0.id) != nil && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              selectedID == nil || accounts.contains(where: { $0.id == selectedID }) else {
            throw StorageError.invalidConfiguration
        }
        var migrated = self
        // Prevent older releases from decoding Codex profiles as Claude and
        // overwriting their provider discriminator when saving the library.
        migrated.version = 2
        return migrated
    }
}

public struct UsageWindow: Codable, Equatable, Sendable {
    public var id: String
    public var label: String
    public var percent: Double
    public var resetsAt: Double?
    public init(id: String, label: String, percent: Double, resetsAt: Double?) {
        self.id = id; self.label = label; self.percent = percent; self.resetsAt = resetsAt
    }
    private enum CodingKeys: String, CodingKey { case id, label, percent, resetsAt }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try c.decode(String.self, forKey: .id)
        // Readings cached before 0.5.18 named model caps "seven_day_model:<name>".
        id = raw.hasPrefix("seven_day_model:") ? String(raw.dropFirst("seven_day_".count)) : raw
        label = try c.decode(String.self, forKey: .label)
        percent = try c.decode(Double.self, forKey: .percent)
        resetsAt = try c.decodeIfPresent(Double.self, forKey: .resetsAt)
    }
}

/// Paid usage past the plan's limits ("usage credits"), this month.
public struct ExtraUsage: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var used: Double
    public var limit: Double?
    public var currency: String
    public init(enabled: Bool, used: Double, limit: Double?, currency: String = "USD") {
        self.enabled = enabled; self.used = used; self.limit = limit; self.currency = currency
    }
    public func money(_ value: Double) -> String { value.formatted(.currency(code: currency)) }
    /// "$3.20 of $10 this month".
    public var summary: String { "\(money(used))\(limit.map { " of \(money($0))" } ?? "") this month" }
}

public struct AccountUsage: Codable, Equatable, Sendable {
    public var windows: [UsageWindow]
    public var stale: Bool
    /// Paid usage, Claude only; absent in readings from older versions.
    public var extra: ExtraUsage?
    /// Relative plan size (Pro 1, Max 5x 5, Max 20x 20). Missing means unknown, treated as 1.
    public var capacity: Double?
    public init(windows: [UsageWindow], stale: Bool = false, capacity: Double? = nil) {
        self.windows = windows; self.stale = stale; self.capacity = capacity
    }
    public var fiveHour: UsageWindow? { windows.first { $0.id == "five_hour" } }
    public var weekly: UsageWindow? { windows.first { $0.id == "seven_day" } }
    /// Fable's own weekly limit; when full it stops Fable sessions even with overall weekly room left.
    public var fable: UsageWindow? { windows.first { $0.id == "model:fable" } }
    /// The overall weekly limit and every model-scoped weekly limit; any full one stops work.
    public var weeklyLimits: [UsageWindow] { windows.filter { $0.id == "seven_day" || $0.id.hasPrefix("model:") } }
    /// Weekly caps that apply to one model only, such as "Weekly Fable".
    public var modelLimits: [UsageWindow] { windows.filter { $0.id.hasPrefix("model:") } }

    /// The account as Fable sees it. Fable may use half of the weekly limit, so its room is the
    /// smaller of what is left of the Fable cap and twice what is left of the weekly limit.
    /// Nil for a plan without a Fable cap, where Fable is billed as extra usage.
    public var forFable: AccountUsage? {
        // ponytail: assumes the Fable percent is of the Fable cap (100 = limited), like every other window.
        let fable = windows.first { $0.id == "model:fable" }
        // A Max plan whose usage lists no Fable cap yet has its whole Fable share left.
        guard fable != nil || (capacity ?? 1) >= 5 else { return nil }
        let room = min(100 - (fable?.percent ?? 0), 2 * (100 - (weekly?.percent ?? 0)))
        var copy = self
        copy.windows = windows.filter { $0.id != "seven_day" }
            + [UsageWindow(id: "seven_day", label: "Weekly Fable", percent: max(100 - room, 0), resetsAt: fable?.resetsAt ?? weekly?.resetsAt)]
        copy.capacity = (capacity ?? 1) / 2
        return copy
    }
}

/// A running Claude Code session: the model of its latest reply and the account it runs on.
public struct LiveSession: Codable, Equatable, Sendable, Identifiable {
    public var pid: Int
    public var name: String?
    public var status: String?
    /// When the status last changed, in seconds since 1970.
    public var statusSince: Double?
    /// The limit its latest reply says it hit ("fable", "session", "weekly"), and when.
    public var limitHit: String?
    public var limitAt: Double?
    /// The limit was hit on the login the session has now, not on one it was moved off.
    public var limitHere: Bool?
    /// When its login last moved to another account, in seconds since 1970.
    public var movedAt: Double?
    /// What it waits for while its status is "waiting": "dialog open" for a menu such as the account dialog.
    public var waitingFor: String?
    /// Commands it started that are still running; a restart would kill them.
    public var runningJobs: Int?
    /// The newest wrap-up token it confirmed in a reply, before its login moves to another account.
    public var readyToken: String?
    /// When it confirmed that token, while that reply is still its latest entry (nothing happened since).
    public var readyAt: Double?
    /// When Claude Code last refused to send for it because its login now belongs to another account.
    public var ownerRefusedAt: Double?
    /// Side A may exit and resume it: nothing it started is still running.
    public var restartable: Bool { inTerminal && (runningJobs ?? 0) == 0 }
    /// When its transcript last changed, and whether its last entry ended a turn.
    public var lastActivity: Double?
    public var turnEnded: Bool?
    /// "cli" for a session in a terminal; "sdk-cli" for a headless `claude -p` job, which has no tab.
    public var entrypoint: String?
    /// Side A can type into it: it runs in a terminal tab.
    public var inTerminal: Bool { entrypoint == nil || entrypoint == "cli" }
    public var model: String?
    public var accountID: String?
    public var id: Int { pid }
    public var onFable: Bool { model?.localizedCaseInsensitiveContains("fable") == true }
    public init(pid: Int, name: String? = nil, status: String? = nil, statusSince: Double? = nil, model: String? = nil, accountID: String? = nil) {
        self.pid = pid; self.name = name; self.status = status; self.statusSince = statusSince; self.model = model; self.accountID = accountID
    }
    /// Waiting on the user for 10 minutes, or "busy" for 15: on an account that is out of a limit
    /// the session needs, that is Claude Code's limit prompt or a turn stuck retrying the limit.
    /// A short wait is a normal permission prompt; a long busy turn on a working account is work.
    /// "Busy" also covers a finished turn waiting on background tasks, so a busy session counts as
    /// stuck only when its turn has not ended and its transcript has been silent for 15 minutes.
    public func looksStuck(now: Double) -> Bool {
        let elapsed = now - (statusSince ?? now)
        if status == "waiting" { return elapsed > 600 }
        guard status == "busy", elapsed > 900, turnEnded != true else { return false }
        return now - (lastActivity ?? statusSince ?? now) > 900
    }
}

public struct TokenRow: Codable, Hashable, Sendable {
    public var date: String?
    public var project: String?
    public var model: String?
    public var input: Int
    public var output: Int
    public var cacheWrite: Int
    public var cacheRead: Int
    public var total: Int { input + output + cacheWrite + cacheRead }
    public init(date: String? = nil, project: String? = nil, model: String? = nil, input: Int, output: Int, cacheWrite: Int, cacheRead: Int) {
        self.date = date; self.project = project; self.model = model
        self.input = input; self.output = output; self.cacheWrite = cacheWrite; self.cacheRead = cacheRead
    }
}

public struct ActivitySpan: Codable, Equatable, Sendable {
    public var date: String
    /// Responses per local hour, 0 to 23.
    public var hours: [Int]
    public init(date: String, hours: [Int]) { self.date = date; self.hours = hours }
}

/// Local Claude Code token use, read from transcripts the way ccusage does.
public struct UsageReport: Codable, Equatable, Sendable {
    public var days: [TokenRow]
    public var projects: [TokenRow]
    public var models: [TokenRow]
    public var activity: [ActivitySpan]
    /// Each day split by model; absent in reports cached by older versions.
    public var dayModels: [TokenRow]?
    /// Macs sharing totals through sync, this one included; empty or absent without sync.
    public var machines: [Machine]?
    /// Accounts set up on another Mac but not on this one.
    public var elsewhere: [RemoteAccount]?
    public init(days: [TokenRow], projects: [TokenRow], models: [TokenRow], activity: [ActivitySpan], dayModels: [TokenRow]? = nil,
                machines: [Machine]? = nil, elsewhere: [RemoteAccount]? = nil) {
        self.days = days; self.projects = projects; self.models = models; self.activity = activity; self.dayModels = dayModels
        self.machines = machines; self.elsewhere = elsewhere
    }
}

public struct Machine: Codable, Hashable, Sendable {
    public var name: String
    /// Tokens in the last seven days.
    public var tokens: Int
    public var updated: Double
    public var current: Bool
    public init(name: String, tokens: Int, updated: Double, current: Bool) {
        self.name = name; self.tokens = tokens; self.updated = updated; self.current = current
    }
}

public struct RemoteAccount: Codable, Hashable, Sendable {
    public var name: String
    public var email: String
    public var provider: AgentProvider
    public var machine: String
}

/// The user's usual working hours, learned from when transcripts show activity.
public struct WorkSchedule: Equatable, Sendable {
    /// Typical start and end of the working day, in minutes after local midnight.
    public var start: Int
    public var end: Int
    public static let lead = 120

    /// The day starts right after the longest quiet run of hours over the last 14 active days,
    /// so work that crosses midnight still counts as one day. Nil until a week of history
    /// exists, or when there is no quiet stretch of at least four hours (agents running all day).
    public init?(_ activity: [ActivitySpan]) {
        let recent = activity.suffix(14)
        guard recent.count >= 7 else { return nil }
        let totals = (0..<24).map { hour in recent.reduce(0) { $0 + ($1.hours.indices.contains(hour) ? $1.hours[hour] : 0) } }
        let quiet = totals.map { Double($0) <= Double(totals.max() ?? 0) * 0.2 }
        var best = (start: 0, length: 0)
        for first in 0..<24 where quiet[first] && !quiet[(first + 23) % 24] {
            var length = 0
            while length < 24, quiet[(first + length) % 24] { length += 1 }
            if length > best.length { best = (first, length) }
        }
        guard best.length >= 4, best.length < 24 else { return nil }
        start = (best.start + best.length) % 24 * 60
        end = best.start * 60
    }
    public init(start: Int, end: Int) { self.start = start; self.end = end }

    /// Priming starts two hours before the usual start, so the first window resets mid-session,
    /// and continues through the working day. Overnight windows would only lapse unused.
    public func allowsPriming(atMinute minute: Int) -> Bool {
        let from = (start - Self.lead + 1440) % 1440
        let span = (end - from + 1440) % 1440
        return (minute - from + 1440) % 1440 <= span
    }
}

/// When in the week the user works, from hourly activity over the last four weeks, so a
/// weekly forecast follows their rhythm (quiet weekends, busy afternoons) rather than a straight line.
public struct WeekRhythm: Sendable {
    /// Average responses per [weekday 0...6, Sunday first][hour].
    var weights: [[Double]]
    let calendar: Calendar
    var total: Double { weights.joined().reduce(0, +) }

    public init?(_ activity: [ActivitySpan], calendar: Calendar = .current) {
        let recent = activity.suffix(28)
        guard recent.count >= 7 else { return nil }
        var weights = Array(repeating: Array(repeating: 0.0, count: 24), count: 7)
        let parse = Date.ISO8601FormatStyle(timeZone: calendar.timeZone).year().month().day()
        var days = Array(repeating: 0.0, count: 7)
        for span in recent {
            guard let date = try? parse.parse(span.date) else { continue }
            let weekday = calendar.component(.weekday, from: date) - 1
            days[weekday] += 1
            for (hour, count) in span.hours.prefix(24).enumerated() { weights[weekday][hour] += Double(count) }
        }
        // Days without a span count as idle; every hour keeps a small floor so a rare hour is unlikely, not impossible.
        let weeks = max(days.max() ?? 1, 1)
        let sum = weights.joined().reduce(0, +) / weeks
        guard sum > 0 else { return nil }
        self.weights = weights.map { $0.map { $0 / weeks + sum / 168 * 0.05 } }
        self.calendar = calendar
    }

    /// Expected share of a week's activity between two moments, at most one week apart.
    public func share(from start: Double, to end: Double) -> Double {
        var moment = start, sum = 0.0
        while moment < end {
            let date = Date(timeIntervalSince1970: moment)
            let parts = calendar.dateComponents([.weekday, .hour, .minute, .second], from: date)
            let next = min(end, moment + 3600 - Double((parts.minute ?? 0) * 60 + (parts.second ?? 0)))
            sum += weights[(parts.weekday ?? 1) - 1][parts.hour ?? 0] * (next - moment) / 3600
            moment = next
        }
        return sum / total
    }

    /// When cumulative activity from `start` reaches `fraction` of a week, searching up to `limit`.
    public func moment(reaching fraction: Double, from start: Double, limit: Double) -> Double? {
        var moment = start, sum = 0.0
        while moment < limit {
            let piece = share(from: moment, to: moment + 3600)
            if sum + piece >= fraction { return moment + 3600 * (fraction - sum) / piece }
            sum += piece; moment += 3600
        }
        return nil
    }
}

/// A weekly window projected to its reset at the user's rhythm.
public struct WeekForecast: Equatable, Sendable {
    /// Expected percent used by the reset, uncapped.
    public var projected: Double
    /// Where usage would be now if the week followed the rhythm exactly, 0 to 1.
    public var expectedNow: Double
    /// When the limit is reached at this pace, if before the reset.
    public var runsOut: Double?

    public init?(_ window: UsageWindow, rhythm: WeekRhythm?, now: Double) {
        guard let reset = window.resetsAt, reset > now else { return nil }
        let start = reset - 7 * 86_400, used = min(max(window.percent, 0), 100)
        let elapsed = rhythm?.share(from: start, to: now) ?? min(max((now - start) / (7 * 86_400), 0), 1)
        expectedNow = elapsed
        // Too early in the week to say anything about pace.
        guard elapsed > 0.05, used > 0 else { projected = used; runsOut = nil; return }
        projected = used / elapsed
        guard projected >= 100 else { runsOut = nil; return }
        let needed = (100 - used) / projected
        runsOut = rhythm?.moment(reaching: needed, from: now, limit: reset) ?? (start + (now - start) * 100 / used)
    }
}

/// Decides which account should hold the Mac-wide login, and which idle windows to start.
/// Weekly quota is what expires unused, so the account that must burn quota fastest
/// before its weekly reset goes first; among near-ties, the 5-hour window that resets
/// soonest is used before it refills.
public enum Planner {
    /// Where Autopilot leaves an account; the app sets it from Settings.
    nonisolated(unsafe) public static var full = 97.0
    /// Where an account shows as limited.
    public static let limited = 97.0
    /// Autopilot moves only to an account below this; it follows a lower Move at setting.
    public static var switchTarget: Double { min(90, full - 5) }
    static let week = 7 * 24 * 3600.0

    static func live(_ window: UsageWindow?, _ now: Double) -> UsageWindow? {
        guard let window, let reset = window.resetsAt, reset > now else { return nil }
        return window
    }

    /// The fullest live weekly limit, overall or model-scoped (or overall only).
    static func tightestWeekly(_ usage: AccountUsage, _ now: Double, ignoringModelLimits: Bool = false) -> UsageWindow? {
        (ignoringModelLimits ? [usage.weekly].compactMap { $0 } : usage.weeklyLimits)
            .compactMap { live($0, now) }.max { $0.percent < $1.percent }
    }

    public static func hasHeadroom(_ usage: AccountUsage, now: Double, ignoringModelLimits: Bool = false) -> Bool {
        (live(usage.fiveHour, now)?.percent ?? 0) < full
            && (tightestWeekly(usage, now, ignoringModelLimits: ignoringModelLimits)?.percent ?? 0) < full
    }

    /// A running session should leave this account between turns: a limit it depends on (5-hour,
    /// weekly, and Fable's own weekly for a Fable session) has reached the switch target.
    public static func shouldLeave(_ usage: AccountUsage, onFable: Bool, now: Double) -> Bool {
        let limits = [usage.fiveHour, usage.weekly] + (onFable ? [usage.fable] : [])
        return limits.contains { (live($0, now)?.percent ?? 0) >= switchTarget }
    }

    /// A reading with a limit a session reported hitting raised to 100%, when that report is newer
    /// than the reading: the session's own error is proof even while the usage endpoint can't be read.
    public static func withEvidence(_ usage: AccountUsage?, limit: String, at: Double, readAt: Double, now: Double) -> AccountUsage {
        var value = usage ?? AccountUsage(windows: [])
        guard at > readAt else { return value }
        let id = limit == "fable" ? "model:fable" : limit == "weekly" ? "seven_day" : "five_hour"
        // The reset isn't in the error; hold it for an hour, after which a fresh reading decides.
        let window = UsageWindow(id: id, label: id, percent: 100, resetsAt: now + 3600)
        if let index = value.windows.firstIndex(where: { $0.id == id }) {
            value.windows[index].percent = 100
            value.windows[index].resetsAt = max(value.windows[index].resetsAt ?? 0, now + 60)
        } else {
            value.windows.append(window)
        }
        return value
    }

    /// A session on this account cannot make requests at all: a limit it needs is at 100%.
    /// Between 97% and 100% it still works, so only this justifies interrupting a turn.
    public static func isExhausted(_ usage: AccountUsage, onFable: Bool, now: Double) -> Bool {
        let limits = [usage.fiveHour, usage.weekly] + (onFable ? [usage.fable] : [])
        return limits.contains { (live($0, now)?.percent ?? 0) >= 100 }
    }

    /// A session on this account cannot run: a limit it depends on is spent.
    public static func isSpent(_ usage: AccountUsage, onFable: Bool, now: Double) -> Bool {
        let limits = [usage.fiveHour, usage.weekly] + (onFable ? [usage.fable] : [])
        return limits.contains { (live($0, now)?.percent ?? 0) >= full }
    }

    /// Fable first: an account with Fable room left. Only when every Fable limit is spent does it
    /// pick by the overall limits, and `fableSpent` tells the caller to send Fable to Opus.
    public static func pick(_ candidates: [Account], usage: [String: AccountUsage], active: String?, now: Double) -> (id: String?, fableSpent: Bool) {
        if let id = best(candidates, usage: usage, active: active, now: now) { return (id, false) }
        let id = best(candidates, usage: usage, active: active, now: now, ignoringModelLimits: true)
        return (id, id != nil)
    }

    /// Weekly quota (in Pro-plan percent) that must be used per hour to avoid losing it at reset.
    public static func urgency(_ usage: AccountUsage, now: Double) -> Double {
        let weekly = live(usage.weekly, now)
        let remaining = 100 - (weekly?.percent ?? 0)
        let hours = max(((weekly?.resetsAt ?? now + week) - now) / 3600, 1)
        return remaining / hours * (usage.capacity ?? 1)
    }

    /// Earliest moment any account regains headroom, for when every account is limited.
    public static func nextAvailable(_ candidates: [Account], usage: [String: AccountUsage], now: Double) -> (Account, Double)? {
        candidates.filter { $0.ready }.compactMap { account -> (Account, Double)? in
            guard let value = usage[account.id] else { return nil }
            // Same bars as switching: a 5-hour window counts as blocked from the switch target.
            let blocking = [live(value.fiveHour, now).flatMap { $0.percent >= switchTarget ? $0 : nil }].compactMap { $0 }
                + value.weeklyLimits.compactMap { live($0, now) }.filter { $0.percent >= full }
            guard let reset = blocking.compactMap(\.resetsAt).max() else { return nil }
            return (account, reset)
        }.min { $0.1 < $1.1 }
    }

    /// Minutes until a window reaches the limit at the observed pace, from (time, percent) samples.
    /// Counts down from the last sample; samples older than ten minutes say nothing about the pace now.
    public static func minutesToLimit(_ samples: [(Double, Double)], now: Double? = nil) -> Double? {
        guard let first = samples.first, let last = samples.last, last.0 - first.0 >= 300,
              last.1 > first.1, last.1 < full else { return nil }
        let since = ((now ?? last.0) - last.0) / 60
        guard since < 10 else { return nil }
        let perMinute = (last.1 - first.1) / ((last.0 - first.0) / 60)
        return max((full - last.1) / perMinute - since, 0)
    }

    /// How long an account lasts the group that moves to it: the smaller of its 5-hour and tightest
    /// weekly room, in Pro-plan percent.
    public static func room(_ usage: AccountUsage, now: Double, ignoringModelLimits: Bool = false) -> Double {
        let five = 100 - (live(usage.fiveHour, now)?.percent ?? 0)
        let week = 100 - (tightestWeekly(usage, now, ignoringModelLimits: ignoringModelLimits)?.percent ?? 0)
        return min(five, week) * (usage.capacity ?? 1)
    }

    /// `preferRoom` is for running sessions: every move stops them at Claude Code's account check,
    /// so they keep a usable account. When they must move: use it or lose it. Of the accounts with
    /// room for a real stretch of work (a quarter of the most any offers), the one whose limit resets
    /// first, so quota that would expire unused is spent before quota that keeps.
    public static func best(_ candidates: [Account], usage: [String: AccountUsage], active: String?, now: Double,
                            ignoringModelLimits: Bool = false, lastResort: Bool = false, preferRoom: Bool = false) -> String? {
        let eligible = candidates.filter { account in
            guard account.ready, account.allowAuto, let value = usage[account.id], !value.stale else { return false }
            // Only move to an account with real room; the active one may run up to the limit.
            // A new pick also needs room below the switch target, so sessions are not sent to an account about to run out,
            // unless the caller's account is already spent: then any room left beats none.
            return hasHeadroom(value, now: now, ignoringModelLimits: ignoringModelLimits) && (account.id == active || lastResort
                || ((live(value.fiveHour, now)?.percent ?? 0) < switchTarget
                    && (tightestWeekly(value, now, ignoringModelLimits: ignoringModelLimits)?.percent ?? 0) < switchTarget))
        }
        if preferRoom {
            if let active, eligible.contains(where: { $0.id == active }) { return active }
            let roomOf = { (account: Account) in room(usage[account.id]!, now: now, ignoringModelLimits: ignoringModelLimits) }
            let resetOf = { (account: Account) in
                tightestWeekly(usage[account.id]!, now, ignoringModelLimits: ignoringModelLimits)?.resetsAt ?? .infinity
            }
            guard let most = eligible.map(roomOf).max() else { return nil }
            return eligible.filter { roomOf($0) >= most / 4 }
                .min { (resetOf($0), -roomOf($0)) < (resetOf($1), -roomOf($1)) }?.id
        }
        guard let top = eligible.map({ urgency(usage[$0.id]!, now: now) }).max() else { return nil }
        let pick = eligible.filter { urgency(usage[$0.id]!, now: now) >= top * 0.75 }
            .min { (live(usage[$0.id]!.fiveHour, now)?.resetsAt ?? .infinity) < (live(usage[$1.id]!.fiveHour, now)?.resetsAt ?? .infinity) }
        // Hysteresis: keep a usable active account unless the pick is clearly more urgent.
        if let active, let current = eligible.first(where: { $0.id == active }), let pick, pick.id != active,
           urgency(usage[pick.id]!, now: now) < urgency(usage[current.id]!, now: now) * 1.5 {
            return active
        }
        return pick?.id
    }

    /// A live reading whose weekly window resets at a different time than the account's own
    /// (still running) week came from another account's login.
    public static func belongsElsewhere(_ windows: [UsageWindow], known: AccountUsage?, now: Double) -> Bool {
        guard let mine = known?.weekly?.resetsAt, mine > now,
              let theirs = windows.first(where: { $0.id == "seven_day" })?.resetsAt else { return false }
        return abs(mine - theirs) > 3600
    }

    /// A 5-hour window only starts on the first message; starting it early makes it reset early.
    public static func shouldPrime(_ account: Account, usage: AccountUsage?, now: Double) -> Bool {
        guard account.ready, account.allowAuto, let usage, !usage.stale else { return false }
        // A plan with no 5-hour window has nothing to start.
        guard account.provider == .claude || usage.fiveHour != nil else { return false }
        return live(usage.fiveHour, now) == nil && (tightestWeekly(usage, now)?.percent ?? 0) < full
    }
}

public enum StorageError: LocalizedError {
    case unsupportedVersion, invalidConfiguration
    public var errorDescription: String? {
        switch self {
        case .unsupportedVersion: "This library was saved by a newer version of Side A. Update the app to open it."
        case .invalidConfiguration: "The account library could not be read safely. Your saved file has been left untouched."
        }
    }
}

public enum PrivateFile {
    public static func write<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(value)
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    public static func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }
}

public enum Shell {
    public static func quote(_ string: String) -> String {
        "'" + string.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
