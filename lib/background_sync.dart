import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import 'main.dart' show apiBase, appHeaders;

/// Outcome of one upload of the saved readings.
enum SyncResult {
  /// Nothing was waiting.
  nothing,
  /// The server took them; they are no longer pending.
  synced,
  /// No connection (or it timed out): try again later.
  offline,
  /// The server answered with an error: try again later.
  failed,
  /// Signed out or the session expired: wait until the reader signs in again.
  unauthorized,
  /// The server requires a newer app (426): wait until the app is updated.
  updateRequired,
}

class SyncOutcome {
  final SyncResult result;
  final int saved;
  /// Readings taken back that the server deleted.
  final int removed;
  /// Readings the server would not delete (key -> why); they show as sent again.
  final Map<String, String> kept;
  const SyncOutcome(this.result, {this.saved = 0, this.removed = 0, this.kept = const {}});

  /// Whether WorkManager should try again later (with backoff).
  bool get retry => result == SyncResult.offline || result == SyncResult.failed;
}

/// The readings on this phone at one moment (keys "consumerId_YYYY-MM-DD").
class ReadingStore {
  /// Waiting to be uploaded.
  final Map<String, dynamic> pending;
  /// Uploaded from this phone and, as far as it knows, on the server.
  final Map<String, dynamic> uploaded;
  /// Uploaded earlier, then removed by the reader: the server still has to delete them.
  final Set<String> removals;
  const ReadingStore({this.pending = const {}, this.uploaded = const {}, this.removals = const {}});

  /// The reading to show for a consumer and date, sent or not (null = none).
  dynamic operator [](String key) => pending[key] ?? uploaded[key];

  /// Readings and removals the server doesn't have yet.
  int get waiting => pending.length + removals.length;
}

/// Saved readings ("pending_readings" in SharedPreferences, key "consumerId_YYYY-MM-DD") and their
/// upload to /reader/sync, shared by the screen and the background job (2.5.5).
///
/// The background job runs through Android WorkManager, so readings go up when there is a
/// connection even if the app is closed or the phone was restarted:
///  * [syncSoon] after each saved reading: one upload once online (30 s later, so a run of
///    readings goes up together);
///  * [schedulePeriodic] while signed in: a check every 15 minutes (Android's shortest interval).
///
/// The screen and a background job may both touch the list, so every change re-reads it from
/// storage first, and an upload removes only the readings it sent that are still unchanged:
/// a reading saved or corrected during an upload stays pending.
///
/// What was uploaded is remembered too (2.6.2), so that removing a reading after it was sent
/// reaches the server: [sentKey] holds, per key, every value sent (`sent`, noted before the
/// upload starts, because an upload that times out may still have arrived) and the value the
/// server is known to have (`value`, with the time it was confirmed in `at`). Removing such a
/// reading puts its key in [removalsKey] until the server answers.
///
/// Where the phone was when a waiting reading was saved is in [locationsKey] (2.7.0), sent as the
/// reading's `location` and forgotten once the reading is sent.
class PendingSync {
  static const String prefsKey = 'pending_readings';
  static const String sentKey = 'sent_readings';
  static const String removalsKey = 'removed_readings';
  static const String locationsKey = 'reading_locations';

  /// Uploaded readings are forgotten after this long (by reading date).
  static const Duration keepSent = Duration(days: 60);
  static const String taskName = 'syncPendingReadings';
  static const String uniqueSoon = 'loboc-sync-soon';
  static const String uniquePeriodic = 'loboc-sync-periodic';

  /// Serialises changes and uploads within one isolate (screen timers, saves, in-process jobs).
  static Future<void> _lock = Future.value();

  static Future<T> _locked<T>(Future<T> Function() body) {
    final result = _lock.then((_) => body());
    _lock = result.then((_) {}, onError: (_) {});
    return result;
  }

