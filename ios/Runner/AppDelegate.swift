import CallKit
import Flutter
import StoreKit
import os
import UIKit

enum MatzavCallKitAvailability {
  static func allowsObservation(in countryCode: String?) -> Bool {
    guard let code = countryCode?.uppercased(), code != "CHN", code != "ZZZ" else {
      return false
    }
    // StoreKit storefronts use ISO 3166-1 alpha-3 codes, not device locale.
    return code.utf8.count == 3 && code.utf8.allSatisfy { (65...90).contains($0) }
  }
}

private final class MatzavAutomaticStatusMonitor: NSObject, CXCallObserverDelegate {
  // Do not instantiate CallKit until the App Store storefront is known and allowed.
  private var callObserver: CXCallObserver?
  private var storefrontLookup: Task<Void, Never>?
  private var storefrontUpdates: Task<Void, Never>?
  private weak var channel: FlutterMethodChannel?

  private var callsEnabled = false
  private var sleepEnabled = false
  private var derivedSleepActive = false

  init(channel: FlutterMethodChannel) {
    self.channel = channel
    super.init()
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(refreshCallStorefront),
      name: UIApplication.didBecomeActiveNotification,
      object: nil
    )
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
    storefrontLookup?.cancel()
    storefrontUpdates?.cancel()
  }

  func start(callsEnabled: Bool, sleepEnabled: Bool) {
    let wasEnabled = self.callsEnabled
    self.callsEnabled = callsEnabled
    self.sleepEnabled = sleepEnabled

    if !sleepEnabled {
      derivedSleepActive = false
    }

    if !callsEnabled {
      stopWatchingStorefront()
    } else if !wasEnabled {
      startWatchingStorefront()
      refreshCallStorefront()
    }
    emitCurrentOverride()
  }

  func stop() {
    callsEnabled = false
    sleepEnabled = false
    derivedSleepActive = false
    stopWatchingStorefront()
    emitCurrentOverride()
  }

  func setDerivedSleepActive(_ active: Bool) {
    derivedSleepActive = sleepEnabled && active
    emitCurrentOverride()
  }

  func currentOverride() -> String {
    if let callObserver {
      // Match Android behavior: only an established conversation counts as
      // "onCall". Ringing/dialing alone does not change the user's status.
      let activeConnectedCall = callObserver.calls.contains {
        $0.hasConnected && !$0.hasEnded
      }
      if activeConnectedCall {
        return "onCall"
      }
    }

    if sleepEnabled && derivedSleepActive {
      return "sleeping"
    }

    return "none"
  }

  func diagnostics() -> [String: Any] {
    let calls = callObserver?.calls ?? []
    return [
      "platform": "ios",
      "callsEnabled": callObserver != nil,
      "sleepEnabled": sleepEnabled,
      "derivedSleepActive": derivedSleepActive,
      "observedCallCount": calls.count,
      "connectedCallCount": calls.filter { $0.hasConnected && !$0.hasEnded }.count,
      "currentOverride": currentOverride(),
    ]
  }

  func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
    guard self.callObserver === callObserver else { return }
    emitCurrentOverride()
  }

  private func startWatchingStorefront() {
    guard storefrontUpdates == nil else { return }
    if #available(iOS 15.0, *) {
      storefrontUpdates = Task { @MainActor [weak self] in
        for await storefront in Storefront.updates {
          guard !Task.isCancelled, let self, self.callsEnabled else { return }
          self.storefrontLookup?.cancel()
          self.applyCallStorefront(storefront.countryCode)
        }
      }
    }
  }

  private func stopWatchingStorefront() {
    storefrontLookup?.cancel()
    storefrontLookup = nil
    storefrontUpdates?.cancel()
    storefrontUpdates = nil
    detachCallObserver()
  }

  @objc private func refreshCallStorefront() {
    guard callsEnabled else { return }
    storefrontLookup?.cancel()
    if #available(iOS 15.0, *) {
      // Recheck on activation, without using an old region while the lookup runs.
      detachCallObserver()
      emitCurrentOverride()
      storefrontLookup = Task { @MainActor [weak self] in
        let storefront = await Storefront.current
        guard !Task.isCancelled, let self, self.callsEnabled else { return }
        self.applyCallStorefront(storefront?.countryCode)
      }
    } else {
      applyCallStorefront(SKPaymentQueue.default().storefront?.countryCode)
    }
  }

  private func applyCallStorefront(_ countryCode: String?) {
    if callsEnabled && MatzavCallKitAvailability.allowsObservation(in: countryCode) {
      if callObserver == nil {
        let observer = CXCallObserver()
        callObserver = observer
        observer.setDelegate(self, queue: .main)
      }
    } else {
      detachCallObserver()
    }
    emitCurrentOverride()
  }

  private func detachCallObserver() {
    callObserver?.setDelegate(nil, queue: nil)
    callObserver = nil
  }

  private func emitCurrentOverride() {
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.channel?.invokeMethod(
        "statusOverrideChanged",
        arguments: ["activity": self.currentOverride()]
      )
    }
  }
}

