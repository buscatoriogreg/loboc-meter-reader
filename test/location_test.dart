import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:meter_reader/location.dart';
import 'package:meter_reader/reading_screen.dart';
import 'package:meter_reader/theme.dart';

class FakeGps extends GeolocatorPlatform {
  LocationPermission permission = LocationPermission.whileInUse;
  LocationPermission answer = LocationPermission.whileInUse;
  bool enabled = true, silent = false;
  int asked = 0, opened = 0;
  final plain = <bool>[]; // forceLocationManager of each stream
  StreamController<Position> out = StreamController();

  @override
  Future<LocationPermission> checkPermission() => silent ? Completer<LocationPermission>().future : Future.value(permission);
  @override
  Future<LocationPermission> requestPermission() async { asked++; return permission = answer; }
  @override
  Future<bool> isLocationServiceEnabled() async => enabled;
  @override
  Future<bool> openLocationSettings() async { opened++; return true; }
  @override
  Future<bool> openAppSettings() async => true;
  @override
  Stream<Position> getPositionStream({LocationSettings? locationSettings}) {
    plain.add((locationSettings as AndroidSettings).forceLocationManager);
    out = StreamController();
    return out.stream;
  }

  void at(double lat, {double accuracy = 5, bool mocked = false}) => out.add(Position(
      latitude: lat, longitude: 124.03, timestamp: DateTime(2026), accuracy: accuracy, altitude: 0, altitudeAccuracy: 0,
      heading: 0, headingAccuracy: 0, speed: 0, speedAccuracy: 0, isMocked: mocked));
}

