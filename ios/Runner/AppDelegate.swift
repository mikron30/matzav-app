import CallKit
import Flutter
import StoreKit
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

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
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
