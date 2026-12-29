import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:in_app_purchase/in_app_purchase.dart';

/// The entitlement is deliberately unknown until the store reports its status.
/// Callers must only unlock premium behavior for [EntitlementStatus.premium].
enum EntitlementStatus { unknown, free, premium }

/// Owns the store connection and the Premium entitlement.
class PremiumService extends ChangeNotifier {
  PremiumService({
    InAppPurchase? inAppPurchase,
    Duration iosPurchaseWait = const Duration(seconds: 30),
  })
    : _iosPurchaseWait = iosPurchaseWait,
      _usesStoreKit = !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS {
    if (!_usesStoreKit) {
      _inAppPurchase = inAppPurchase ?? InAppPurchase.instance;
      _purchaseSubscription = _inAppPurchase.purchaseStream.listen(
        _handlePurchaseUpdates,
        onError: _handlePurchaseStreamError,
      );
    }
  }

  static const _storeKit = MethodChannel('com.mikron30.matzav/premium');
  static const String productId = 'matzav_premium';

  static final PremiumService instance = PremiumService();

  final bool _usesStoreKit;
  late final InAppPurchase _inAppPurchase;
  StreamSubscription<List<PurchaseDetails>>? _purchaseSubscription;
  String? _iosPrice;
  final Duration _iosPurchaseWait;
  bool _iosPurchaseInFlight = false;

  EntitlementStatus _entitlementStatus = EntitlementStatus.unknown;
  ProductDetails? _productDetails;
  bool _storeAvailable = false;
  bool _isLoading = false;
  bool _isPurchasePending = false;
  bool _isRestoring = false;
  bool _isInitialized = false;
  bool _isDisposed = false;
  bool _automaticRestoreAttempted = false;
  bool _awaitingRestoreResult = false;
  bool _explicitPurchaseRequested = false;
  String? _errorMessage;
  String? _applicationUserName;
  Future<void>? _initialization;

  EntitlementStatus get status => _entitlementStatus;
  EntitlementStatus get entitlementStatus => _entitlementStatus;
  bool get isPremium => _entitlementStatus == EntitlementStatus.premium;
  bool get storeAvailable => _storeAvailable;
  bool get isLoading => _isLoading;
  bool get isPending => _isPurchasePending;
  bool get isRestoring => _isRestoring;
  bool get storeActionInFlight => _iosPurchaseInFlight;
  bool get isInitialized => _isInitialized;
  bool get productAvailable =>
      _usesStoreKit ? _iosPrice != null : _productDetails != null;
  String? get price => _usesStoreKit ? _iosPrice : _productDetails?.price;
  String? get errorMessage => _errorMessage;

  /// Returns an opaque, stable value suitable for PurchaseParam's
  /// applicationUserName. A raw Firebase UID must never be sent to the store.
  static String hashUid(String uid) {
    final normalizedUid = uid.trim();
    if (normalizedUid.isEmpty) {
      throw ArgumentError.value(uid, 'uid', 'UID must not be empty.');
    }
    return sha256.convert(utf8.encode(normalizedUid)).toString();
  }

  /// Loads the store entitlement and product information.
  ///
  /// Supply either a raw [uid], which is SHA-256 hashed here, or an already
  /// opaque [hashedUid]. Supplying neither is supported for restore flows that
  /// previously made a purchase without applicationUserName.
  Future<void> initialize({String? uid, String? hashedUid}) {
    _configureApplicationUserName(uid: uid, hashedUid: hashedUid);
    return _initialization ??= _initialize();
  }

  Future<void> _initialize() async {
    await refreshStore();
    // Keep ads disabled while an Android restore result is still on its way.
    // If the store cannot perform that check, use the free entitlement so the
    // rest of the app remains usable offline.
    if (_entitlementStatus == EntitlementStatus.unknown &&
        !_awaitingRestoreResult) {
      _setFreeEntitlement();
    }
    _isInitialized = true;
    _notifyListeners();
  }