// The iOS buy button uses the result of its own StoreKit purchase call.
// Distinguish a new purchase from a previously owned entitlement. A prior
// transaction may restore access, but only if StoreKit verifies current ownership.
enum MatzavPremiumPurchasePolicy {
  static func isNewPurchase(
    purchasedAt: Date,
    originalPurchaseAt: Date,
    startedAt: Date
  ) -> Bool {
    // StoreKit can report purchase dates at whole-second precision.
    let startSecond = floor(startedAt.timeIntervalSince1970)
    return purchasedAt.timeIntervalSince1970 >= startSecond
      && originalPurchaseAt.timeIntervalSince1970 >= startSecond
  }
}

// Restore succeeds only from an independently verified current entitlement.
// Avoid a redundant authentication/StoreKit sync when ownership is already
// established. If a sync fails, recheck StoreKit before propagating the error.
@MainActor
enum MatzavPremiumRestorePolicy {
  static func resolve<Entitlement>(
    findVerified: () async -> Entitlement?,
    sync: () async throws -> Void
  ) async throws -> Entitlement? {
    if let verified = await findVerified() { return verified }
    do {
      try await sync()
    } catch {
      if let verified = await findVerified() { return verified }
      throw error
    }
    return await findVerified()
  }
}

@available(iOS 15.0, *)
@MainActor
enum MatzavPremiumStore {
  static let productID = "matzav_premium"
  private static var busy = false
  private static var cachedProduct: Product?
  private static let log = Logger(subsystem: "com.mikron30.matzav", category: "PremiumStore")

