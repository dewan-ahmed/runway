import Foundation

public struct SnapshotScopeSummary: Codable, Equatable, Identifiable {
    public let id: String
    public let status: String
    public let statusLabel: String
    public let used: Double
    public let budget: Double
    public let remaining: Double
    public let usedPercent: Double
    public let forecastPercent: Double
    public let exhaustionDate: String

    enum CodingKeys: String, CodingKey {
        case id
        case status
        case statusLabel = "status_label"
        case used
        case budget
        case remaining
        case usedPercent = "used_percent"
        case forecastPercent = "forecast_percent"
        case exhaustionDate = "exhaustion_date"
    }
}

public struct UsageSnapshot: Codable, Equatable {
    public let snapshotVersion: Int
    public let generatedAt: String
    public let expiresAt: String
    public let ttlMinutes: Int
    public let source: String
    public let unit: String
    public let sourceUpdatedAt: String
    public let periodStart: String
    public let periodEnd: String
    public let asOf: String
    public let used: Double
    public let budget: Double
    public let remaining: Double
    public let usedPercent: Double
    public let dailyRate: Double
    public let forecast: Double
    public let forecastPercent: Double
    public let runwayDays: Double
    public let exhaustionDate: String
    public let status: String
    public let statusLabel: String
    public let scopes: [SnapshotScopeSummary]?

    enum CodingKeys: String, CodingKey {
        case snapshotVersion = "snapshot_version"
        case generatedAt = "generated_at"
        case expiresAt = "expires_at"
        case ttlMinutes = "ttl_minutes"
        case source
        case unit
        case sourceUpdatedAt = "source_updated_at"
        case periodStart = "period_start"
        case periodEnd = "period_end"
        case asOf = "as_of"
        case used
        case budget
        case remaining
        case usedPercent = "used_percent"
        case dailyRate = "daily_rate"
        case forecast
        case forecastPercent = "forecast_percent"
        case runwayDays = "runway_days"
        case exhaustionDate = "exhaustion_date"
        case status
        case statusLabel = "status_label"
        case scopes
    }
}

public enum SnapshotState: Equatable {
    case ok(UsageSnapshot)
    case warning(UsageSnapshot)
    case stop(UsageSnapshot)
    case stale(UsageSnapshot, expiredSeconds: Int)
    case missing(path: String)
    case invalid(path: String, reason: String)

    /// Accessible menu-bar label that always includes explicit status text
    /// rather than relying on color alone.
    public var menuBarTitle: String {
        switch self {
        case .ok(let s):
            return "OK \(Int(s.forecastPercent.rounded()))%"
        case .warning(let s):
            return "WARN \(Int(s.forecastPercent.rounded()))%"
        case .stop(let s):
            return "STOP \(Int(s.forecastPercent.rounded()))%"
        case .stale:
            return "STALE"
        case .missing:
            return "NO DATA"
        case .invalid:
            return "INVALID"
        }
    }

    public var symbolName: String {
        switch self {
        case .ok:
            return "checkmark.circle.fill"
        case .warning:
            return "exclamationmark.triangle.fill"
        case .stop:
            return "xmark.octagon.fill"
        case .stale:
            return "clock.badge.exclamationmark"
        case .missing, .invalid:
            return "questionmark.circle"
        }
    }

    public var badgeText: String {
        switch self {
        case .ok:
            return "OK"
        case .warning:
            return "WARNING"
        case .stop:
            return "STOP"
        case .stale:
            return "STALE SNAPSHOT"
        case .missing:
            return "SNAPSHOT MISSING"
        case .invalid:
            return "SNAPSHOT INVALID"
        }
    }

    public var accessibilitySummary: String {
        switch self {
        case .ok(let s), .warning(let s), .stop(let s):
            return "Runway status \(badgeText): \(s.used) of \(s.budget) \(s.unit) used, forecast \(s.forecastPercent) percent"
        case .stale(let s, let expiredSeconds):
            let mins = max(1, expiredSeconds / 60)
            return "Runway snapshot is stale by \(mins) minutes. Last status was \(s.statusLabel)."
        case .missing(let path):
            return "Runway snapshot file not found at \(path)"
        case .invalid(_, let reason):
            return "Runway snapshot file is invalid: \(reason)"
        }
    }
}

public enum SnapshotLoader {
    public static let supportedVersion = 1

    public static func defaultSnapshotPath(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = NSHomeDirectory()
    ) -> String {
        if let override = environment["RUNWAY_SNAPSHOT_PATH"], !override.isEmpty {
            return (override as NSString).expandingTildeInPath
        }
        return (homeDirectory as NSString).appendingPathComponent(".config/runway/snapshot.json")
    }

    public static func parseRFC3339(_ value: String) -> Date? {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractional.date(from: value) {
            return date
        }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: value)
    }

    public static func load(from path: String, now: Date = Date()) -> SnapshotState {
        guard FileManager.default.fileExists(atPath: path) else {
            return .missing(path: path)
        }
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: path))
        } catch {
            return .invalid(path: path, reason: "unable to read file: \(error.localizedDescription)")
        }
        return decode(data: data, path: path, now: now)
    }

    public static func decode(data: Data, path: String = "", now: Date = Date()) -> SnapshotState {
        let snapshot: UsageSnapshot
        do {
            snapshot = try JSONDecoder().decode(UsageSnapshot.self, from: data)
        } catch {
            return .invalid(path: path, reason: "invalid JSON: \(error.localizedDescription)")
        }
        guard snapshot.snapshotVersion == supportedVersion else {
            return .invalid(
                path: path,
                reason: "unsupported snapshot_version \(snapshot.snapshotVersion) (expected \(supportedVersion))"
            )
        }
        guard let expiresAt = parseRFC3339(snapshot.expiresAt) else {
            return .invalid(path: path, reason: "invalid expires_at timestamp")
        }
        if now > expiresAt {
            let expiredSeconds = Int(now.timeIntervalSince(expiresAt))
            return .stale(snapshot, expiredSeconds: expiredSeconds)
        }
        switch snapshot.status {
        case "ok":
            return .ok(snapshot)
        case "warning":
            return .warning(snapshot)
        case "stop":
            return .stop(snapshot)
        default:
            return .invalid(path: path, reason: "unknown status \"\(snapshot.status)\"")
        }
    }
}