  /// Refresh an already initialized iOS paywall, including purchases made
  /// outside the app or changes to the App Store account since launch.
  Future<void> preparePaywall({String? uid, String? hashedUid}) {
    _configureApplicationUserName(uid: uid, hashedUid: hashedUid);
    if (_usesStoreKit && _isInitialized) return refreshStore();
    return initialize(uid: uid, hashedUid: hashedUid);
  }

  /// Rechecks store availability and loads the localized product and price.
  Future<void> refreshStore() async {
    if (_usesStoreKit &&
        (_isLoading ||
            _iosPurchaseInFlight ||
            _isPurchasePending ||
            _isRestoring)) {
      return;
    }
    _isLoading = true;
    _errorMessage = null;
    _notifyListeners();

    try {
      if (_usesStoreKit) {
        _iosPrice = null;
        _storeAvailable = false;
        // Check verified current ownership before presenting the Buy button.
        // In particular, reinstalling the app does not remove a non-consumable.
        // A failed lookup must not grant Premium or prevent a later explicit Buy.
        try {
          final entitled = await _storeKit
              .invokeMethod<bool>('currentEntitlement')
              .timeout(const Duration(seconds: 10));
          if (entitled == true) {
            _grantPremium();
            // A verified owner needs neither a product price nor a Buy button.
            return;
          } else {
            _setFreeEntitlement();
          }
        } catch (_) {
          _setFreeEntitlement();
        }
        final product = await _storeKit.invokeMapMethod<String, Object?>(
          'product',
        );
        _storeAvailable = product?['available'] == true;
        _iosPrice = product?['price'] as String?;
        if (_iosPrice == null && !isPremium) {
          _errorMessage = 'מוצר הפרימיום אינו זמין כרגע בחנות.';
        }
        return;
      }
      _storeAvailable = await _inAppPurchase.isAvailable();
      if (!_storeAvailable) {
        _productDetails = null;
        return;
      }

      final response = await _inAppPurchase.queryProductDetails(<String>{
        productId,
      });
      if (response.error != null) {
        _errorMessage = response.error!.message;
      }

      _productDetails = null;
      for (final product in response.productDetails) {
        if (product.id == productId) {
          _productDetails = product;
          break;
        }
      }

      if (_productDetails == null && _errorMessage == null) {
        _errorMessage = response.notFoundIDs.contains(productId)
            ? 'מוצר הפרימיום עדיין אינו זמין בחנות.'
            : 'לא ניתן לטעון את מוצר הפרימיום.';
      }
    } catch (error) {
      _storeAvailable = false;
      _productDetails = null;
      if (!_usesStoreKit || !isPremium) {
        _errorMessage = 'לא ניתן להתחבר לחנות: $error';
      }
    } finally {
      _isLoading = false;
      _notifyListeners();
    }

    if (_storeAvailable &&
        _productDetails != null &&
        defaultTargetPlatform == TargetPlatform.android &&
        !_automaticRestoreAttempted) {
      _automaticRestoreAttempted = true;
      await restorePurchases();
    }
  }

  /// Starts the permanent, non-consumable premium purchase.
  ///
  /// [uid] is hashed before it reaches the store. [hashedUid] is accepted for
  /// callers that already hold an opaque SHA-256 user identifier.
  Future<bool> buyPremium({String? uid, String? hashedUid}) async {
    _configureApplicationUserName(uid: uid, hashedUid: hashedUid);

    if (isPremium || _isPurchasePending || _isRestoring) return false;
    if (_usesStoreKit) {
      if (_isLoading) return false;
      return _buyWithStoreKit();
    }
    final product = _productDetails;
    if (!_storeAvailable || product == null) {
      _errorMessage = 'מוצר הפרימיום אינו זמין כרגע.';
      _notifyListeners();
      return false;
    }

    _errorMessage = null;
    _isPurchasePending = true;
    _explicitPurchaseRequested = true;
    _notifyListeners();

    try {
      final accepted = await _inAppPurchase.buyNonConsumable(
        purchaseParam: PurchaseParam(
          productDetails: product,
          applicationUserName: _applicationUserName,
        ),
      );
      if (!accepted) {
        _isPurchasePending = false;
        _explicitPurchaseRequested = false;
        _errorMessage = 'החנות לא הצליחה להתחיל את הרכישה.';
        _notifyListeners();
      }
      return accepted;
    } catch (error) {
      _isPurchasePending = false;
      _explicitPurchaseRequested = false;
      _errorMessage = 'לא ניתן להתחיל את הרכישה: $error';
      _notifyListeners();
      return false;
    }
  }

