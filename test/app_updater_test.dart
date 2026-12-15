import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meter_reader/app_updater.dart';
import 'package:meter_reader/main.dart' show appBuildNumber, appHeaders;

void main() {
  Map<String, String>? sentHeaders;

  Future<void> runCheck(WidgetTester t, Map<String, dynamic> body, {bool offerOptional = false, bool manual = false}) async {
    await t.pumpWidget(MaterialApp(
      navigatorKey: AppUpdater.navigatorKey,
      scaffoldMessengerKey: AppUpdater.messengerKey,
      home: const Scaffold(body: Text('home')),
    ));
    final mock = MockClient((req) async {
      sentHeaders = req.headers;
      return http.Response(json.encode(body), 200);
    });
    await t.runAsync(() => http.runWithClient(
        () => AppUpdater.check(offerOptional: offerOptional, manual: manual), () => mock));
    await t.pumpAndSettle();
  }

  // A required dialog only closes in code; close it so the next test starts clean.
  Future<void> closeDialog(WidgetTester t) async {
    AppUpdater.navigatorKey.currentState!.pop();
    await t.pumpAndSettle();
  }

  Map<String, dynamic> version({required int latest, int min = 0}) => {
        'version': '9.9.9', 'build_number': latest, 'min_build': min,
        'download_url': 'https://example.test/app.apk', 'release_notes': 'Notes',
      };

  testWidgets('sends the build number', (t) async {
    await runCheck(t, version(latest: appBuildNumber));
    expect(sentHeaders?['X-App-Build'], '$appBuildNumber');
    expect(appHeaders['X-App-Build'], '$appBuildNumber');
  });

  testWidgets('optional update: offered at startup only, and can be dismissed', (t) async {
    await runCheck(t, version(latest: appBuildNumber + 1));
    expect(find.byType(UpdateDialog), findsNothing); // background check: optional stays quiet

    await runCheck(t, version(latest: appBuildNumber + 1), offerOptional: true);
    expect(find.text('Update Available'), findsOneWidget);
    await t.tap(find.text('Later'));
    await t.pumpAndSettle();
    expect(find.byType(UpdateDialog), findsNothing);
  });

  testWidgets('required update: no Later, back button does not close it', (t) async {
    await runCheck(t, version(latest: appBuildNumber + 1, min: appBuildNumber + 1));
    expect(find.text('Update Required'), findsOneWidget);
    expect(find.text('Later'), findsNothing);
    expect(find.text('Update Now'), findsOneWidget);

    await t.binding.handlePopRoute(); // Android back
    await t.pumpAndSettle();
    expect(find.byType(UpdateDialog), findsOneWidget);
    await closeDialog(t);
  });

  testWidgets('string build numbers from the server still work', (t) async {
    await runCheck(t, {...version(latest: 0), 'build_number': '${appBuildNumber + 1}', 'min_build': '${appBuildNumber + 1}'});
    expect(find.text('Update Required'), findsOneWidget);
    await closeDialog(t);
  });

  testWidgets('up to date: manual check says so', (t) async {
    await runCheck(t, version(latest: appBuildNumber, min: appBuildNumber), manual: true);
    expect(find.byType(UpdateDialog), findsNothing);
    expect(find.text('You are on the latest version'), findsOneWidget);
  });
}
