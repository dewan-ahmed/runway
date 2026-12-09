import Foundation
import RunwaySnapshotCore
import XCTest

final class SnapshotModelTests: XCTestCase {
    private func sampleJSON(status: String = "ok", label: String = "OK", expiresAt: String = "2026-11-04T13:00:00.000Z", version: Int = 1) -> Data {
        let json = """
        {
          "snapshot_version": \(version),
          "generated_at": "2026-11-04T12:00:00.000Z",
          "expires_at": "\(expiresAt)",
          "ttl_minutes": 60,
          "source": "devin",
          "unit": "ACU",
          "source_updated_at": "2026-11-04T11:55:00Z",
          "period_start": "2026-11-01",
          "period_end": "2026-11-30",
          "as_of": "2026-11-04",
          "used": 40,
          "budget": 100,
          "remaining": 60,
          "used_percent": 40,
          "daily_rate": 10,
          "forecast": 85,
          "forecast_percent": 85,
          "runway_days": 6,
          "exhaustion_date": "2026-11-10",
          "status": "\(status)",
          "status_label": "\(label)"
        }
        """
        return Data(json.utf8)
    }

    func testFreshWarningSnapshotIncludesTextAndSymbol() {
        let now = SnapshotLoader.parseRFC3339("2026-11-04T12:15:00Z")!
        let state = SnapshotLoader.decode(data: sampleJSON(status: "warning", label: "WARNING"), now: now)
        if case .warning(let snap) = state {
            XCTAssertEqual(snap.source, "devin")
            XCTAssertEqual(state.menuBarTitle, "WARN 85%")
            XCTAssertEqual(state.badgeText, "WARNING")
            XCTAssertEqual(state.symbolName, "exclamationmark.triangle.fill")
        } else {
            XCTFail("Expected warning state, got \(state)")
        }
    }

    func testStaleSnapshotIsExplicitlySurfaced() {
        let now = SnapshotLoader.parseRFC3339("2026-11-04T13:20:00Z")!
        let state = SnapshotLoader.decode(data: sampleJSON(), now: now)
        if case .stale(_, let expiredSeconds) = state {
            XCTAssertEqual(expiredSeconds, 1200)
            XCTAssertEqual(state.menuBarTitle, "STALE")
            XCTAssertEqual(state.badgeText, "STALE SNAPSHOT")
        } else {
            XCTFail("Expected stale state, got \(state)")
        }
    }

    func testInvalidJSONAndUnsupportedVersionAreSurfaced() {
        let bad = SnapshotLoader.decode(data: Data("{bad".utf8))
        if case .invalid = bad {
            XCTAssertEqual(bad.menuBarTitle, "INVALID")
        } else {
            XCTFail("Expected invalid state for malformed JSON")
        }

        let futureVersion = SnapshotLoader.decode(data: sampleJSON(version: 99))
        if case .invalid(_, let reason) = futureVersion {
            XCTAssertTrue(reason.contains("unsupported snapshot_version"))
        } else {
            XCTFail("Expected invalid state for unsupported version")
        }
    }

    func testMissingFileIsSurfaced() {
        let state = SnapshotLoader.load(from: "/nonexistent/runway-snapshot.json")
        if case .missing = state {
            XCTAssertEqual(state.menuBarTitle, "NO DATA")
        } else {
            XCTFail("Expected missing state")
        }
    }
}
