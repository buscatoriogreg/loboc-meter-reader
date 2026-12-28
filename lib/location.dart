import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

/// What the phone can say about where it is now.
enum GpsState {
  /// Waiting for the first position.
  searching,
  ready,
  /// Location is switched off on the phone.
  off,
  /// The app is not allowed to use the location.
  denied,
}

/// Where the phone is while a reading is taken (2.7.0), so the office can check that the reader
/// was at the meter. Runs only while the reading screen is open; nothing is recorded in between.
///
/// Location must be on and allowed to save a reading (user's decision 2026-12-28): [capture] gives
/// `off` or `denied`, and the reading screen then doesn't save. With location on but no position
/// after a few seconds (`no_signal`), or a phone whose location service fails, the reading is saved
/// and marked for the office. GPS works without internet.
class LocationTracker extends ChangeNotifier {
  /// A position older than this may be from the previous meter.
  static const Duration fresh = Duration(seconds: 20);
  /// Good enough to stop waiting for a better one.
  static const double goodMetres = 30;
  /// The phone answers its on/off and permission checks at once; if it doesn't, don't wait on it.
  static const Duration quick = Duration(seconds: 3);

  /// Longest wait for a (better) position when saving.
  final Duration wait;
  final GeolocatorPlatform? _given;
  final DateTime Function() _now;

  LocationTracker({this.wait = const Duration(seconds: 6), GeolocatorPlatform? platform, DateTime Function()? now})
      : _given = platform, _now = now ?? DateTime.now;

  GeolocatorPlatform get _geo => _given ?? GeolocatorPlatform.instance;

  GpsState _state = GpsState.searching;
  GpsState get state => _state;
  Position? _last;
  DateTime? _lastAt; // by this phone's clock; the position's own time may come from the satellites
  StreamSubscription<Position>? _sub;
  Future<void>? _starting;
  /// Android's own location service instead of Google's. Google's asks the reader to switch on
  /// "Location Accuracy" and stops when they decline, which would ask again on every return to the app.
  bool _plain = false;
  bool _disposed = false;

  /// Metres, of the newest position (null = none recent).
  double? get accuracy => _recent?.accuracy;

  Position? get _recent => _lastAt != null && _now().difference(_lastAt!) <= fresh ? _last : null;

  void _set(GpsState s) {
    if (_disposed) return;
    _state = s;
    notifyListeners();
  }

  /// Start following the position; [ask] shows Android's permission question if needed.
  /// Call again when the app comes back to the front: the reader may have changed the settings.
  Future<void> start({bool ask = true}) => _starting ??= _start(ask).whenComplete(() => _starting = null);

  Future<void> _start(bool ask) async {
    if (_disposed) return;
    try {
      var permission = await _geo.checkPermission().timeout(quick);
      if (permission == LocationPermission.denied && ask) permission = await _geo.requestPermission();
      if (permission == LocationPermission.denied || permission == LocationPermission.deniedForever) {
        _stop();
        return _set(GpsState.denied);
      }
      if (!await _geo.isLocationServiceEnabled().timeout(quick)) {
        _stop();
        return _set(GpsState.off);
      }
      if (_disposed || _sub != null) return;
      _set(GpsState.searching);
      _sub = _geo.getPositionStream(
        locationSettings: AndroidSettings(accuracy: LocationAccuracy.best, intervalDuration: const Duration(seconds: 2), forceLocationManager: _plain),
      ).listen((p) {
        _last = p;
        _lastAt = _now();
        _set(GpsState.ready);
      }, onError: (Object e) => _failed(e), cancelOnError: true);
    } catch (e) {
      // Not the reader's doing, so it must not stop them: saved as "no signal".
      debugPrint('Location unavailable: $e');
      _set(GpsState.searching);
    }
  }

  Future<void> _failed(Object e) async {
    _stop();
    var on = false;
    try {
      on = await _geo.isLocationServiceEnabled().timeout(quick);
    } catch (_) {}
    if (on && !_plain && e is! PermissionDeniedException) {
      _plain = true;
      return start(ask: false);
    }
    _set(e is PermissionDeniedException ? GpsState.denied : on ? GpsState.searching : GpsState.off);
  }

  void _stop() {
    final sub = _sub;
    _sub = null;
    _last = null;
    _lastAt = null;
    // Not waited for: nothing depends on it, and saving must not hang on it.
    sub?.cancel().catchError((_) {});
  }

  /// Let the reader switch it on, from the message on the reading screen.
  Future<void> openSettings() async {
    try {
      if (_state == GpsState.off) {
        await _geo.openLocationSettings();
      } else {
        final answer = await _geo.requestPermission();
        if (answer == LocationPermission.deniedForever) await _geo.openAppSettings();
        await start(ask: false);
      }
    } catch (e) {
      debugPrint('Location settings: $e');
    }
  }

  /// The position to send with a reading saved now, as /reader/sync takes it.
  Future<Map<String, dynamic>> capture() async {
    final until = _now().add(wait);
    while (!_disposed && (_state == GpsState.searching || _state == GpsState.ready)) {
      final p = _recent;
      if (p != null && p.accuracy <= goodMetres) break;
      if (!_now().isBefore(until)) break;
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    final p = _recent;
    if (p == null) {
      final why = switch (_state) { GpsState.off => 'off', GpsState.denied => 'denied', _ => 'no_signal' };
      return {'status': why, 'at': _now().toUtc().toIso8601String()};
    }
    return {
      'status': 'ok',
      'latitude': p.latitude,
      'longitude': p.longitude,
      'accuracy': p.accuracy,
      'at': _now().toUtc().toIso8601String(),
      'mocked': p.isMocked,
    };
  }

  @override
  void dispose() {
    _disposed = true;
    _stop();
    super.dispose();
  }
}
