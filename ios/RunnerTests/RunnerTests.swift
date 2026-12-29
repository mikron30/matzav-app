import XCTest
import StoreKit
import StoreKitTest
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

  func testReplayedOrRestoredPurchaseIsNotNewPayment() {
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

  @MainActor
  func testRestoreExistingVerifiedEntitlementSkipsSync() async throws {
    var syncCalls = 0
    let result = try await MatzavPremiumRestorePolicy.resolve(
      findVerified: { "verified" },
      sync: { syncCalls += 1; throw NSError(domain: "StoreKit", code: 1) }
    )
    XCTAssertEqual(result, "verified")
    XCTAssertEqual(syncCalls, 0)
  }

  @MainActor
  func testRestoreMissingEntitlementAfterSuccessfulSyncStaysFree() async throws {
    var syncCalls = 0
    let result: String? = try await MatzavPremiumRestorePolicy.resolve(
      findVerified: { nil }, sync: { syncCalls += 1 }
    )
    XCTAssertNil(result)
    XCTAssertEqual(syncCalls, 1)
  }

  @MainActor
  func testRestoreObtainsVerifiedEntitlementAfterSync() async throws {
    var synced = false
    let result = try await MatzavPremiumRestorePolicy.resolve(
      findVerified: { synced ? "verified" : nil },
      sync: { synced = true }
    )
    XCTAssertEqual(result, "verified")
  }

  @MainActor
  func testRestoreSyncErrorRechecksVerifiedEntitlement() async throws {
    var synced = false
    let result = try await MatzavPremiumRestorePolicy.resolve(
      findVerified: { synced ? "verified" : nil },
      sync: { synced = true; throw NSError(domain: "StoreKit", code: 1) }
    )
    XCTAssertEqual(result, "verified")
  }

  @MainActor
  func testRestoreSyncErrorWithoutEntitlementNeverGrantsAccess() async {
    var checks = 0
    do {
      let _: String? = try await MatzavPremiumRestorePolicy.resolve(
        findVerified: { checks += 1; return nil },
        sync: { throw NSError(domain: "StoreKit", code: 1) }
      )
      XCTFail("A sync error without verified ownership must remain an error")
    } catch {
      XCTAssertEqual((error as NSError).domain, "StoreKit")
    }
    XCTAssertEqual(checks, 2)
  }

  // This uses Apple's local StoreKit test environment, not a live App Store
  // sandbox account. It exercises the exact production entitlement reader and
  // verified-result processing against real simulated StoreKit transactions.
  @available(iOS 17.0, *)
  @MainActor
  func testStoreKitPremiumEntitlementLifecycle() async throws {
    let configuration = try XCTUnwrap(
      Bundle(for: type(of: self)).url(forResource: "Premium", withExtension: "storekit")
    )
    let session = try SKTestSession(contentsOf: configuration)
    session.resetToDefaultState()
    session.disableDialogs = true
    session.clearTransactions()
    defer { session.clearTransactions() }

    let initiallyOwned = await MatzavPremiumStore.hasVerifiedEntitlement()
    XCTAssertFalse(initiallyOwned)
    let products = try await Product.products(for: [MatzavPremiumStore.productID])
    let product = try XCTUnwrap(products.first)
    XCTAssertEqual(product.type, .nonConsumable)
    // Deliberately different from the App Store's $4.99 price. Do not
    // attempt a purchase if this simulator is using the live sandbox.
    guard product.price == Decimal(string: "1.23") else {
      XCTFail("StoreKit is not using the dedicated local test configuration")
      return
    }
    let startedAt = Date()
    // A headless XCTest runner has no purchase confirmation scene; calling
    // Product.purchase() here stalled waiting for UI. Create the real local
    // test transaction through SKTestSession, then independently require
    // StoreKit's verified current entitlement before exercising production code.
    let simulated = try await session.buyProduct(identifier: product.id)
    XCTAssertEqual(simulated.environment, .xcode)
    XCTAssertEqual(simulated.productID, product.id)
    var verifiedTransaction: StoreKit.Transaction?
    for _ in 0..<30 {
      for await result in StoreKit.Transaction.currentEntitlements {
        if case .verified(let transaction) = result,
           transaction.productID == product.id, transaction.revocationDate == nil {
          verifiedTransaction = transaction
          break
        }
      }
      if verifiedTransaction != nil { break }
      try await Task.sleep(nanoseconds: 200_000_000)
    }
    let transaction = try XCTUnwrap(verifiedTransaction,
      "A fresh local StoreKit purchase must yield a verified entitlement")
    XCTAssertEqual(transaction.environment, .xcode)
    XCTAssertEqual(transaction.id, simulated.id)
    let purchased = await MatzavPremiumStore.processVerifiedPurchase(
      transaction, startedAt: startedAt
    )
    XCTAssertEqual(purchased, "purchased")
    let owned = await MatzavPremiumStore.hasVerifiedEntitlement()
    XCTAssertTrue(owned)

    // Recreate the prior-purchase result from App Review. Current entitlement
    // allows access, but this old transaction is not a second charge.
    let later = transaction.purchaseDate.addingTimeInterval(60)
    let restored = await MatzavPremiumStore.processVerifiedPurchase(
      transaction, startedAt: later
    )
    XCTAssertEqual(restored, "restored")
    XCTAssertEqual(session.allTransactions().count, 1)

    let testTransaction = try XCTUnwrap(session.allTransactions().first)
    try session.refundTransaction(identifier: testTransaction.identifier)
    // StoreKit delivers revocation asynchronously; allow a short propagation
    // interval without hiding a persistent incorrect entitlement.
    var revoked = false
    for _ in 0..<30 {
      if !(await MatzavPremiumStore.hasVerifiedEntitlement()) {
        revoked = true
        break
      }
      try await Task.sleep(nanoseconds: 200_000_000)
    }
    XCTAssertTrue(revoked, "Refunded Premium must no longer be entitled")
    let stale = await MatzavPremiumStore.processVerifiedPurchase(
      transaction, startedAt: later
    )
    XCTAssertEqual(stale, "unverified")
  }
}
