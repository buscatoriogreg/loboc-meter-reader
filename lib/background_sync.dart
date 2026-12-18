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
  const SyncOutcome(this.result, [this.saved = 0]);

  /// Whether WorkManager should try again later (with backoff).
  bool get retry => result == SyncResult.offline || result == SyncResult.failed;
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
class PendingSync {
  static const String prefsKey = 'pending_readings';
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

  static Future<Map<String, dynamic>> _read(SharedPreferences prefs) async {
    await prefs.reload();
    final raw = prefs.getString(prefsKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      return Map<String, dynamic>.from(json.decode(raw) as Map);
    } catch (_) {
      return {};
    }
  }

  /// The saved readings as stored now.
  static Future<Map<String, dynamic>> load() async {
    final prefs = await SharedPreferences.getInstance();
    return _read(prefs);
  }

  /// Save ([value] not null) or remove one reading; returns the whole list as stored afterwards.
  static Future<Map<String, dynamic>> put(String key, dynamic value) => _locked(() async {
        final prefs = await SharedPreferences.getInstance();
        final pending = await _read(prefs);
        if (value == null) {
          pending.remove(key);
        } else {
          pending[key] = value;
        }
        await prefs.setString(prefsKey, json.encode(pending));
        return pending;
      });

  /// Upload every saved reading to /reader/sync. Never throws.
  static Future<SyncOutcome> sync({http.Client? client}) => _locked(() async {
        try {
          final prefs = await SharedPreferences.getInstance();
          final pending = await _read(prefs);
          if (pending.isEmpty) return const SyncOutcome(SyncResult.nothing);
          final token = prefs.getString('auth_token');
          if (token == null) return const SyncOutcome(SyncResult.unauthorized);

          final sent = <String, String>{}; // key -> value as sent (JSON), to spot later changes
          final readings = <Map<String, dynamic>>[];
          pending.forEach((key, value) {
            final cut = key.indexOf('_');
            final id = cut > 0 ? int.tryParse(key.substring(0, cut)) : null;
            if (id == null) return;
            readings.add({'consumer_id': id, 'reading_date': key.substring(cut + 1), 'meter_reading': value});
            sent[key] = json.encode(value);
          });
          if (readings.isEmpty) return const SyncOutcome(SyncResult.nothing);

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
                    body: json.encode({'readings': readings}))
                .timeout(const Duration(seconds: 30));
          } finally {
            if (client == null) c.close();
          }

          if (resp.statusCode == 401) return const SyncOutcome(SyncResult.unauthorized);
          if (resp.statusCode == 426) return const SyncOutcome(SyncResult.updateRequired);
          if (resp.statusCode != 200) return const SyncOutcome(SyncResult.failed);
          final body = json.decode(resp.body);
          if (body is! Map || body['status'] != 'ok') return const SyncOutcome(SyncResult.failed);

          // Remove what was sent, unless it was changed meanwhile.
          final now = await _read(prefs);
          sent.forEach((key, value) {
            if (now.containsKey(key) && json.encode(now[key]) == value) now.remove(key);
          });
          await prefs.setString(prefsKey, json.encode(now));
          final saved = body['saved'];
          return SyncOutcome(SyncResult.synced, saved is int ? saved : readings.length);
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