  Future<bool> _buyWithStoreKit() async {
    if (!_storeAvailable || _iosPrice == null) {
      _errorMessage = 'מוצר הפרימיום אינו זמין כרגע.';
      _notifyListeners();
      return false;
    }
    if (_iosPurchaseInFlight) return false;
    _errorMessage = null;
    _iosPurchaseInFlight = true;
    _isPurchasePending = true;
    _notifyListeners();

    // A Dart timeout does not cancel StoreKit. Keep the native operation
    // exclusive, and still handle a verified completion if it arrives later.
    return _completeStoreKitPurchase().timeout(
      _iosPurchaseWait,
      onTimeout: () {
        _isPurchasePending = false;
        _errorMessage =
            'החנות מתעכבת. אם לא נפתח חלון הרכישה, סגור ופתח מחדש את האפליקציה לפני ניסיון נוסף.';
        _notifyListeners();
        return false;
      },
    );
  }

  Future<bool> _completeStoreKitPurchase() async {
    try {
      final outcome = await _storeKit.invokeMethod<String>('purchase');
      _errorMessage = null;
      switch (outcome) {
        case 'purchased':
          _grantPremium();
          return true;
        case 'restored':
          // Native StoreKit has independently verified current ownership;
          // this was restored access, not a new payment.
          _grantPremium();
          return true;
        case 'pending':
          _errorMessage = 'הרכישה ממתינה לאישור. לאחר האישור בחר בשחזור רכישה.';
        case 'cancelled':
          break;
        default:
          _errorMessage = 'לא ניתן לאמת רכישה חדשה. הפרימיום לא הופעל.';
      }
      return false;
    } catch (_) {
      _errorMessage = 'לא ניתן להשלים את הרכישה בחנות Apple.';
      return false;
    } finally {
      _iosPurchaseInFlight = false;
      _isPurchasePending = false;
      _notifyListeners();
    }
  }

  /// Requests restoration of this permanent purchase from the store.
  Future<void> restorePurchases({String? uid, String? hashedUid}) async {
    _configureApplicationUserName(uid: uid, hashedUid: hashedUid);
    if (_isRestoring ||
        _isPurchasePending ||
        _iosPurchaseInFlight ||
        (_usesStoreKit && _isLoading)) {
      return;
    }

    _isRestoring = true;
    _awaitingRestoreResult = !_usesStoreKit;
    _errorMessage = null;
    _notifyListeners();
    try {
      if (_usesStoreKit) {
        if (await _storeKit.invokeMethod<bool>('restore') == true) {
          _grantPremium();
        } else {
          _setFreeEntitlement();
          _errorMessage = 'לא נמצאה רכישת פרימיום בחשבון Apple.';
        }
      } else {
        await _inAppPurchase.restorePurchases(
          applicationUserName: _applicationUserName,
        );
      }
    } catch (error) {
      _awaitingRestoreResult = false;
      if (_usesStoreKit) {
        debugPrint('StoreKit restore failed: $error');
        _errorMessage =
            'לא ניתן להתחבר לחנות Apple כדי לשחזר רכישה. נסה שוב מאוחר יותר.';
      } else {
        _errorMessage = 'לא ניתן לשחזר רכישות: $error';
      }
    } finally {
      _isRestoring = false;
      _notifyListeners();
    }
  }

  void clearError() {
    if (_errorMessage == null) return;
    _errorMessage = null;
    _notifyListeners();
  }

