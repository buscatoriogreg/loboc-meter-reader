import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:print_bluetooth_thermal/print_bluetooth_thermal.dart';
import 'package:path_provider/path_provider.dart';
import 'package:open_filex/open_filex.dart';
import 'package:permission_handler/permission_handler.dart';
import 'otp_boxes.dart';

const String apiBase = 'https://loboc.rgbwater.com/api';
const String appVersion = '2.5.1';
const int appBuildNumber = 7;

// Facebook-style colors
const Color fbBlue = Color(0xFF1877F2);
const Color fbBg = Color(0xFFF0F2F5);
const Color fbDarkText = Color(0xFF1C1E21);
const Color fbSecondaryText = Color(0xFF65676B);
const Color fbDivider = Color(0xFFCED0D4);
const Color fbGreen = Color(0xFF42B72A);
const Color fbLightBlue = Color(0xFFE7F3FF);

void main() => runApp(const MeterReaderApp());

class MeterReaderApp extends StatelessWidget {
  const MeterReaderApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Loboc Meter Reader',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        scaffoldBackgroundColor: fbBg,
        colorSchemeSeed: fbBlue,
        appBarTheme: const AppBarTheme(
          backgroundColor: Colors.white,
          foregroundColor: fbDarkText,
          elevation: 0,
          scrolledUnderElevation: 1,
          shadowColor: Colors.black26,
          systemOverlayStyle: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: Brightness.dark,
          ),
        ),
        cardTheme: CardThemeData(
          elevation: 0,
          color: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          margin: const EdgeInsets.symmetric(horizontal: 0, vertical: 0),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: fbBlue,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            textStyle: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            foregroundColor: fbBlue,
            side: const BorderSide(color: fbDivider),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            textStyle: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
        navigationBarTheme: NavigationBarThemeData(
          backgroundColor: Colors.white,
          elevation: 0,
          indicatorColor: fbLightBlue,
          labelTextStyle: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return const TextStyle(color: fbBlue, fontWeight: FontWeight.w600, fontSize: 12);
            }
            return const TextStyle(color: fbSecondaryText, fontSize: 12);
          }),
          iconTheme: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return const IconThemeData(color: fbBlue);
            }
            return const IconThemeData(color: fbSecondaryText);
          }),
        ),
        dividerTheme: const DividerThemeData(color: fbDivider, thickness: 0.5, space: 0),
        snackBarTheme: SnackBarThemeData(
          backgroundColor: fbDarkText,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
      home: const AuthGate(),
    );
  }
}

// ─── AUTH GATE ─────────────────────────────────────────────
class AuthGate extends StatefulWidget {
  const AuthGate({super.key});
  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  bool _checking = true;
  bool _loggedIn = false;

  @override
  void initState() {
    super.initState();
    _checkSession();
  }

  Future<void> _checkSession() async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('auth_token');
    if (token != null) {
      try {
        final resp = await http.get(
          Uri.parse('$apiBase/auth/me'),
          headers: _authHeaders(token),
        ).timeout(const Duration(seconds: 5));
        if (resp.statusCode == 200) {
          setState(() { _loggedIn = true; _checking = false; });
          return;
        }
      } catch (_) {
        final user = prefs.getString('auth_user');
        if (user != null) {
          setState(() { _loggedIn = true; _checking = false; });
          return;
        }
      }
      await prefs.remove('auth_token');
      await prefs.remove('auth_user');
    }
    setState(() { _loggedIn = false; _checking = false; });
  }

  @override
  Widget build(BuildContext context) {
    if (_checking) return const Scaffold(body: Center(child: CircularProgressIndicator(color: fbBlue)));
    if (_loggedIn) return HomeScreen(onLogout: () => setState(() => _loggedIn = false));
    return LoginScreen(onLoginSuccess: () => setState(() => _loggedIn = true));
  }
}

Map<String, String> _authHeaders(String token) => {
  'Content-Type': 'application/json',
  'Accept': 'application/json',
  'Authorization': 'Bearer $token',
};

Future<String?> _getToken() async {
  final prefs = await SharedPreferences.getInstance();
  return prefs.getString('auth_token');
}

// ─── LOGIN SCREEN ──────────────────────────────────────────
class LoginScreen extends StatefulWidget {
  final VoidCallback onLoginSuccess;
  const LoginScreen({super.key, required this.onLoginSuccess});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _usernameCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  bool _loading = false;
  bool _obscure = true;
  String? _error;

  // SMS OTP step (set once the password is accepted and the server asks for a code)
  final _codeCtrl = TextEditingController();
  String? _otpChallenge;
  String _otpMobile = '';
  String? _info;
  int _resendIn = 0;
  Timer? _resendTimer;

  @override
  void dispose() {
    _resendTimer?.cancel();
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
    _codeCtrl.dispose();
    super.dispose();
  }