  static func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) async {
    do {
      switch call.method {
      case "product":
        let product = try await loadProduct()
        cachedProduct = product
        var response: [String: Any] = ["available": AppStore.canMakePayments]
        if AppStore.canMakePayments, let product {
          response["price"] = product.displayPrice
        }
        result(response)
      case "currentEntitlement":
        // StoreKit is the source of truth, even on a clean installation.
        // No local purchase marker or automatic AppStore.sync() is required.
        result(await hasVerifiedEntitlement())
      case "purchase":
        result(try await purchase())
      case "restore":
        result(try await restore())
      default:
        result(FlutterMethodNotImplemented)
      }
    } catch {
      result(FlutterError(
        code: "STOREKIT_OPERATION_FAILED",
        message: error.localizedDescription,
        details: nil
      ))
    }
  }

  private static func loadProduct() async throws -> Product? {
    try await Product.products(for: [productID]).first {
      $0.id == productID && $0.type == .nonConsumable
    }
  }

  private static func currentEntitlement() async -> StoreKit.Transaction? {
    for await entitlement in StoreKit.Transaction.currentEntitlements {
      if case .verified(let transaction) = entitlement, isPremium(transaction) {
        return transaction
      }
    }
    return nil
  }

  static func hasVerifiedEntitlement() async -> Bool {
    await currentEntitlement() != nil
  }

  private static func isPremium(_ transaction: StoreKit.Transaction) -> Bool {
    transaction.productID == productID
      && transaction.productType == .nonConsumable
      && transaction.revocationDate == nil
  }

  private static func purchase() async throws -> String {
    guard !busy, AppStore.canMakePayments else { return "unavailable" }
    busy = true
    defer { busy = false }
    // Use the product already shown in the paywall. Don't defer the system
    // purchase sheet behind a second product or entitlement request.
    guard let product = cachedProduct else { return "unavailable" }
    log.notice("Starting Premium purchase confirmation")

    let startedAt = Date()
    let outcome: Product.PurchaseResult
    if #available(iOS 18.2, *) {
      // Attach the sheet to the active app UI, including iPad windowed scenes.
      guard let viewController = purchasePresenter() else { return "unavailable" }
      outcome = try await product.purchase(confirmIn: viewController, options: [])
    } else {
      outcome = try await product.purchase()
    }

    log.notice("StoreKit returned a Premium purchase result")
    switch outcome {
    case .success(.verified(let transaction)):
      return await processVerifiedPurchase(transaction, startedAt: startedAt)
    case .success(.unverified):
      return "unverified"
    case .pending:
      return "pending"
    case .userCancelled:
      return "cancelled"
    @unknown default:
      return "unavailable"
    }
  }

  // Called only for a StoreKit .verified purchase result. Older receipts are
  // not new payments; re-check actual entitlement rather than reporting an error
  // or trusting a stale purchase date. This also handles an account that becomes
  // entitled between rendering the paywall and tapping Buy.
  static func processVerifiedPurchase(
    _ transaction: StoreKit.Transaction,
    startedAt: Date
  ) async -> String {
    guard isPremium(transaction) else { return "unverified" }
    if MatzavPremiumPurchasePolicy.isNewPurchase(
      purchasedAt: transaction.purchaseDate,
      originalPurchaseAt: transaction.originalPurchaseDate,
      startedAt: startedAt
    ) {
      await transaction.finish()
      return "purchased"
    }
    guard await hasVerifiedEntitlement() else { return "unverified" }
    await transaction.finish()
    return "restored"
  }

  private static func restore() async throws -> Bool {
    guard !busy else { return false }
    busy = true
    defer { busy = false }
    guard let transaction = try await MatzavPremiumRestorePolicy.resolve(
      findVerified: { await Self.currentEntitlement() },
      sync: { try await AppStore.sync() }
    ) else { return false }
    await transaction.finish()
    return true
  }

  private static func purchasePresenter() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let window = scenes.filter { $0.activationState == .foregroundActive }
      .flatMap { $0.windows }.first { $0.isKeyWindow }
    var controller = window?.rootViewController
    while let presented = controller?.presentedViewController {
      controller = presented
    }
    return controller
  }
}

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var premiumChannel: FlutterMethodChannel?
  private var automaticStatusChannel: FlutterMethodChannel?
  private var automaticStatusMonitor: MatzavAutomaticStatusMonitor?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let purchases = FlutterMethodChannel(
      name: "com.mikron30.matzav/premium",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    premiumChannel = purchases
    purchases.setMethodCallHandler { call, result in
      guard #available(iOS 15.0, *) else {
        switch call.method {
        case "product": result(["available": false])
        case "currentEntitlement", "restore": result(false)
        case "purchase": result("unavailable")
        default: result(FlutterMethodNotImplemented)
        }
        return
      }
      Task { @MainActor in
        await MatzavPremiumStore.handle(call, result: result)
      }
    }

    let channel = FlutterMethodChannel(
      name: "com.mikron30.matzav/automatic_status",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    automaticStatusChannel = channel

    let monitor = MatzavAutomaticStatusMonitor(channel: channel)
    automaticStatusMonitor = monitor

    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(
          FlutterError(
            code: "IOS_MONITOR_UNAVAILABLE",
            message: "Automatic status monitor is unavailable.",
            details: nil
          )
        )
        return
      }

      switch call.method {
      case "startMonitoring":
        let args = call.arguments as? [String: Any]
        let callsEnabled = args?["callsEnabled"] as? Bool ?? true
        let sleepEnabled = args?["sleepEnabled"] as? Bool ?? true
        self.automaticStatusMonitor?.start(
          callsEnabled: callsEnabled,
          sleepEnabled: sleepEnabled
        )
        result(nil)

      case "stopMonitoring":
        self.automaticStatusMonitor?.stop()
        result(nil)

      case "getCurrentOverride":
        result(self.automaticStatusMonitor?.currentOverride() ?? "none")

      case "getCallDiagnostics":
        result(self.automaticStatusMonitor?.diagnostics() ?? [
          "platform": "ios",
          "callsEnabled": false,
          "sleepEnabled": false,
          "derivedSleepActive": false,
          "currentOverride": "none",
        ])

      case "setDerivedSleepActive":
        let args = call.arguments as? [String: Any]
        let active = args?["active"] as? Bool ?? false
        self.automaticStatusMonitor?.setDerivedSleepActive(active)
        result(self.automaticStatusMonitor?.currentOverride() ?? "none")

      // Driving is handled by the Flutter/Core Location automation on iOS.
      case "isDrivingActive":
        result(false)

      case "drivingReturnActivity":
        result(nil)

      case "forceDrivingInactive":
        result(false)

      case "syncDrivingStatus":
        result(nil)

      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
