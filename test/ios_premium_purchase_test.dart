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
  late bool knownEntitlement;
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
    knownEntitlement = false;
    restoreEntitlement = false;
    productAvailable = true;
    purchase = () => 'cancelled';
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'knownEntitlement':
          return knownEntitlement;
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

  test(
    'existing ownership cannot grant Premium through Buy; Restore can',
    () async {
      purchase = () => 'owned';
      restoreEntitlement = true;
      final service = iosService();
      addTearDown(service.dispose);
      await service.initialize();
      expect(calls, ['knownEntitlement', 'product']);
      expect(service.isPremium, isFalse);
      expect(await service.buyPremium(), isFalse);
      expect(service.isPremium, isFalse);
      expect(service.errorMessage, contains('שחזור'));
      await service.restorePurchases();
      expect(service.isPremium, isTrue);
    },
  );

  for (final outcome in ['cancelled', 'pending', 'unverified', 'unavailable']) {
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

  test(
    'a previously confirmed and reverified purchase survives launch',
    () async {
      knownEntitlement = true;
      final service = iosService();
      addTearDown(service.dispose);
      await service.initialize();
      expect(service.isPremium, isTrue);
      expect(calls, ['knownEntitlement', 'product']);
    },
  );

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
