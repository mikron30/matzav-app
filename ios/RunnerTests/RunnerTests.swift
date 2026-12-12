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

  func testNewStoreKitPurchaseCanGrantPremium() {
    let start = Date(timeIntervalSince1970: 1_800_000_000.7)
    let purchase = Date(timeIntervalSince1970: 1_800_000_000)
    XCTAssertTrue(MatzavPremiumPurchasePolicy.isNewPurchase(
      purchasedAt: purchase, originalPurchaseAt: purchase, startedAt: start
    ))
  }

  func testReplayedOrRestoredPurchaseCannotCompleteBuy() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let old = start.addingTimeInterval(-60)
    let now = start.addingTimeInterval(1)
    XCTAssertFalse(MatzavPremiumPurchasePolicy.isNewPurchase(
      purchasedAt: old, originalPurchaseAt: old, startedAt: start
    ))
    XCTAssertFalse(MatzavPremiumPurchasePolicy.isNewPurchase(
      purchasedAt: now, originalPurchaseAt: old, startedAt: start
    ))
  }
}