void main() {
  late FakeGps gps;
  late DateTime clock;
  LocationTracker tracker({int waitMs = 0}) =>
      LocationTracker(platform: gps, wait: Duration(milliseconds: waitMs), now: () => clock);
  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 5));

  setUp(() {
    gps = FakeGps();
    clock = DateTime.utc(2026, 12, 29, 1);
  });

  test('gives the position with its accuracy, time and fake-GPS mark', () async {
    final t = tracker();
    await t.start();
    gps.at(9.638, accuracy: 6.5, mocked: true);
    await settle();
    expect(t.state, GpsState.ready);
    expect(await t.capture(), {'status': 'ok', 'latitude': 9.638, 'longitude': 124.03, 'accuracy': 6.5,
      'at': '2026-12-29T01:00:00.000Z', 'mocked': true});
    t.dispose();
  });

  test('an old position is not used: the reader may have walked on', () async {
    final t = tracker();
    await t.start();
    gps.at(9.638);
    await settle();
    clock = clock.add(const Duration(seconds: 21));
    expect((await t.capture())['status'], 'no_signal');
    t.dispose();
  });

  test('waits for a position, and takes a rough one when no better comes', () async {
    final t = LocationTracker(platform: gps, wait: const Duration(milliseconds: 600));
    await t.start();
    final saved = t.capture();
    gps.at(9.638, accuracy: 80);
    expect((await saved)['accuracy'], 80);
    t.dispose();
  });

  test('switched off or not allowed: says so at once, without waiting', () async {
    gps.enabled = false;
    var t = tracker(waitMs: 60000);
    await t.start();
    expect((await t.capture())['status'], 'off');
    await t.openSettings();
    expect(gps.opened, 1);
    gps.enabled = true; // switched on in Settings, back in the app
    await t.start(ask: false);
    expect(t.state, GpsState.searching);
    t.dispose();

    gps = FakeGps()..permission = LocationPermission.denied..answer = LocationPermission.denied;
    t = tracker(waitMs: 60000);
    await t.start();
    expect(gps.asked, 1);
    expect((await t.capture())['status'], 'denied');
    await t.start(ask: false); // coming back to the app doesn't ask again
    expect(gps.asked, 1);
    await t.openSettings();
    expect(gps.asked, 2);
    t.dispose();
  });

  test('Google location declined: goes on with the phone\'s own, asked once', () async {
    final t = tracker();
    await t.start();
    gps.out.addError(const LocationServiceDisabledException());
    await settle();
    expect(gps.plain, [false, true]);
    gps.at(9.638);
    await settle();
    expect((await t.capture())['status'], 'ok');
    gps.enabled = false;
    gps.out.addError(const LocationServiceDisabledException());
    await settle();
    expect(t.state, GpsState.off);
    expect(gps.plain.length, 2);
    t.dispose();
  });

  group('reading screen', () {
    Future<List<(int?, Map<String, dynamic>?)>> open(WidgetTester tester, LocationTracker t) async {
      final saves = <(int?, Map<String, dynamic>?)>[];
      await tester.pumpWidget(MaterialApp(
        theme: appTheme(dark: false),
        home: ReadingScreen(
          consumers: const [
            {'id': 1, 'name': 'ABAYA', 'account_code': 'A-1', 'last_reading': 100, 'last_reading_date': '2026-11-30'},
            {'id': 2, 'name': 'BATO', 'account_code': 'A-2', 'last_reading': 50, 'last_reading_date': '2026-11-30'},
          ],
          initialIndex: 0, readingDate: '2026-12-29', barangayName: 'Jimilian', rates: const [],
          savedReading: (_) => null, isSent: (_) => false,
          onSave: (c, reading, location) async => saves.add((reading, location)),
          onPrint: (_, _) async {}, onPrintBill: (_) async {}, tracker: t,
        ),
      ));
      await tester.pump();
      return saves;
    }

    testWidgets('saves the reading with the position', (tester) async {
      final saves = await open(tester, tracker());
      gps.at(9.638, accuracy: 4.2);
      await tester.pumpAndSettle();
      expect(find.textContaining('±5 m'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '110');
      await tester.pump();
      await tester.tap(find.text('Save & Next'));
      await tester.pumpAndSettle();
      expect(saves.single.$1, 110);
      expect(saves.single.$2!['latitude'], 9.638);
      expect(find.text('BATO'), findsOneWidget);
    });

    testWidgets('waiting for a position: shows Saving, then saves without one', (tester) async {
      final t = LocationTracker(platform: gps, wait: const Duration(seconds: 6), now: () => clock);
      final saves = await open(tester, t);
      await tester.enterText(find.byType(TextField), '110');
      await tester.pump();
      await tester.tap(find.text('Save & Next'));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Saving…'), findsOneWidget);
      expect(saves, isEmpty);
      clock = clock.add(const Duration(seconds: 7));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(saves.single.$2!['status'], 'no_signal');
      expect(find.text('BATO'), findsOneWidget);
    });

    testWidgets('location off: the reading is not saved until it is on', (tester) async {
      gps.enabled = false;
      final saves = await open(tester, tracker());
      await tester.pumpAndSettle();
      expect(find.textContaining('Location is off'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '110');
      await tester.pump();
      await tester.tap(find.text('Save & Next'));
      await tester.pumpAndSettle();
      expect(find.text('Turn on location'), findsOneWidget);
      expect(saves, isEmpty);
      await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Turn on')));
      await tester.pumpAndSettle();
      expect(gps.opened, 1);
      expect(find.text('110'), findsOneWidget); // still typed
      expect(find.text('ABAYA'), findsOneWidget);

      gps.enabled = true;
      await tester.tap(find.text('Save & Next'));
      await tester.pumpAndSettle();
      expect(saves.single.$1, 110);
    });

    testWidgets('switched off while the screen is open: not saved', (tester) async {
      final saves = await open(tester, tracker());
      gps.at(9.638);
      await tester.pumpAndSettle();
      gps.enabled = false;
      await tester.enterText(find.byType(TextField), '110');
      await tester.pump();
      await tester.tap(find.text('Save & Next'));
      await tester.pumpAndSettle();
      expect(find.text('Turn on location'), findsOneWidget);
      expect(saves, isEmpty);
    });

    testWidgets('not allowed: not saved, by Save & Print either', (tester) async {
      gps..permission = LocationPermission.denied..answer = LocationPermission.denied;
      final saves = await open(tester, tracker());
      await tester.enterText(find.byType(TextField), '110');
      await tester.pump();
      await tester.tap(find.text('Save & Print'));
      await tester.pumpAndSettle();
      expect(find.text('Allow location'), findsOneWidget);
      expect(saves, isEmpty);
    });
  });

  testWidgets('the phone never answers: the reading is still saved after a few seconds', (tester) async {
    gps.silent = true;
    final t = LocationTracker(platform: gps, wait: Duration.zero, now: () => clock);
    Map<String, dynamic>? got;
    t.start().then((_) => t.capture()).then((l) => got = l);
    await tester.pump(const Duration(seconds: 2));
    expect(got, isNull);
    await tester.pump(const Duration(seconds: 2));
    expect(got!['status'], 'no_signal');
    t.dispose();
  });

  test('location on but its service keeps failing: no signal, so the reader is not stopped', () async {
    final t = tracker();
    await t.start();
    for (var i = 0; i < 2; i++) {
      gps.out.addError(const LocationServiceDisabledException());
      await settle();
    }
    expect((await t.capture())['status'], 'no_signal');
    t.dispose();
  });
}