  Future<void> _handlePurchaseUpdates(List<PurchaseDetails> purchases) async {
    final premiumPurchases = purchases
        .where((purchase) => purchase.productID == productId)
        .toList(growable: false);

    if (premiumPurchases.isEmpty) {
      if (_awaitingRestoreResult) {
        _awaitingRestoreResult = false;
        _setFreeEntitlement();
        _notifyListeners();
      }
      return;
    }

    var hasPendingPurchase = false;

    for (final purchase in premiumPurchases) {
      switch (purchase.status) {
        case PurchaseStatus.pending:
          // A pending StoreKit transaction is never an entitlement by itself.
          // It also must not manufacture a user-initiated purchase flow.
          if (_explicitPurchaseRequested) {
            hasPendingPurchase = true;
          }
          continue;

        case PurchaseStatus.purchased:
          final verified = _verifyPurchaseForMvp(purchase);
          if (!verified) {
            _errorMessage = 'לא ניתן לאמת את רכישת הפרימיום.';
            continue;
          }

          if (purchase.pendingCompletePurchase) {
            try {
              await _inAppPurchase.completePurchase(purchase);
            } catch (error) {
              _errorMessage =
                  'הרכישה התקבלה אך לא ניתן היה להשלים אותה: $error';
              continue;
            }
          }

          _errorMessage = null;
          _grantPremium();
          _explicitPurchaseRequested = false;
          _awaitingRestoreResult = false;
          continue;

        case PurchaseStatus.restored:
          final verified = _verifyPurchaseForMvp(purchase);
          if (!verified) {
            _errorMessage = 'לא ניתן לאמת את רכישת הפרימיום.';
            continue;
          }

          if (purchase.pendingCompletePurchase) {
            try {
              await _inAppPurchase.completePurchase(purchase);
            } catch (error) {
              _errorMessage =
                  'הרכישה שוחזרה אך לא ניתן היה להשלים אותה: $error';
              continue;
            }
          }

          _errorMessage = null;
          _grantPremium();
          _awaitingRestoreResult = false;
          continue;

        case PurchaseStatus.error:
          _explicitPurchaseRequested = false;
          _awaitingRestoreResult = false;
          _errorMessage =
              purchase.error?.message ?? 'אירעה שגיאה במהלך הרכישה.';
          continue;

        case PurchaseStatus.canceled:
          _explicitPurchaseRequested = false;
          _errorMessage = null;
          continue;
      }
    }

    _isPurchasePending = hasPendingPurchase;
    _notifyListeners();
  }

  /// MVP-only sanity check of a store-reported transaction.
  ///
  /// Production must send serverVerificationData to a trusted backend and
  /// verify it with Google Play/App Store before granting the entitlement.
  /// A client-side check alone can be bypassed.
  bool _verifyPurchaseForMvp(PurchaseDetails purchase) {
    return purchase.productID == productId &&
        purchase.verificationData.serverVerificationData.isNotEmpty;
  }

  void _grantPremium() {
    _entitlementStatus = EntitlementStatus.premium;
  }

  void _setFreeEntitlement() {
    _entitlementStatus = EntitlementStatus.free;
  }

  void _configureApplicationUserName({String? uid, String? hashedUid}) {
    final hasUid = uid != null && uid.trim().isNotEmpty;
    final hasHashedUid = hashedUid != null && hashedUid.trim().isNotEmpty;
    if (hasUid && hasHashedUid) {
      throw ArgumentError('Supply uid or hashedUid, not both.');
    }
    if (hasUid) {
      _applicationUserName = hashUid(uid);
    } else if (hasHashedUid) {
      _applicationUserName = hashedUid.trim();
    }
  }

  void _handlePurchaseStreamError(Object error, StackTrace stackTrace) {
    _isPurchasePending = false;
    _explicitPurchaseRequested = false;
    _awaitingRestoreResult = false;
    _errorMessage = 'לא ניתן לקבל עדכון רכישה מהחנות: $error';
    _notifyListeners();
  }

  void _notifyListeners() {
    if (!_isDisposed) notifyListeners();
  }

  @override
  void dispose() {
    _isDisposed = true;
    unawaited(_purchaseSubscription?.cancel());
    super.dispose();
  }
}