  static Map<String, dynamic> _map(SharedPreferences prefs, String name) {
    final raw = prefs.getString(name);
    if (raw == null || raw.isEmpty) return {};
    try {
      return Map<String, dynamic>.from(json.decode(raw) as Map);
    } catch (_) {
      return {};
    }
  }

  static Set<String> _removals(SharedPreferences prefs) => (prefs.getStringList(removalsKey) ?? const <String>[]).toSet();

  static Future<void> _write(SharedPreferences prefs, String name, Map<String, dynamic> map) =>
      prefs.setString(name, json.encode(map));

  static ReadingStore _store(SharedPreferences prefs) {
    final removals = _removals(prefs);
    final uploaded = <String, dynamic>{};
    _map(prefs, sentKey).forEach((key, e) {
      if (e is Map && e['value'] != null && !removals.contains(key)) uploaded[key] = e['value'];
    });
    return ReadingStore(pending: _map(prefs, prefsKey), uploaded: uploaded, removals: removals);
  }

  /// The readings as stored now.
  static Future<ReadingStore> load() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return _store(prefs);
  }

  /// Save one reading, with where the phone was ([LocationTracker.capture]); returns everything
  /// as stored afterwards.
  static Future<ReadingStore> put(String key, dynamic value, {Map<String, dynamic>? location}) => _locked(() async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        final pending = _map(prefs, prefsKey);
        final locations = _map(prefs, locationsKey);
        // The same value saved again keeps its first position: that is where the meter was read.
        final again = '${pending[key]}' == '$value' && (locations[key] as Map?)?['status'] == 'ok';
        if (!again) {
          if (location != null) {
            locations[key] = location;
          } else {
            locations.remove(key);
          }
          await _write(prefs, locationsKey, locations);
        }
        await _write(prefs, prefsKey, pending..[key] = value);
        // Saved again after a removal: the upload replaces the value on the server.
        final removals = _removals(prefs);
        if (removals.remove(key)) await prefs.setStringList(removalsKey, removals.toList());
        return _store(prefs);
      });

  /// Take back one reading. If it was (or may have been) uploaded, the server is asked to delete
  /// it at the next sync.
  static Future<ReadingStore> remove(String key) => _locked(() async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        if (_map(prefs, sentKey).containsKey(key)) {
          await prefs.setStringList(removalsKey, (_removals(prefs)..add(key)).toList());
        }
        await _write(prefs, prefsKey, _map(prefs, prefsKey)..remove(key));
        await _write(prefs, locationsKey, _map(prefs, locationsKey)..remove(key));
        return _store(prefs);
      });

  /// After downloading a barangay's consumers: the office may have deleted or corrected readings
  /// this phone sent. Readings confirmed after [asked] (when the download was requested) are left
  /// alone, since the list may be from before them.
  static Future<ReadingStore> reconcile(List<dynamic> consumers, DateTime asked) => _locked(() async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        final byId = {for (final c in consumers) '${c['id']}': c};
        final sent = _map(prefs, sentKey);
        var changed = false;
        sent.forEach((key, e) {
          final cut = key.indexOf('_');
          if (cut < 1 || e is! Map || e['value'] == null) return;
          final c = byId[key.substring(0, cut)];
          if (c == null || ((e['at'] as int?) ?? 0) >= asked.millisecondsSinceEpoch) return;
          final date = key.substring(cut + 1);
          final last = c['last_reading_date']?.toString();
          if (last == null || last.compareTo(date) < 0) {
            e['value'] = null;
            changed = true;
          } else if (last == date && '${c['last_reading']}' != '${e['value']}') {
            e['value'] = c['last_reading'];
            changed = true;
          }
        });
        if (changed) await _write(prefs, sentKey, sent);
        return _store(prefs);
      });

  static (int, String)? _split(String key) {
    final cut = key.indexOf('_');
    final id = cut > 0 ? int.tryParse(key.substring(0, cut)) : null;
    return id == null ? null : (id, key.substring(cut + 1));
  }

  /// Upload every saved reading, and the removals of readings sent before, to /reader/sync.
  /// Never throws.
  static Future<SyncOutcome> sync({http.Client? client}) => _locked(() async {
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.reload();
          final pending = _map(prefs, prefsKey);
          final removals = _removals(prefs);
          if (pending.isEmpty && removals.isEmpty) return const SyncOutcome(SyncResult.nothing);
          final token = prefs.getString('auth_token');
          if (token == null) return const SyncOutcome(SyncResult.unauthorized);

          final log = _map(prefs, sentKey);
          final locations = _map(prefs, locationsKey);
          final sent = <String, String>{}; // key -> value as sent (JSON), to spot later changes
          final readings = <Map<String, dynamic>>[];
          pending.forEach((key, value) {
            final k = _split(key);
            if (k == null) return;
            readings.add({
              'consumer_id': k.$1, 'reading_date': k.$2, 'meter_reading': value,
              if (locations[key] != null) 'location': locations[key],
            });
            sent[key] = json.encode(value);
            final e = Map<String, dynamic>.from((log[key] as Map?) ?? const {});
            e['sent'] = {...?(e['sent'] as List?), value}.toList();
            log[key] = e;
          });
          final asked = <String, List<dynamic>>{}; // removals sent: key -> the values it had
          final removed = <Map<String, dynamic>>[];
          for (final key in removals) {
            final k = _split(key);
            if (k == null || sent.containsKey(key)) continue;
            asked[key] = List<dynamic>.from(((log[key] as Map?)?['sent'] as List?) ?? const []);
            removed.add({'consumer_id': k.$1, 'reading_date': k.$2, 'was': asked[key]});
          }
          if (readings.isEmpty && removed.isEmpty) return const SyncOutcome(SyncResult.nothing);
          // Noted before the upload: it may arrive even if no answer comes back.
          if (sent.isNotEmpty) await _write(prefs, sentKey, log);

          final c = client ?? http.Client();
          final http.Response resp;
          try {
            resp = await c
                .post(Uri.parse('$apiBase/reader/sync'),
                    headers: {
                      'Content-Type': 'application/json',
                      'Accept': 'application/json',
                      'Authorization': 'Bearer $token',
                      ...appHeaders,
                    },
                    body: json.encode({'readings': readings, if (removed.isNotEmpty) 'removed': removed}))
                .timeout(const Duration(seconds: 30));
          } finally {
            if (client == null) c.close();
          }

          if (resp.statusCode == 401) return const SyncOutcome(SyncResult.unauthorized);
          if (resp.statusCode == 426) return const SyncOutcome(SyncResult.updateRequired);
          if (resp.statusCode != 200) return const SyncOutcome(SyncResult.failed);
          final body = json.decode(resp.body);
          if (body is! Map || body['status'] != 'ok') return const SyncOutcome(SyncResult.failed);

          final refused = <String>{};
          final answers = <String, Map>{}; // removals
          for (final r in (body['results'] as List?) ?? const []) {
            if (r is! Map) continue;
            final key = '${r['consumer_id']}_${r['reading_date']}';
            if (r['action'] == 'remove') {
              answers[key] = r;
            } else if (r['status'] != 'saved') {
              refused.add(key);
            }
          }

          // Remove what was sent, unless it was changed meanwhile.
          await prefs.reload();
          final now = _map(prefs, prefsKey);
          final nowSent = _map(prefs, sentKey);
          final nowRemovals = _removals(prefs);
          final nowLocations = _map(prefs, locationsKey);
          final at = DateTime.now().millisecondsSinceEpoch;
          sent.forEach((key, value) {
            if (now.containsKey(key) && json.encode(now[key]) == value &&
                json.encode(nowLocations[key]) == json.encode(locations[key])) {
              now.remove(key);
            }
            if (!refused.contains(key)) {
              nowSent[key] = {...?(nowSent[key] as Map?), 'value': json.decode(value), 'at': at};
            }
          });

          var gone = 0;
          final kept = <String, String>{};
          asked.forEach((key, was) {
            final answer = answers[key];
            final e = Map<String, dynamic>.from((nowSent[key] as Map?) ?? const {});
            if (answer?['status'] == 'removed') {
              gone++;
              nowRemovals.remove(key);
              // Keep only values sent since (by the other of screen / background job).
              final left = ((e['sent'] as List?) ?? const []).where((v) => !was.contains(v)).toList();
              if (left.isEmpty) {
                nowSent.remove(key);
              } else {
                nowSent[key] = {...e, 'sent': left, if (was.contains(e['value'])) 'value': null};
              }
            } else if (answer?['status'] == 'kept') {
              nowRemovals.remove(key);
              nowSent[key] = {...e, 'value': answer!['meter_reading'], 'at': at};
              kept[key] = '${answer['message'] ?? 'The office kept this reading.'}';
            } // else: not done (server error or an older server); asked again at the next sync
          });

          final oldest = DateTime.now().subtract(keepSent);
          nowSent.removeWhere((key, _) {
            final date = DateTime.tryParse(_split(key)?.$2 ?? '');
            return date != null && date.isBefore(oldest) && !nowRemovals.contains(key) && !now.containsKey(key);
          });

          await _write(prefs, sentKey, nowSent);
          await _write(prefs, prefsKey, now);
          await _write(prefs, locationsKey, nowLocations..removeWhere((key, _) => !now.containsKey(key)));
          await prefs.setStringList(removalsKey, nowRemovals.toList());
          final saved = body['saved'];
          return SyncOutcome(SyncResult.synced, saved: saved is int ? saved : readings.length, removed: gone, kept: kept);
        } on TimeoutException {
          return const SyncOutcome(SyncResult.offline);
        } catch (e) {
          // SocketException / ClientException and the like: no usable connection.
          return const SyncOutcome(SyncResult.offline);
        }
      });

  // ─── Background job (Android WorkManager) ─────────────────────────────────

  static bool _initialized = false;

  /// Call once at start-up. Failures are ignored: the screen still syncs while open.
  static Future<void> init() async {
    try {
      await Workmanager().initialize(callbackDispatcher);
      _initialized = true;
    } catch (e) {
      debugPrint('Background sync unavailable: $e');
    }
  }

  static Constraints get _online => Constraints(networkType: NetworkType.connected);

  /// Upload the saved readings once there is a connection, even if the app is closed by then.
  static Future<void> syncSoon() async {
    if (!_initialized) return;
    try {
      await Workmanager().registerOneOffTask(
        uniqueSoon, taskName,
        initialDelay: const Duration(seconds: 30),
        constraints: _online,
        existingWorkPolicy: ExistingWorkPolicy.replace,
        backoffPolicy: BackoffPolicy.exponential,
        backoffPolicyDelay: const Duration(minutes: 1),
      );
    } catch (e) {
      debugPrint('syncSoon: $e');
    }
  }

  /// Check every 15 minutes for readings still waiting (backup for [syncSoon]).
  static Future<void> schedulePeriodic() async {
    if (!_initialized) return;
    try {
      await Workmanager().registerPeriodicTask(
        uniquePeriodic, taskName,
        frequency: const Duration(minutes: 15),
        constraints: _online,
        existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
        backoffPolicy: BackoffPolicy.exponential,
        backoffPolicyDelay: const Duration(minutes: 1),
      );
    } catch (e) {
      debugPrint('schedulePeriodic: $e');
    }
  }

  /// Signed out: no more background uploads until the next sign-in.
  static Future<void> cancel() async {
    if (!_initialized) return;
    try {
      await Workmanager().cancelAll();
    } catch (_) {}
  }
}

/// Entry point Android calls for a background job (also when the app is closed).
@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    final outcome = await PendingSync.sync();
    // false = try again later (no connection or a server error). Signed out or an old app:
    // done for now; the reader sees why when they open the app.
    return !outcome.retry;
  });
}
