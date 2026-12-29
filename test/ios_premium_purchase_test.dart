import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matzav_app/screens/premium_screen.dart';
import 'package:matzav_app/services/premium_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.mikron30.matzav/premium');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<String> calls;
  late bool currentEntitlement;
  late bool restoreEntitlement;
  late bool productAvailable;
  late FutureOr<String> Function() purchase;

  PremiumService iosService({Duration wait = const Duration(seconds: 30)}) {
    final previous = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      return PremiumService(iosPurchaseWait: wait);
    } finally {
      debugDefaultTargetPlatformOverride = previous;
    }
  }

  setUp(() {
    calls = <String>[];
    currentEntitlement = false;
    restoreEntitlement = false;
    productAvailable = true;
    purchase = () => 'cancelled';
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'currentEntitlement':
          return currentEntitlement;
        case 'product':
          return <String, Object?>{
            'available': true,
            if (productAvailable) 'price': '₪9.90',
          };
        case 'purchase':
          return await purchase();
        case 'restore':
          return restoreEntitlement;
        default:
          throw MissingPluginException(call.method);
      }
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('existing ownership is verified without a purchase or restore request',
      () async {
    currentEntitlement = true;
    final service = iosService();
    addTearDown(service.dispose);
    await service.initialize();
    expect(calls, ['currentEntitlement']);
    expect(service.isPremium, isTrue);
    expect(await service.buyPremium(), isFalse);
    expect(service.errorMessage, isNull);
    expect(calls, isNot(contains('purchase')));
    expect(calls, isNot(contains('restore')));
  });

  test('a verified previous purchase from Buy restores access, not an error',
      () async {
    purchase = () => 'restored';
    final service = iosService();
    addTearDown(service.dispose);
    await service.initialize();
    expect(service.isPremium, isFalse);
    expect(await service.buyPremium(), isTrue);
    expect(service.isPremium, isTrue);
    expect(service.errorMessage, isNull);
    expect(calls, ['currentEntitlement', 'product', 'purchase']);
  });

  test('reopening the paywall rechecks store ownership', () async {
    final service = iosService();
    addTearDown(service.dispose);
    await service.initialize();
    expect(service.isPremium, isFalse);
    currentEntitlement = true;
    await service.preparePaywall();
    expect(service.isPremium, isTrue);
    currentEntitlement = false;
    await service.preparePaywall();
    expect(service.isPremium, isFalse);
    expect(service.productAvailable, isTrue);
  });

  test('explicit restore verifies ownership and declines absent entitlement',
      () async {
    final service = iosService();
    addTearDown(service.dispose);
    await service.initialize();
    await service.restorePurchases();
    expect(service.isPremium, isFalse);
    expect(service.errorMessage, contains('לא נמצאה'));
    restoreEntitlement = true;
    await service.restorePurchases();
    expect(service.isPremium, isTrue);
    expect(service.errorMessage, isNull);
  });

  test('restore StoreKit error is readable and never activates Premium', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'currentEntitlement') return false;
      if (call.method == 'product') {
        return <String, Object?>{'available': true, 'price': '₪9.90'};
      }
      if (call.method == 'restore') {
        throw PlatformException(
          code: 'STOREKIT_OPERATION_FAILED',
          message: 'Unable to Complete Request',
        );
      }
      return 'cancelled';
    });
    final service = iosService();
    addTearDown(service.dispose);
    await service.initialize();
    await service.restorePurchases();
    expect(service.isPremium, isFalse);
    expect(service.errorMessage, contains('נסה שוב'));
    expect(service.errorMessage, isNot(contains('PlatformException')));
    expect(service.isRestoring, isFalse);
  });

  test('already verified Premium stays active on successful Restore', () async {
    currentEntitlement = true;
    restoreEntitlement = true;
    final service = iosService();
    addTearDown(service.dispose);
    await service.initialize();
    await service.restorePurchases();
    expect(calls, ['currentEntitlement', 'restore']);
    expect(service.isPremium, isTrue);
    expect(service.errorMessage, isNull);
  });

  test('entitlement lookup failure does not unlock Premium or block Buy',
      () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'currentEntitlement') {
        throw PlatformException(code: 'STOREKIT_OPERATION_FAILED');
      }
      if (call.method == 'product') {
        return <String, Object?>{'available': true, 'price': '₪9.90'};
      }
      return 'cancelled';
    });
    final service = iosService();
    addTearDown(service.dispose);
    await service.initialize();
    expect(service.isPremium, isFalse);
    expect(service.productAvailable, isTrue);
    expect(await service.buyPremium(), isFalse);
    expect(service.isPremium, isFalse);
  });

  for (final outcome in ['cancelled', 'pending', 'unverified', 'unavailable', 'owned']) {
    test('$outcome does not grant Premium or leave purchase busy', () async {
      purchase = () => outcome;
      final service = iosService();
      addTearDown(service.dispose);
      await service.initialize();
      expect(await service.buyPremium(), isFalse);
      expect(service.isPremium, isFalse);
      expect(service.isPending, isFalse);
    });
  }

  test('stalled StoreKit does not leave a spinner or allow duplicate Buy',
      () async {
    final response = Completer<String>();
    purchase = () => response.future;
    final service = iosService(wait: Duration.zero);
    addTearDown(service.dispose);
    await service.initialize();
    expect(await service.buyPremium(), isFalse);
    expect(service.isPending, isFalse);
    expect(service.storeActionInFlight, isTrue);
    expect(service.isPremium, isFalse);
    expect(service.errorMessage, contains('מתעכבת'));
    expect(await service.buyPremium(), isFalse);
    await service.restorePurchases();
    expect(calls.where((name) => name == 'purchase'), hasLength(1));
    expect(calls, isNot(contains('restore')));
    response.complete('purchased');
    await Future<void>.delayed(Duration.zero);
    expect(service.isPremium, isTrue);
    expect(service.storeActionInFlight, isFalse);
    expect(service.errorMessage, isNull);
  });

  test('missing product never starts Buy', () async {
    productAvailable = false;
    final service = iosService();
    addTearDown(service.dispose);
    await service.initialize();
    expect(service.productAvailable, isFalse);
    expect(await service.buyPremium(), isFalse);
    expect(calls, isNot(contains('purchase')));
    expect(service.isPremium, isFalse);
  });

  testWidgets('already owned paywall shows active Premium without Buy or error', (
    tester,
  ) async {
    currentEntitlement = true;
    final service = iosService();
    addTearDown(service.dispose);
    await tester.pumpWidget(
      MaterialApp(home: PremiumScreen(premiumService: service)),
    );
    await tester.pumpAndSettle();
    expect(find.text('הפרימיום שלך פעיל'), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
    expect(find.text('לא ניתן להשלים את הפעולה'), findsNothing);
    expect(calls, ['currentEntitlement']);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  testWidgets('tapping Buy waits for StoreKit before showing Premium', (
    tester,
  ) async {
    final response = Completer<String>();
    purchase = () => response.future;
    final service = iosService();
    addTearDown(service.dispose);
    await tester.pumpWidget(
      MaterialApp(home: PremiumScreen(premiumService: service)),
    );
    await tester.pumpAndSettle();
    final buy = find.widgetWithText(FilledButton, 'רכישת פרימיום – ₪9.90');
    await tester.ensureVisible(buy);
    await tester.tap(buy);
    await tester.pump();
    expect(calls.where((name) => name == 'purchase'), hasLength(1));
    expect(service.isPending, isTrue);
    expect(service.isPremium, isFalse);
    response.complete('purchased');
    await tester.pumpAndSettle();
    expect(service.isPremium, isTrue);
    expect(find.text('הפרימיום שלך פעיל'), findsOneWidget);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));
}
