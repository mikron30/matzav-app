import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matzav_app/screens/settings_screen.dart';
import 'package:package_info_plus/package_info_plus.dart';

void main() {
  testWidgets('shows the installed version and build in RTL settings', (
    tester,
  ) async {
    PackageInfo.setMockInitialValues(
      appName: 'Matzav',
      packageName: 'com.mikron30.matzav',
      version: '7.3.1',
      buildNumber: '1234',
      buildSignature: '',
    );

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Directionality(
            textDirection: TextDirection.rtl,
            child: InstalledAppVersionTile(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('גרסת האפליקציה'), findsOneWidget);
    final version = tester.widget<SelectableText>(
      find.byType(SelectableText),
    );
    expect(version.data, '7.3.1+1234');
    expect(version.textDirection, TextDirection.ltr);
  });
}
