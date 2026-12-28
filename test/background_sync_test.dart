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
      PendingSync.remove('2_2026-12-31'),
    ]);
    expect(await stored(), {'1_2026-12-31': 100, '3_2026-12-31': 300});
  });

  // ─── Removing readings that were already sent (2.6.2) ─────────────────────

  const key = '1_2026-12-31';

  /// A small stand-in for the server: keeps readings by key and handles removals like it does.
  MockClient server(Map<String, dynamic> db, {List<Map>? bodies, Map<String, dynamic>? keep}) => MockClient((req) async {
        final body = json.decode(req.body) as Map;
        bodies?.add(body);
        final results = <Map>[];
        for (final r in (body['removed'] as List?) ?? []) {
          final k = '${r['consumer_id']}_${r['reading_date']}';
          final base = {'action': 'remove', 'consumer_id': r['consumer_id'], 'reading_date': r['reading_date']};
          if (keep != null) {
            results.add({...base, ...keep});
          } else {
            db.remove(k);
            results.add({...base, 'status': 'removed'});
          }
        }
        for (final r in body['readings'] as List) {
          db['${r['consumer_id']}_${r['reading_date']}'] = r['meter_reading'];
          results.add({'consumer_id': r['consumer_id'], 'reading_date': r['reading_date'], 'status': 'saved'});
        }
        return http.Response(json.encode({'status': 'ok', 'saved': (body['readings'] as List).length, 'results': results}), 200);
      });

  test('a sent reading stays on the phone as sent, and removing it deletes it on the server', () async {
    start({key: 100});
    final db = <String, dynamic>{};
    final bodies = <Map>[];
    await PendingSync.sync(client: server(db, bodies: bodies));
    expect(db, {key: 100});
    var s = await PendingSync.load();
    expect(s[key], 100);
    expect(s.waiting, 0);
    expect(bodies.single.containsKey('removed'), isFalse);

    s = await PendingSync.remove(key);
    expect(s[key], isNull);
    expect(s.waiting, 1);

    // Offline first: the removal waits.
    await PendingSync.sync(client: MockClient((_) async => throw http.ClientException('no route')));
    expect((await PendingSync.load()).removals, {key});

    final out = await PendingSync.sync(client: server(db, bodies: bodies));
    expect(out.removed, 1);
    expect(bodies.last['removed'], [{'consumer_id': 1, 'reading_date': '2026-12-31', 'was': [100]}]);
    expect(db, isEmpty);
    s = await PendingSync.load();
    expect(s.waiting, 0);
    expect(s[key], isNull);
  });

  test('a reading removed before it was sent sends nothing', () async {
    start({});
    await PendingSync.put(key, 100);
    expect((await PendingSync.remove(key)).waiting, 0);
    expect((await PendingSync.sync(client: server({}))).result, SyncResult.nothing);
  });

  test('an upload without an answer may have arrived, so removing it still asks the server', () async {
    start({key: 100});
    await PendingSync.sync(client: MockClient((_) async => throw http.ClientException('connection lost')));
    expect((await PendingSync.remove(key)).removals, {key});
  });

  test('removed, then read again before syncing: only the new reading is sent', () async {
    start({key: 100});
    final db = <String, dynamic>{};
    final bodies = <Map>[];
    await PendingSync.sync(client: server(db));
    await PendingSync.remove(key);
    await PendingSync.put(key, 105);
    await PendingSync.sync(client: server(db, bodies: bodies));
    expect(bodies.single.containsKey('removed'), isFalse);
    expect(db, {key: 105});

    // Every value sent goes with a later removal.
    await PendingSync.remove(key);
    await PendingSync.sync(client: server(db, bodies: bodies));
    expect(bodies.last['removed'][0]['was'], [100, 105]);
    expect(db, isEmpty);
  });

  test('removed while its upload is under way: deleted at the next sync', () async {
    start({key: 100});
    late Future<ReadingStore> removal;
    await PendingSync.sync(client: ok(during: () async { removal = PendingSync.remove(key); }));
    expect((await removal).removals, {key});
    expect((await PendingSync.load())[key], isNull);
  });

  test('a removal the server refuses brings the reading back with the reason', () async {
    start({key: 100});
    await PendingSync.sync(client: server({}));
    await PendingSync.remove(key);
    final out = await PendingSync.sync(client: server({}, keep: {'status': 'kept', 'meter_reading': 110, 'message': 'Has a payment'}));
    expect(out.removed, 0);
    expect(out.kept, {key: 'Has a payment'});
    final s = await PendingSync.load();
    expect(s[key], 110);
    expect(s.waiting, 0);
  });

  test('a server that does not answer the removal is asked again', () async {
    start({key: 100});
    await PendingSync.sync(client: server({}));
    await PendingSync.remove(key);
    await PendingSync.sync(client: ok());
    expect((await PendingSync.load()).removals, {key});
  });

  test('a refused reading is not shown as sent', () async {
    start({key: 100});
    await PendingSync.sync(client: MockClient((_) async => http.Response(json.encode({'status': 'ok', 'saved': 0,
      'results': [{'consumer_id': 1, 'reading_date': '2026-12-31', 'status': 'error', 'message': 'Closed'}]}), 200)));
    final s = await PendingSync.load();
    expect(s[key], isNull);
    expect(s.waiting, 0);
  });

  test('readings the office deleted or corrected follow the downloaded list', () async {
    start({key: 100, '2_2026-12-31': 200, '3_2026-12-31': 300});
    final before = DateTime.now().subtract(const Duration(minutes: 1));
    await PendingSync.sync(client: server({}));
    final list = [
      {'id': 1, 'last_reading': 90, 'last_reading_date': '2026-11-30'},
      {'id': 2, 'last_reading': 205, 'last_reading_date': '2026-12-31'},
      {'id': 3, 'last_reading': 300, 'last_reading_date': '2026-12-31'},
    ];
    // Asked before the upload: the list may be older than the readings.
    expect((await PendingSync.reconcile(list, before)).uploaded, {key: 100, '2_2026-12-31': 200, '3_2026-12-31': 300});
    final s = await PendingSync.reconcile(list, DateTime.now().add(const Duration(seconds: 1)));
    expect(s.uploaded, {'2_2026-12-31': 205, '3_2026-12-31': 300});
  });

  group('locations', () {
    const here = {'status': 'ok', 'latitude': 9.638, 'longitude': 124.031, 'accuracy': 6.0, 'at': '2026-12-31T01:00:00.000Z', 'mocked': false};
    const there = {'status': 'ok', 'latitude': 9.7, 'longitude': 124.1, 'accuracy': 6.0, 'at': '2026-12-31T09:00:00.000Z', 'mocked': false};

    Future<Map<String, dynamic>> locations() async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      return Map<String, dynamic>.from(json.decode(prefs.getString(PendingSync.locationsKey) ?? '{}'));
    }

    test('goes up with its reading and is then forgotten', () async {
      start({});
      await PendingSync.put('1_2026-12-31', 100, location: here);
      await PendingSync.put('2_2026-12-31', 200);
      http.Request? sent;
      final out = await PendingSync.sync(client: ok(onRequest: (r) => sent = r));
      expect(out.result, SyncResult.synced);
      expect(json.decode(sent!.body)['readings'], [
        {'consumer_id': 1, 'reading_date': '2026-12-31', 'meter_reading': 100, 'location': here},
        {'consumer_id': 2, 'reading_date': '2026-12-31', 'meter_reading': 200},
      ]);
      expect(await stored(), isEmpty);
      expect(await locations(), isEmpty);
    });

    test('kept while offline', () async {
      start({});
      await PendingSync.put('1_2026-12-31', 100, location: here);
      await PendingSync.sync(client: MockClient((_) async => throw http.ClientException('no route')));
      expect(await locations(), {'1_2026-12-31': here});
    });

    test('same value saved again keeps the first; a correction or a missing one takes the new', () async {
      start({});
      await PendingSync.put('1_2026-12-31', 100, location: {'status': 'no_signal'});
      await PendingSync.put('1_2026-12-31', 100, location: here);
      expect((await locations())['1_2026-12-31'], here);
      await PendingSync.put('1_2026-12-31', 100, location: there);
      expect((await locations())['1_2026-12-31'], here);
      await PendingSync.put('1_2026-12-31', 101, location: there);
      expect((await locations())['1_2026-12-31'], there);
    });

    test('removing the reading removes it', () async {
      start({});
      await PendingSync.put('1_2026-12-31', 100, location: here);
      await PendingSync.remove('1_2026-12-31');
      expect(await locations(), isEmpty);
    });

    test('corrected during the upload: the new position waits with the new reading', () async {
      start({});
      await PendingSync.put('1_2026-12-31', 100, location: here);
      await PendingSync.sync(client: ok(during: () async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(PendingSync.prefsKey, json.encode({'1_2026-12-31': 101}));
        await prefs.setString(PendingSync.locationsKey, json.encode({'1_2026-12-31': there}));
      }));
      expect(await stored(), {'1_2026-12-31': 101});
      expect(await locations(), {'1_2026-12-31': there});
    });
  });
}
