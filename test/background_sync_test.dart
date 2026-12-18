import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meter_reader/background_sync.dart';
import 'package:meter_reader/main.dart' show appBuildNumber;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<Map<String, dynamic>> stored() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return Map<String, dynamic>.from(json.decode(prefs.getString(PendingSync.prefsKey) ?? '{}'));
  }

  void start(Map<String, dynamic> pending, {String? token = 'tok'}) {
    SharedPreferences.setMockInitialValues({
      PendingSync.prefsKey: json.encode(pending),
      if (token != null) 'auth_token': token,
    });
  }

  MockClient ok({void Function(http.Request)? onRequest, Future<void> Function()? during}) => MockClient((req) async {
        onRequest?.call(req);
        if (during != null) await during();
        final n = (json.decode(req.body)['readings'] as List).length;
        return http.Response(json.encode({'status': 'ok', 'saved': n, 'skipped': 0}), 200);
      });

  test('uploads the saved readings and clears them', () async {
    start({'576_2026-12-31': 6285, '577_2026-12-31': '4120'});
    http.Request? sent;
    final out = await PendingSync.sync(client: ok(onRequest: (r) => sent = r));

    expect(out.result, SyncResult.synced);
    expect(out.saved, 2);
    expect(out.retry, isFalse);
    expect(await stored(), isEmpty);

    expect(sent!.url.path, endsWith('/reader/sync'));
    expect(sent!.headers['Authorization'], 'Bearer tok');
    expect(sent!.headers['X-App-Build'], '$appBuildNumber');
    final readings = json.decode(sent!.body)['readings'] as List;
    expect(readings, containsAll([
      {'consumer_id': 576, 'reading_date': '2026-12-31', 'meter_reading': 6285},
      {'consumer_id': 577, 'reading_date': '2026-12-31', 'meter_reading': '4120'},
    ]));
  });

  test('a reading saved or corrected during the upload stays pending', () async {
    start({'1_2026-12-31': 100, '2_2026-12-31': 200});
    final out = await PendingSync.sync(client: ok(during: () async {
      // The reader corrects consumer 1 and reads consumer 3 while the upload is under way.
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(PendingSync.prefsKey,
          json.encode({'1_2026-12-31': 101, '2_2026-12-31': 200, '3_2026-12-31': 300}));
    }));

    expect(out.result, SyncResult.synced);
    expect(await stored(), {'1_2026-12-31': 101, '3_2026-12-31': 300});
  });

  test('no connection: keeps everything and asks to retry', () async {
    start({'1_2026-12-31': 100});
    final out = await PendingSync.sync(client: MockClient((_) async => throw http.ClientException('no route')));
    expect(out.result, SyncResult.offline);
    expect(out.retry, isTrue);
    expect(await stored(), {'1_2026-12-31': 100});
  });

  test('server error: keeps everything and asks to retry', () async {
    start({'1_2026-12-31': 100});
    final out = await PendingSync.sync(client: MockClient((_) async => http.Response('oops', 500)));
    expect(out.result, SyncResult.failed);
    expect(out.retry, isTrue);
    expect(await stored(), {'1_2026-12-31': 100});
  });

  test('session expired or app too old: keeps everything, no retry loop', () async {
    start({'1_2026-12-31': 100});
    var out = await PendingSync.sync(client: MockClient((_) async => http.Response('{}', 401)));
    expect(out.result, SyncResult.unauthorized);
    expect(out.retry, isFalse);

    out = await PendingSync.sync(client: MockClient((_) async => http.Response('{}', 426)));
    expect(out.result, SyncResult.updateRequired);
    expect(out.retry, isFalse);
    expect(await stored(), {'1_2026-12-31': 100});
  });

  test('signed out: nothing is sent', () async {
    start({'1_2026-12-31': 100}, token: null);
    var calls = 0;
    final out = await PendingSync.sync(client: MockClient((_) async {
      calls++;
      return http.Response('{}', 200);
    }));
    expect(out.result, SyncResult.unauthorized);
    expect(calls, 0);
  });

  test('nothing waiting: nothing is sent', () async {
    start({});
    var calls = 0;
    final out = await PendingSync.sync(client: MockClient((_) async {
      calls++;
      return http.Response('{}', 200);
    }));
    expect(out.result, SyncResult.nothing);
    expect(calls, 0);
  });

  test('readings saved quickly one after another are all kept', () async {
    start({});
    await Future.wait([
      PendingSync.put('1_2026-12-31', 100),
      PendingSync.put('2_2026-12-31', 200),
      PendingSync.put('3_2026-12-31', 300),
      PendingSync.put('2_2026-12-31', null),
    ]);
    expect(await stored(), {'1_2026-12-31': 100, '3_2026-12-31': 300});
  });
}
