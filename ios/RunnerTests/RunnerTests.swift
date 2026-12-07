import XCTest
@testable import Runner

final class RunnerTests: XCTestCase {
  func testCallKitIsDisabledForMainlandChina() {
    XCTAssertFalse(MatzavCallKitAvailability.allowsObservation(in: "CHN"))
    XCTAssertFalse(MatzavCallKitAvailability.allowsObservation(in: "chn"))
  }

  func testCallKitIsDisabledWhenStorefrontIsUnavailable() {
    for code in [nil, "", "CN", "ZZZ", "123"] as [String?] {
      XCTAssertFalse(MatzavCallKitAvailability.allowsObservation(in: code))
    }
  }

  func testCallKitRemainsAvailableInOtherStorefronts() {
    for code in ["ISR", "USA", "HKG", "MAC", "TWN"] {
      XCTAssertTrue(MatzavCallKitAvailability.allowsObservation(in: code))
    }
  }
}