  void _startResendCountdown(int seconds) {
    _resendTimer?.cancel();
    setState(() => _resendIn = seconds);
    _resendTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) { t.cancel(); return; }
      setState(() => _resendIn = _resendIn > 0 ? _resendIn - 1 : 0);
      if (_resendIn == 0) t.cancel();
    });
  }

  void _showOtpStep(Map data) {
    _codeCtrl.clear();
    setState(() {
      _otpChallenge = data['challenge'];
      _otpMobile = data['mobile'] ?? '';
      _info = data['sender_online'] == false ? 'The SMS may be delayed a few minutes. Please wait for it.' : null;
    });
    _startResendCountdown((data['resend_after'] ?? 60) as int);
  }

  void _backToLogin([String? message]) {
    _resendTimer?.cancel();
    _codeCtrl.clear();
    _passwordCtrl.clear();
    setState(() { _otpChallenge = null; _info = null; _resendIn = 0; _error = message; });
  }

  Future<void> _finishLogin(Map data) async {
    final role = data['user']?['role'] ?? '';
    if (role == 'Cashier') {
      _backToLogin('Cashier accounts cannot access the Meter Reader app');
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('auth_token', data['token']);
    await prefs.setString('auth_user', json.encode(data['user']));
    widget.onLoginSuccess();
  }

  Future<http.Response> _postJson(String path, Map body) => http.post(
        Uri.parse('$apiBase$path'),
        headers: {'Content-Type': 'application/json', 'Accept': 'application/json'},
        body: json.encode(body),
      ).timeout(const Duration(seconds: 15));

  void _handleErrorResponse(http.Response resp, Map data, String fallback) {
    if (data['reason'] == 'session_expired') { _backToLogin(data['message']); return; }
    if (data['retry_after'] is int) _startResendCountdown(data['retry_after']);
    setState(() => _error = data['message'] ?? fallback);
  }

  Future<void> _verify() async {
    final code = _codeCtrl.text.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      setState(() => _error = 'Enter the 6-digit code from the SMS');
      return;
    }
    setState(() { _loading = true; _error = null; });
    try {
      final resp = await _postJson('/auth/otp/verify', {'challenge': _otpChallenge, 'code': code});
      final data = json.decode(resp.body);
      if (resp.statusCode == 200 && data['status'] == 'ok') {
        await _finishLogin(data);
      } else {
        _codeCtrl.clear();
        _handleErrorResponse(resp, data, 'Verification failed');
      }
    } catch (e) {
      setState(() => _error = 'Cannot connect to server');
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _resend() async {
    setState(() { _loading = true; _error = null; });
    try {
      final resp = await _postJson('/auth/otp/resend', {'challenge': _otpChallenge});
      final data = json.decode(resp.body);
      if (resp.statusCode == 200 && data['status'] == 'otp_required') {
        _showOtpStep(data);
        setState(() => _info = data['sender_online'] == false ? 'New code requested. The SMS may be delayed.' : 'A new code was sent.');
      } else {
        _handleErrorResponse(resp, data, 'Could not resend the code');
      }
    } catch (e) {
      setState(() => _error = 'Cannot connect to server');
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _login() async {
    final username = _usernameCtrl.text.trim();
    final password = _passwordCtrl.text;
    if (username.isEmpty || password.isEmpty) {
      setState(() => _error = 'Please enter your username or email and your password');
      return;
    }
    setState(() { _loading = true; _error = null; });
    try {
      final resp = await _postJson('/auth/login', {'username': username, 'password': password});

      final data = json.decode(resp.body);
      if (resp.statusCode == 200 && data['status'] == 'ok') {
        await _finishLogin(data);
      } else if (resp.statusCode == 200 && data['status'] == 'otp_required') {
        _showOtpStep(data);
      } else {
        setState(() => _error = data['message'] ?? 'Login failed');
      }
    } catch (e) {
      setState(() => _error = 'Cannot connect to server');
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Facebook-style top logo area
                Container(
                  width: 80, height: 80,
                  decoration: BoxDecoration(
                    color: fbBlue,
                    borderRadius: BorderRadius.circular(20),
                    boxShadow: [BoxShadow(color: fbBlue.withValues(alpha: 0.3), blurRadius: 20, offset: const Offset(0, 8))],
                  ),
                  child: const Icon(Icons.water_drop, color: Colors.white, size: 44),
                ),
                const SizedBox(height: 24),
                const Text('Loboc Meter Reader',
                  style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold, color: fbDarkText),
                ),
                const SizedBox(height: 8),
                Text(
                  _otpChallenge == null
                      ? 'Sign in to your account'
                      : 'Enter the 6-digit code we sent by SMS to $_otpMobile',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: fbSecondaryText, fontSize: 16),
                ),
                const SizedBox(height: 36),

                if (_otpChallenge != null) ...[
                  const Text('6-digit code',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: fbDarkText)),
                  const SizedBox(height: 12),
                  OtpBoxes(
                    controller: _codeCtrl,
                    autofocus: true,
                    enabled: !_loading,
                    error: _error != null,
                    accent: fbBlue,
                    onCompleted: (_) { if (!_loading) _verify(); },
                  ),
                ],
                if (_otpChallenge == null) ...[
                // Username or email field - Facebook style (the server accepts either)
                Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: fbDivider, width: 1.5),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: TextField(
                    controller: _usernameCtrl,
                    decoration: const InputDecoration(
                      hintText: 'Username or email',
                      hintStyle: TextStyle(color: fbSecondaryText),
                      prefixIcon: Icon(Icons.person_outline, color: fbSecondaryText),
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                    ),
                    keyboardType: TextInputType.emailAddress, // has "@" and works for usernames too
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.next,
                    style: const TextStyle(fontSize: 16),
                  ),
                ),
                const SizedBox(height: 12),

                // Password field
                Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: fbDivider, width: 1.5),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: TextField(
                    controller: _passwordCtrl,
                    obscureText: _obscure,
                    decoration: InputDecoration(
                      hintText: 'Password',
                      hintStyle: const TextStyle(color: fbSecondaryText),
                      prefixIcon: const Icon(Icons.lock_outline, color: fbSecondaryText),
                      suffixIcon: IconButton(
                        icon: Icon(_obscure ? Icons.visibility_off : Icons.visibility, color: fbSecondaryText),
                        onPressed: () => setState(() => _obscure = !_obscure),
                      ),
                      border: InputBorder.none,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                    ),
                    onSubmitted: (_) => _login(),
                    style: const TextStyle(fontSize: 16),
                  ),
                ),
                ],

                if (_info != null) ...[
                  const SizedBox(height: 16),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: fbLightBlue,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(children: [
                      const Icon(Icons.info_outline, color: fbBlue, size: 20),
                      const SizedBox(width: 8),
                      Expanded(child: Text(_info!, style: const TextStyle(color: fbDarkText, fontSize: 14))),
                    ]),
                  ),
                ],

                if (_error != null) ...[
                  const SizedBox(height: 16),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFDE8E8),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFFFCA5A5)),
                    ),
                    child: Row(children: [
                      const Icon(Icons.error_outline, color: Color(0xFFDC2626), size: 20),
                      const SizedBox(width: 8),
                      Expanded(child: Text(_error!, style: const TextStyle(color: Color(0xFFDC2626), fontSize: 14))),
                    ]),
                  ),
                ],

                const SizedBox(height: 20),

                // Login button - Facebook blue, full width, rounded
                SizedBox(
                  width: double.infinity, height: 50,
                  child: FilledButton(
                    onPressed: _loading ? null : (_otpChallenge == null ? _login : _verify),
                    style: FilledButton.styleFrom(
                      backgroundColor: fbBlue,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      disabledBackgroundColor: fbBlue.withValues(alpha: 0.5),
                    ),
                    child: _loading
                        ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5))
                        : Text(_otpChallenge == null ? 'Log In' : 'Verify',
                            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                  ),
                ),
                if (_otpChallenge != null) ...[
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      TextButton(
                        onPressed: _loading ? null : () => _backToLogin(),
                        child: const Text('Back', style: TextStyle(color: fbSecondaryText)),
                      ),
                      TextButton(
                        onPressed: (_loading || _resendIn > 0) ? null : _resend,
                        child: Text(_resendIn > 0 ? 'Resend code in ${_resendIn}s' : 'Resend code'),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 40),
                // Footer
                const Divider(color: fbDivider),
                const SizedBox(height: 16),
                Text('Loboc Municipal Waterworks', style: TextStyle(color: Colors.grey[500], fontSize: 13)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ─── HOME SCREEN ───────────────────────────────────────────
class HomeScreen extends StatefulWidget {
  final VoidCallback onLogout;
  const HomeScreen({super.key, required this.onLogout});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _currentTab = 0;
  List<dynamic> _barangays = [];
  List<dynamic> _consumers = [];
  Map<String, dynamic>? _selectedBarangay;
  bool _loading = false;
  String _syncStatus = '';
  String _readingDate = '';
  final Map<int, TextEditingController> _readingControllers = {};
  final _searchCtrl = TextEditingController();

  Map<String, dynamic> _pendingReadings = {};
  Map<String, List<dynamic>> _cachedConsumers = {};
  List<dynamic> _cachedBarangays = [];
  List<dynamic> _cachedRates = [];

  Timer? _syncTimer;
  Timer? _autoDownloadTimer;
  String? _userName;
  String? _userRole;
  bool _autoDownloading = false;

  // Bluetooth printer
  List<BluetoothInfo> _btDevices = [];
  BluetoothInfo? _selectedDevice;
  bool _btConnected = false;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _readingDate = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    _loadUserInfo();
    _loadOfflineData();
    _loadBarangays();
    _syncTimer = Timer.periodic(const Duration(minutes: 2), (_) => _syncPending());
    _autoDownloadTimer = Timer.periodic(const Duration(minutes: 10), (_) => _autoDownloadIfOnline());
    Future.delayed(const Duration(seconds: 3), () => _autoDownloadIfOnline());
    Future.delayed(const Duration(seconds: 5), () => _checkForUpdate());
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    _autoDownloadTimer?.cancel();
    for (var c in _readingControllers.values) c.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadUserInfo() async {
    final prefs = await SharedPreferences.getInstance();
    final userStr = prefs.getString('auth_user');
    if (userStr != null) {
      final user = json.decode(userStr);
      setState(() { _userName = user['name']; _userRole = user['role']; });
    }
  }

  Future<Map<String, String>> _getHeaders() async {
    final token = await _getToken();
    if (token == null) return {'Content-Type': 'application/json', 'Accept': 'application/json'};
    return _authHeaders(token);
  }

  Future<http.Response> _authGet(String path) async {
    final headers = await _getHeaders();
    final resp = await http.get(Uri.parse('$apiBase$path'), headers: headers).timeout(const Duration(seconds: 15));
    if (resp.statusCode == 401) _handleUnauth();
    return resp;
  }

  Future<http.Response> _authPost(String path, Map<String, dynamic> data) async {
    final headers = await _getHeaders();
    final resp = await http.post(Uri.parse('$apiBase$path'), headers: headers, body: json.encode(data)).timeout(const Duration(seconds: 15));
    if (resp.statusCode == 401) _handleUnauth();
    return resp;
  }

  void _handleUnauth() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('auth_token');
    await prefs.remove('auth_user');
    widget.onLogout();
  }

  Future<void> _loadOfflineData() async {
    final prefs = await SharedPreferences.getInstance();
    final pendingStr = prefs.getString('pending_readings');
    final barangaysStr = prefs.getString('cached_barangays');
    final consumersStr = prefs.getString('cached_consumers');
    final ratesStr = prefs.getString('cached_rates');
    if (pendingStr != null) _pendingReadings = json.decode(pendingStr);
    if (barangaysStr != null) _cachedBarangays = json.decode(barangaysStr);
    if (consumersStr != null) {
      _cachedConsumers = (json.decode(consumersStr) as Map<String, dynamic>)
          .map((k, v) => MapEntry(k, List<dynamic>.from(v)));
    }
    if (ratesStr != null) _cachedRates = json.decode(ratesStr);
    setState(() {});
  }

  Future<void> _saveOfflineData() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('pending_readings', json.encode(_pendingReadings));
    await prefs.setString('cached_barangays', json.encode(_cachedBarangays));
    await prefs.setString('cached_consumers', json.encode(_cachedConsumers));
    await prefs.setString('cached_rates', json.encode(_cachedRates));
  }

  Future<void> _autoDownloadIfOnline() async {
    if (_autoDownloading) return;
    try {
      final connectivity = await Connectivity().checkConnectivity();
      if (connectivity.contains(ConnectivityResult.none)) return;
      _autoDownloading = true;
      if (_pendingReadings.isNotEmpty) await _syncPending();
      await _downloadAllData(silent: true);
      _autoDownloading = false;
    } catch (_) {
      _autoDownloading = false;
    }
  }

  Future<void> _checkForUpdate({bool manual = false}) async {
    try {
      final resp = await http.get(
        Uri.parse('$apiBase/app/version'),
        headers: {'Accept': 'application/json'},
      ).timeout(const Duration(seconds: 10));
      if (resp.statusCode == 200) {
        final data = json.decode(resp.body);
        final serverBuild = data['build_number'] ?? 0;
        if (serverBuild > appBuildNumber && mounted) {
          _showUpdateDialog(data['version'] ?? '', data['download_url'] ?? '', data['release_notes'] ?? '');
        } else if (manual && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('You are on the latest version')));
        }
      }
    } catch (e) {
      if (manual && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not check for updates: $e')));
      }
    }
  }

  void _showUpdateDialog(String version, String downloadUrl, String notes) {
    showDialog(context: context, barrierDismissible: false, builder: (ctx) {
      double progress = 0;
      bool downloading = false;
      return StatefulBuilder(builder: (ctx, setDialogState) {
        return AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Row(children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(color: fbLightBlue, borderRadius: BorderRadius.circular(10)),
              child: const Icon(Icons.system_update, color: fbBlue, size: 24),
            ),
            const SizedBox(width: 12),
            const Text('Update Available', style: TextStyle(fontWeight: FontWeight.bold)),
          ]),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Version $version is available.', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
            const SizedBox(height: 8),
            if (notes.isNotEmpty) Text(notes, style: const TextStyle(color: fbSecondaryText, fontSize: 14)),
            if (downloading) ...[
              const SizedBox(height: 16),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(value: progress > 0 ? progress : null, color: fbBlue, backgroundColor: fbBg),
              ),
              const SizedBox(height: 8),
              Text(progress > 0 ? '${(progress * 100).toStringAsFixed(0)}% downloaded' : 'Starting download...',
                style: const TextStyle(color: fbSecondaryText, fontSize: 13)),
            ],
          ]),
          actions: downloading ? [] : [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Later', style: TextStyle(color: fbSecondaryText))),
            FilledButton.icon(
              onPressed: () async {
                setDialogState(() => downloading = true);
                try {
                  final dir = await getExternalStorageDirectory() ?? await getTemporaryDirectory();
                  final filePath = '${dir.path}/loboc-meter-reader.apk';
                  final file = File(filePath);

                  final request = http.Request('GET', Uri.parse(downloadUrl));
                  final streamedResp = await http.Client().send(request);
                  final totalBytes = streamedResp.contentLength ?? 0;
                  int receivedBytes = 0;

                  final sink = file.openWrite();
                  await for (final chunk in streamedResp.stream) {
                    sink.add(chunk);
                    receivedBytes += chunk.length;
                    if (totalBytes > 0) {
                      setDialogState(() => progress = receivedBytes / totalBytes);
                    }
                  }
                  await sink.close();

                  if (ctx.mounted) Navigator.pop(ctx);
                  await OpenFilex.open(filePath, type: 'application/vnd.android.package-archive');
                } catch (e) {
                  setDialogState(() => downloading = false);
                  if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Download failed: $e')));
                }
              },
              icon: const Icon(Icons.download),
              label: const Text('Update Now'),
            ),
          ],
        );
      });
    });
  }

  Future<void> _loadBarangays() async {
    setState(() => _loading = true);
    try {
      final resp = await _authGet('/reader/barangays');
      if (resp.statusCode == 200) {
        _barangays = json.decode(resp.body);
        _cachedBarangays = _barangays;
        await _saveOfflineData();
      }
    } catch (e) {
      _barangays = _cachedBarangays;
    }
    setState(() => _loading = false);
  }

  Future<void> _loadConsumers(Map<String, dynamic> barangay) async {
    setState(() { _selectedBarangay = barangay; _loading = true; });
    try {
      final resp = await _authGet('/reader/consumers/${barangay['id']}');
      if (resp.statusCode == 200) {
        _consumers = json.decode(resp.body);
        _cachedConsumers[barangay['id'].toString()] = _consumers;
        await _saveOfflineData();
      }
    } catch (e) {
      _consumers = _cachedConsumers[barangay['id'].toString()] ?? [];
    }
    _readingControllers.clear();
    for (var c in _consumers) {
      final key = '${c['id']}_$_readingDate';
      final existing = _pendingReadings[key];
      _readingControllers[c['id']] = TextEditingController(text: existing?.toString() ?? '');
    }
    setState(() => _loading = false);
  }

  final Map<int, String?> _readingErrors = {};

  void _saveReading(int consumerId, String value, dynamic lastReading) {
    final key = '${consumerId}_$_readingDate';
    if (value.trim().isNotEmpty) {
      final newVal = int.tryParse(value.trim());
      if (newVal != null && lastReading != null) {
        final prev = int.tryParse('$lastReading') ?? 0;
        if (newVal < prev) {
          _readingErrors[consumerId] = 'Must be >= $prev';
          _pendingReadings.remove(key);
          _saveOfflineData();
          setState(() {});
          return;
        }
      }
      _readingErrors.remove(consumerId);
      _pendingReadings[key] = newVal ?? value.trim();
    } else {
      _readingErrors.remove(consumerId);
      _pendingReadings.remove(key);
    }
    _saveOfflineData();
    setState(() {});
  }

  Future<void> _syncPending() async {
    if (_pendingReadings.isEmpty) return;
    setState(() => _syncStatus = 'Syncing...');
    final readings = <Map<String, dynamic>>[];
    for (var entry in _pendingReadings.entries) {
      final parts = entry.key.split('_');
      if (parts.length >= 2) {
        readings.add({
          'consumer_id': int.parse(parts[0]),
          'reading_date': parts.sublist(1).join('_'),
          'meter_reading': entry.value,
        });
      }
    }
    try {
      final resp = await _authPost('/reader/sync', {'readings': readings});
      if (resp.statusCode == 200) {
        final result = json.decode(resp.body);
        if (result['status'] == 'ok') {
          _pendingReadings.clear();
          await _saveOfflineData();
          setState(() => _syncStatus = 'Synced ${result['saved']} readings');
        } else {
          setState(() => _syncStatus = 'Sync error');
        }
      }
    } catch (e) {
      setState(() => _syncStatus = 'Offline - will retry');
    }
    Future.delayed(const Duration(seconds: 3), () {
      if (mounted) setState(() => _syncStatus = '');
    });
  }

  Future<void> _downloadAllData({bool silent = false}) async {
    if (!silent) setState(() => _loading = true);
    try {
      final bResp = await _authGet('/reader/barangays');
      if (bResp.statusCode == 200) {
        _cachedBarangays = json.decode(bResp.body);
        _barangays = _cachedBarangays;
        int totalConsumers = 0;
        for (var b in _cachedBarangays) {
          final cResp = await _authGet('/reader/consumers/${b['id']}');
          if (cResp.statusCode == 200) {
            final consumers = json.decode(cResp.body);
            _cachedConsumers[b['id'].toString()] = List<dynamic>.from(consumers);
            totalConsumers += consumers.length as int;
          }
        }
        try {
          final rResp = await _authGet('/rates');
          if (rResp.statusCode == 200) {
            _cachedRates = json.decode(rResp.body);
          }
        } catch (_) {}
        await _saveOfflineData();
        if (!silent && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Downloaded $totalConsumers consumers from ${_cachedBarangays.length} barangays')),
          );
        }
      }
    } catch (e) {
      if (!silent && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
      }
    }
    if (!silent) setState(() => _loading = false);
    if (silent && mounted) setState(() {});
  }

  Future<bool> _requestBtPermissions() async {
    Map<Permission, PermissionStatus> statuses = await [
      Permission.bluetoothConnect,
      Permission.bluetoothScan,
      Permission.locationWhenInUse,
    ].request();
    final allGranted = statuses.values.every((s) => s.isGranted);
    if (!allGranted && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Bluetooth permissions are required for printing')));
    }
    return allGranted;
  }

  Future<void> _scanBtDevices() async {
    try {
      final granted = await _requestBtPermissions();
      if (!granted) return;
      _btDevices = await PrintBluetoothThermal.pairedBluetooths;
      if (_btDevices.isEmpty && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No paired Bluetooth devices found. Pair your printer in phone Settings first.')));
      }
      setState(() {});
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Bluetooth error: $e')));
    }
  }

  Future<void> _connectPrinter(BluetoothInfo device) async {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Connecting to ${device.name}...'), duration: const Duration(seconds: 2)));
    try {
      try { await PrintBluetoothThermal.disconnect; } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 500));

      final connected = await PrintBluetoothThermal.connect(macPrinterAddress: device.macAdress);
      if (connected) {
        await Future.delayed(const Duration(milliseconds: 500));
        final status = await PrintBluetoothThermal.connectionStatus;
        if (status) {
          setState(() { _selectedDevice = device; _btConnected = true; });
          if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Connected to ${device.name}')));
        } else {
          setState(() { _btConnected = false; _selectedDevice = null; });
          if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Connection dropped. Try again.')));
        }
      } else {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Failed to connect. Make sure printer is ON and paired.')));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Connection error: $e')));
    }
  }

  Future<void> _disconnectPrinter() async {
    try {
      await PrintBluetoothThermal.disconnect;
      setState(() { _btConnected = false; _selectedDevice = null; });
    } catch (_) {}
  }

  String _padRight(String text, int width) => text.length >= width ? text : text + ' ' * (width - text.length);
  String _padLeft(String text, int width) => text.length >= width ? text : ' ' * (width - text.length) + text;
  String _leftRight(String left, String right, {int width = 32}) {
    final gap = width - left.length - right.length;
    return left + (gap > 0 ? ' ' * gap : ' ') + right;
  }

  double _calculateBill(int consumption, String consumerType) {
    final rates = _cachedRates
        .where((r) => r['consumer_type'] == consumerType)
        .toList()
      ..sort((a, b) => (a['min_cu_m'] as num).compareTo(b['min_cu_m'] as num));
    if (rates.isEmpty) return 0;

    final minimum = double.tryParse('${rates[0]['rate']}') ?? 0;
    final tier2Rate = rates.length > 1 ? (double.tryParse('${rates[1]['rate']}') ?? 0) : 0;
    final tier3Rate = rates.length > 2 ? (double.tryParse('${rates[2]['rate']}') ?? 0) : 0;

    if (consumption <= 10) return minimum;
    if (consumption <= 15) return minimum + (consumption - 10) * tier2Rate;
    return minimum + 5 * tier2Rate + (consumption - 15) * tier3Rate;
  }

  Future<void> _printReceipt(Map<String, dynamic> consumer, dynamic reading) async {
    if (!_btConnected) {
      _showPrinterDialog(consumer, reading);
      return;
    }
    try {
      final status = await PrintBluetoothThermal.connectionStatus;
      if (!status) {
        setState(() { _btConnected = false; _selectedDevice = null; });
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Printer disconnected. Please reconnect.')));
        _showPrinterDialog(consumer, reading);
        return;
      }
    } catch (_) {}

    try {
      final now = DateTime.now();
      final dateStr = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

      List<int> bytes = [];
      bytes += [27, 64];
      bytes += [27, 97, 1];
      bytes += [27, 33, 16];
      bytes += 'LOBOC MUNICIPAL\n'.codeUnits;
      bytes += 'WATERWORKS\n'.codeUnits;
      bytes += [27, 33, 0];
      bytes += 'Meter Reading Receipt\n'.codeUnits;
      bytes += [27, 97, 0];
      bytes += '--------------------------------\n'.codeUnits;
      bytes += '${_leftRight('Date:', dateStr)}\n'.codeUnits;
      bytes += '${_leftRight('Name:', consumer['name'] ?? '')}\n'.codeUnits;
      bytes += '${_leftRight('Account:', consumer['account_code'] ?? '')}\n'.codeUnits;
      bytes += '--------------------------------\n'.codeUnits;
      if (consumer['last_reading'] != null) {
        bytes += '${_leftRight('Prev Reading:', '${consumer['last_reading']}')}\n'.codeUnits;
        bytes += '${_leftRight('Prev Date:', '${consumer['last_reading_date']}')}\n'.codeUnits;
      }
      bytes += '${_leftRight('New Reading:', '$reading')}\n'.codeUnits;
      bytes += '${_leftRight('Reading Date:', _readingDate)}\n'.codeUnits;
      if (consumer['last_reading'] != null) {
        final prev = int.tryParse('${consumer['last_reading']}') ?? 0;
        final curr = int.tryParse('$reading') ?? 0;
        final usage = curr - prev;
        bytes += '--------------------------------\n'.codeUnits;
        bytes += '${_leftRight('Usage (cu.m.):', '$usage')}\n'.codeUnits;
        final consumerType = consumer['consumer_type'] ?? 'Residential';
        final billAmount = _calculateBill(usage, consumerType);
        bytes += '${_leftRight('Type:', consumerType)}\n'.codeUnits;
        bytes += '--------------------------------\n'.codeUnits;
        bytes += [27, 33, 16];
        bytes += '${_leftRight('AMOUNT DUE:', 'P ${billAmount.toStringAsFixed(2)}')}\n'.codeUnits;
        bytes += [27, 33, 0];
      }
      bytes += '--------------------------------\n'.codeUnits;
      bytes += [27, 97, 1];
      bytes += 'Thank you!\n'.codeUnits;
      bytes += '\n\n\n'.codeUnits;

      final result = await PrintBluetoothThermal.writeBytes(bytes);
      if (result && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Receipt printed')));
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Print may have failed. Check printer.')));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Print error: $e')));
    }
  }

  void _showPrinterDialog(Map<String, dynamic> consumer, dynamic reading) {
    _scanBtDevices();
    showDialog(context: context, builder: (ctx) => StatefulBuilder(builder: (ctx, setDialogState) {
      return AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Connect Printer', style: TextStyle(fontWeight: FontWeight.bold)),
        content: SizedBox(width: double.maxFinite, child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (_btDevices.isEmpty)
            Padding(padding: const EdgeInsets.all(16), child: Column(children: [
              Icon(Icons.bluetooth_disabled, size: 40, color: Colors.grey[400]),
              const SizedBox(height: 12),
              const Text('No paired Bluetooth devices found.\nPlease pair your RPP02N in Settings first.', textAlign: TextAlign.center, style: TextStyle(color: fbSecondaryText)),
            ]))
          else
            ...(_btDevices.map((d) => Container(
              margin: const EdgeInsets.only(bottom: 8),
              decoration: BoxDecoration(border: Border.all(color: fbDivider), borderRadius: BorderRadius.circular(10)),
              child: ListTile(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                leading: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(color: fbLightBlue, borderRadius: BorderRadius.circular(8)),
                  child: const Icon(Icons.print, color: fbBlue, size: 20),
                ),
                title: Text(d.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text(d.macAdress, style: const TextStyle(color: fbSecondaryText, fontSize: 12)),
                onTap: () async {
                  Navigator.pop(ctx);
                  await _connectPrinter(d);
                  if (_btConnected) _printReceipt(consumer, reading);
                },
              ),
            ))),
        ])),
        actions: [
          TextButton(onPressed: () { _scanBtDevices(); setDialogState(() {}); }, child: const Text('Refresh', style: TextStyle(color: fbBlue))),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel', style: TextStyle(color: fbSecondaryText))),
        ],
      );
    }));
  }

  Future<void> _logout() async {
    try { await _authPost('/auth/logout', {}); } catch (_) {}
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('auth_token');
    await prefs.remove('auth_user');
    widget.onLogout();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Row(children: [
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(color: fbBlue, borderRadius: BorderRadius.circular(8)),
            child: const Icon(Icons.water_drop, color: Colors.white, size: 20),
          ),
          const SizedBox(width: 10),
          const Text('Meter Reader', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 20, color: fbDarkText)),
        ]),
        leading: _selectedBarangay != null && _currentTab == 0
            ? IconButton(icon: const Icon(Icons.arrow_back, color: fbDarkText),
                onPressed: () => setState(() { _selectedBarangay = null; _consumers = []; _searchCtrl.clear(); }))
            : null,
        actions: [
          if (_syncStatus.isNotEmpty)
            Padding(padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Center(child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(color: fbLightBlue, borderRadius: BorderRadius.circular(12)),
                child: Text(_syncStatus, style: const TextStyle(fontSize: 12, color: fbBlue, fontWeight: FontWeight.w600)),
              ))),
          if (_pendingReadings.isNotEmpty)
            Padding(padding: const EdgeInsets.only(right: 4),
              child: Badge(
                label: Text('${_pendingReadings.length}'),
                backgroundColor: const Color(0xFFFA383E),
                child: IconButton(icon: const Icon(Icons.sync, color: fbBlue), onPressed: _syncPending, tooltip: 'Sync now'),
              )),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(0.5),
          child: Container(height: 0.5, color: fbDivider),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: fbBlue))
          : _buildBody(),
      bottomNavigationBar: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(height: 0.5, color: fbDivider),
        NavigationBar(
          height: 65,
          selectedIndex: _currentTab,
          onDestinationSelected: (i) => setState(() => _currentTab = i),
          destinations: [
            const NavigationDestination(icon: Icon(Icons.water_drop_outlined), selectedIcon: Icon(Icons.water_drop), label: 'Readings'),
            NavigationDestination(
              icon: Badge(isLabelVisible: _pendingReadings.isNotEmpty, label: Text('${_pendingReadings.length}'),
                backgroundColor: const Color(0xFFFA383E),
                child: const Icon(Icons.pending_actions_outlined)),
              selectedIcon: Badge(isLabelVisible: _pendingReadings.isNotEmpty, label: Text('${_pendingReadings.length}'),
                backgroundColor: const Color(0xFFFA383E),
                child: const Icon(Icons.pending_actions)),
              label: 'Pending',
            ),
            const NavigationDestination(icon: Icon(Icons.menu), selectedIcon: Icon(Icons.menu), label: 'Menu'),
          ],
        ),
      ]),
    );
  }

  Widget _buildBody() {
    switch (_currentTab) {
      case 0: return _selectedBarangay != null ? _buildConsumerList() : _buildBarangayList();
      case 1: return _buildPendingList();
      case 2: return _buildSettings();
      default: return const SizedBox();
    }
  }

  Widget _buildBarangayList() {
    return Column(children: [
      // Facebook-style story/header section
      Container(
        width: double.infinity, padding: const EdgeInsets.all(16),
        color: Colors.white,
        child: Row(children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: fbLightBlue, borderRadius: BorderRadius.circular(12)),
            child: const Icon(Icons.calendar_today, size: 24, color: fbBlue),
          ),
          const SizedBox(width: 14),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_readingDate, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17, color: fbDarkText)),
            const SizedBox(height: 2),
            Text('${_pendingReadings.length} pending readings', style: const TextStyle(color: fbSecondaryText, fontSize: 14)),
          ])),
          if (_pendingReadings.isNotEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(color: const Color(0xFFFA383E), borderRadius: BorderRadius.circular(16)),
              child: Text('${_pendingReadings.length}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13)),
            ),
        ]),
      ),
      const SizedBox(height: 8),
      // Section header
      Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
        color: Colors.white,
        child: const Text('Select Barangay', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17, color: fbDarkText)),
      ),
      const SizedBox(height: 1),
      Expanded(
        child: ListView.builder(
          padding: const EdgeInsets.only(top: 2),
          itemCount: _barangays.length,
          itemBuilder: (context, index) {
            final b = _barangays[index];
            final cached = _cachedConsumers[b['id'].toString()];
            return Container(
              color: Colors.white,
              child: Column(children: [
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  leading: Container(
                    width: 44, height: 44,
                    decoration: BoxDecoration(color: fbLightBlue, borderRadius: BorderRadius.circular(12)),
                    child: const Icon(Icons.location_on, color: fbBlue, size: 22),
                  ),
                  title: Text(b['name'], style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16, color: fbDarkText)),
                  subtitle: cached != null
                      ? Text('${cached.length} consumers', style: const TextStyle(color: fbSecondaryText, fontSize: 13))
                      : null,
                  trailing: const Icon(Icons.chevron_right, color: fbSecondaryText),
                  onTap: () => _loadConsumers(b),
                ),
                if (index < _barangays.length - 1)
                  const Padding(padding: EdgeInsets.only(left: 76), child: Divider()),
              ]),
            );
          },
        ),
      ),
    ]);
  }

  Widget _buildConsumerList() {
    final search = _searchCtrl.text.toLowerCase();
    final filtered = search.isEmpty ? _consumers
        : _consumers.where((c) => c['name'].toString().toLowerCase().contains(search) || c['account_code'].toString().toLowerCase().contains(search)).toList();
    final readCount = _consumers.where((c) => _pendingReadings.containsKey('${c['id']}_$_readingDate')).length;

    return Column(children: [
      // Header
      Container(
        padding: const EdgeInsets.all(16),
        color: Colors.white,
        child: Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_selectedBarangay?['name'] ?? '', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: fbDarkText)),
            const SizedBox(height: 4),
            Row(children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(color: fbLightBlue, borderRadius: BorderRadius.circular(10)),
                child: Text('$readCount / ${_consumers.length} read', style: const TextStyle(color: fbBlue, fontSize: 13, fontWeight: FontWeight.w600)),
              ),
              const SizedBox(width: 8),
              Text(_readingDate, style: const TextStyle(color: fbSecondaryText, fontSize: 13)),
            ]),
          ])),
          if (readCount > 0)
            FilledButton.icon(onPressed: _syncPending, icon: const Icon(Icons.sync, size: 18), label: const Text('Sync')),
        ]),
      ),
      // Facebook-style search bar
      Container(
        color: Colors.white,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: Container(
          decoration: BoxDecoration(color: fbBg, borderRadius: BorderRadius.circular(20)),
          child: TextField(
            controller: _searchCtrl,
            decoration: const InputDecoration(
              hintText: 'Search consumers...',
              hintStyle: TextStyle(color: fbSecondaryText),
              prefixIcon: Icon(Icons.search, color: fbSecondaryText),
              border: InputBorder.none,
              contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            ),
            onChanged: (_) => setState(() {}),
          ),
        ),
      ),
      const SizedBox(height: 4),
      Expanded(
        child: ListView.builder(
          padding: const EdgeInsets.only(bottom: 8),
          itemCount: filtered.length,
          itemBuilder: (context, index) {
            final c = filtered[index];
            final key = '${c['id']}_$_readingDate';
            final hasReading = _pendingReadings.containsKey(key);
            return Container(
              margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: hasReading ? Border.all(color: fbBlue.withValues(alpha: 0.3), width: 1.5) : null,
              ),
              child: Padding(padding: const EdgeInsets.all(12),
                child: Row(children: [
                  // Status indicator
                  Container(
                    width: 40, height: 40,
                    decoration: BoxDecoration(
                      color: hasReading ? fbBlue : fbBg,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Icon(
                      hasReading ? Icons.check : Icons.speed,
                      color: hasReading ? Colors.white : fbSecondaryText,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(flex: 3, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(c['name'], style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15, color: fbDarkText)),
                    const SizedBox(height: 2),
                    Text(c['account_code'], style: const TextStyle(color: fbSecondaryText, fontSize: 13)),
                    if (c['last_reading'] != null)
                      Padding(padding: const EdgeInsets.only(top: 4),
                        child: Text('Last: ${c['last_reading']}  |  ${c['last_reading_date']}',
                          style: const TextStyle(color: fbSecondaryText, fontSize: 12)),
                      ),
                  ])),
                  const SizedBox(width: 8),
                  Column(children: [
                    SizedBox(width: 90, child: TextField(
                      controller: _readingControllers[c['id']],
                      decoration: InputDecoration(
                        hintText: 'Reading',
                        hintStyle: const TextStyle(color: fbSecondaryText, fontSize: 14),
                        filled: true,
                        fillColor: _readingErrors.containsKey(c['id']) ? const Color(0xFFFFE8E8) : (hasReading ? fbLightBlue : fbBg),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10),
                          borderSide: _readingErrors.containsKey(c['id']) ? const BorderSide(color: Color(0xFFFA383E), width: 1.5) : BorderSide.none),
                        isDense: true, contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                        suffixIcon: hasReading ? const Icon(Icons.check_circle, color: fbBlue, size: 18) : null,
                      ),
                      keyboardType: TextInputType.number, textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: fbDarkText),
                      onChanged: (v) => _saveReading(c['id'], v, c['last_reading']),
                    )),
                    if (_readingErrors.containsKey(c['id']))
                      Padding(padding: const EdgeInsets.only(top: 2),
                        child: Text(_readingErrors[c['id']]!, style: const TextStyle(color: Color(0xFFFA383E), fontSize: 10, fontWeight: FontWeight.w600))),
                    if (hasReading)
                      Padding(padding: const EdgeInsets.only(top: 6),
                        child: SizedBox(width: 90, height: 30,
                          child: TextButton.icon(
                            onPressed: () => _printReceipt(Map<String, dynamic>.from(c), _pendingReadings[key]),
                            icon: const Icon(Icons.print, size: 14),
                            label: const Text('Print', style: TextStyle(fontSize: 12)),
                            style: TextButton.styleFrom(
                              foregroundColor: fbBlue,
                              padding: EdgeInsets.zero,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                              backgroundColor: fbLightBlue,
                            ),
                          ))),
                  ]),
                ])),
            );
          },
        ),
      ),
    ]);
  }

  Widget _buildPendingList() {
    if (_pendingReadings.isEmpty) {
      return Center(child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(color: fbBg, shape: BoxShape.circle),
          child: Icon(Icons.check_circle_outline, size: 56, color: Colors.grey[400]),
        ),
        const SizedBox(height: 16),
        const Text('No pending readings', style: TextStyle(color: fbSecondaryText, fontSize: 17, fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        const Text('All readings have been synced', style: TextStyle(color: fbSecondaryText, fontSize: 14)),
      ]));
    }
    final entries = _pendingReadings.entries.toList();
    final grouped = <String, List<MapEntry<String, dynamic>>>{};
    for (var entry in entries) {
      final parts = entry.key.split('_');
      final date = parts.length >= 2 ? parts.sublist(1).join('-') : 'Unknown';
      grouped.putIfAbsent(date, () => []).add(entry);
    }
    return Column(children: [
      Container(
        padding: const EdgeInsets.all(16),
        color: Colors.white,
        child: Row(children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: const Color(0xFFFFF3E0), borderRadius: BorderRadius.circular(12)),
            child: const Icon(Icons.pending_actions, color: Color(0xFFE65100), size: 24),
          ),
          const SizedBox(width: 14),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${entries.length} pending readings', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17, color: fbDarkText)),
            const Text('Tap sync to upload', style: TextStyle(color: fbSecondaryText, fontSize: 14)),
          ])),
          FilledButton.icon(onPressed: _syncPending, icon: const Icon(Icons.sync, size: 18), label: const Text('Sync')),
        ]),
      ),
      const SizedBox(height: 8),
      Expanded(child: ListView(
        children: grouped.entries.map((dateGroup) {
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
              child: Text(dateGroup.key, style: const TextStyle(fontWeight: FontWeight.bold, color: fbSecondaryText, fontSize: 14))),
            ...dateGroup.value.map((entry) {
              final parts = entry.key.split('_');
              final consumerId = parts[0];
              String consumerName = 'Consumer #$consumerId';
              for (var consumers in _cachedConsumers.values) {
                for (var c in consumers) {
                  if (c['id'].toString() == consumerId) { consumerName = c['name']; break; }
                }
              }
              return Container(
                margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
                child: ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                  leading: Container(
                    width: 40, height: 40,
                    decoration: BoxDecoration(color: fbLightBlue, borderRadius: BorderRadius.circular(10)),
                    child: const Icon(Icons.speed, color: fbBlue, size: 20),
                  ),
                  title: Text(consumerName, style: const TextStyle(fontWeight: FontWeight.w600, color: fbDarkText)),
                  trailing: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(color: fbLightBlue, borderRadius: BorderRadius.circular(16)),
                    child: Text('${entry.value}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: fbBlue)),
                  ),
                ),
              );
            }),
          ]);
        }).toList(),
      )),
    ]);
  }

  Widget _buildSettings() {
    return ListView(padding: const EdgeInsets.all(12), children: [
      // User profile card - Facebook style
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
        child: Row(children: [
          Container(
            width: 52, height: 52,
            decoration: BoxDecoration(
              gradient: const LinearGradient(colors: [fbBlue, Color(0xFF42B4E6)]),
              borderRadius: BorderRadius.circular(26),
            ),
            child: Center(child: Text((_userName ?? 'U')[0].toUpperCase(), style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold))),
          ),
          const SizedBox(width: 14),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_userName ?? 'User', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17, color: fbDarkText)),
            const SizedBox(height: 2),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(color: fbLightBlue, borderRadius: BorderRadius.circular(8)),
              child: Text(_userRole ?? '', style: const TextStyle(color: fbBlue, fontSize: 13, fontWeight: FontWeight.w600)),
            ),
          ])),
          TextButton.icon(
            onPressed: _logout,
            icon: const Icon(Icons.logout, size: 18),
            label: const Text('Log out'),
            style: TextButton.styleFrom(foregroundColor: const Color(0xFFFA383E)),
          ),
        ]),
      ),
      const SizedBox(height: 12),

      // Settings sections - Facebook menu style
      _buildSettingsSection('Reading Date', [
        _buildSettingsTile(
          Icons.calendar_today, 'Current Date', _readingDate,
          trailing: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(color: fbLightBlue, borderRadius: BorderRadius.circular(8)),
            child: const Text('Change', style: TextStyle(color: fbBlue, fontWeight: FontWeight.w600, fontSize: 13)),
          ),
          onTap: () async {
            final date = await showDatePicker(context: context, initialDate: DateTime.now(), firstDate: DateTime(2020), lastDate: DateTime.now().add(const Duration(days: 30)));
            if (date != null) setState(() => _readingDate = '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}');
          },
        ),
      ]),
      const SizedBox(height: 12),

      _buildSettingsSection('Offline Data', [
        _buildSettingsTile(Icons.location_on, 'Cached barangays', '${_cachedBarangays.length}'),
        _buildSettingsTile(Icons.people, 'Cached consumer lists', '${_cachedConsumers.length}'),
        _buildSettingsTile(Icons.pending_actions, 'Pending readings', '${_pendingReadings.length}'),
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: SizedBox(width: double.infinity, child: FilledButton.icon(
            onPressed: () => _downloadAllData(),
            icon: const Icon(Icons.download, size: 18),
            label: const Text('Download All Data'),
          ))),
      ], subtitle: 'Auto-syncs every 2 min, auto-downloads every 10 min'),
      const SizedBox(height: 12),

      _buildSettingsSection('Bluetooth Printer', [
        if (_btConnected && _selectedDevice != null)
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFFF0FFF0),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: fbGreen.withValues(alpha: 0.3)),
            ),
            child: Row(children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(8)),
                child: const Icon(Icons.print, color: fbGreen, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(_selectedDevice!.name, style: const TextStyle(fontWeight: FontWeight.w600, color: fbDarkText)),
                const Text('Connected', style: TextStyle(color: fbGreen, fontSize: 13, fontWeight: FontWeight.w600)),
              ])),
              TextButton(
                onPressed: _disconnectPrinter,
                child: const Text('Disconnect', style: TextStyle(color: fbSecondaryText)),
              ),
            ]),
          )
        else
          Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: SizedBox(width: double.infinity, child: OutlinedButton.icon(
              onPressed: () {
                _scanBtDevices();
                showDialog(context: context, builder: (ctx) => StatefulBuilder(builder: (ctx, setDialogState) {
                  return AlertDialog(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    title: const Text('Select Printer', style: TextStyle(fontWeight: FontWeight.bold)),
                    content: SizedBox(width: double.maxFinite, child: Column(mainAxisSize: MainAxisSize.min, children: [
                      if (_btDevices.isEmpty)
                        Padding(padding: const EdgeInsets.all(16), child: Column(children: [
                          Icon(Icons.bluetooth_disabled, size: 40, color: Colors.grey[400]),
                          const SizedBox(height: 12),
                          const Text('No paired devices.\nPair your RPP02N in phone Settings first.', textAlign: TextAlign.center, style: TextStyle(color: fbSecondaryText)),
                        ]))
                      else
                        ...(_btDevices.map((d) => Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          decoration: BoxDecoration(border: Border.all(color: fbDivider), borderRadius: BorderRadius.circular(10)),
                          child: ListTile(
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            leading: Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(color: fbLightBlue, borderRadius: BorderRadius.circular(8)),
                              child: const Icon(Icons.bluetooth, color: fbBlue, size: 20),
                            ),
                            title: Text(d.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                            subtitle: Text(d.macAdress, style: const TextStyle(color: fbSecondaryText, fontSize: 12)),
                            onTap: () { Navigator.pop(ctx); _connectPrinter(d); },
                          ),
                        ))),
                    ])),
                    actions: [
                      TextButton(onPressed: () { _scanBtDevices(); setDialogState(() {}); }, child: const Text('Refresh', style: TextStyle(color: fbBlue))),
                      TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel', style: TextStyle(color: fbSecondaryText))),
                    ],
                  );
                }));
              },
              icon: const Icon(Icons.bluetooth, size: 18),
              label: const Text('Connect Printer'),
            ))),
      ], subtitle: 'Connect to RPP02N or compatible thermal printer'),
      const SizedBox(height: 12),

      _buildSettingsSection('About', [
        _buildSettingsTile(Icons.info_outline, 'App', 'v$appVersion (build $appBuildNumber)'),
        _buildSettingsTile(Icons.business, 'Loboc Municipal Waterworks', ''),
        _buildSettingsTile(Icons.dns_outlined, 'Server', apiBase),
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: SizedBox(width: double.infinity, child: OutlinedButton.icon(
            onPressed: () => _checkForUpdate(manual: true),
            icon: const Icon(Icons.system_update, size: 18),
            label: const Text('Check for Updates'),
          ))),
      ]),
    ]);
  }

  Widget _buildSettingsSection(String title, List<Widget> children, {String? subtitle}) {
    return Container(
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
          child: Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17, color: fbDarkText))),
        if (subtitle != null)
          Padding(padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
            child: Text(subtitle, style: const TextStyle(color: fbSecondaryText, fontSize: 13))),
        const SizedBox(height: 4),
        ...children,
      ]),
    );
  }

  Widget _buildSettingsTile(IconData icon, String label, String value, {Widget? trailing, VoidCallback? onTap}) {
    return ListTile(
      dense: true,
      leading: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(color: fbBg, borderRadius: BorderRadius.circular(8)),
        child: Icon(icon, size: 20, color: fbSecondaryText),
      ),
      title: Text(label, style: const TextStyle(fontSize: 15, color: fbDarkText)),
      trailing: trailing ?? (value.isNotEmpty ? Text(value, style: const TextStyle(fontWeight: FontWeight.w600, color: fbSecondaryText)) : null),
      onTap: onTap,
    );
  }
}
