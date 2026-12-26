import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The app's colors for light and dark mode (dark: same palette as the website's theme.js).
/// In a State use `colors.card` etc.; elsewhere `AppColors.of(context)`.
class AppColors extends ThemeExtension<AppColors> {
  final Color blue, bg, card, text, secondary, divider, green, lightBlue;
  /// Text/icon color with its background: errors and money owed, warnings, done.
  final Color red, redBg, amber, amberBg, greenText, greenBg;
  final Color faint, snack;

  const AppColors({
    required this.blue, required this.bg, required this.card, required this.text, required this.secondary,
    required this.divider, required this.green, required this.lightBlue, required this.red, required this.redBg,
    required this.amber, required this.amberBg, required this.greenText, required this.greenBg,
    required this.faint, required this.snack,
  });

  static const light = AppColors(
    blue: Color(0xFF1877F2), bg: Color(0xFFF0F2F5), card: Colors.white, text: Color(0xFF1C1E21),
    secondary: Color(0xFF65676B), divider: Color(0xFFCED0D4), green: Color(0xFF42B72A), lightBlue: Color(0xFFE7F3FF),
    red: Color(0xFFD93025), redBg: Color(0xFFFFE8E8), amber: Color(0xFFB06000), amberBg: Color(0xFFFFF3E0),
    greenText: Color(0xFF137333), greenBg: Color(0xFFE6F4EA), faint: Color(0xFFBDBDBD), snack: Color(0xFF1C1E21),
  );

  static const dark = AppColors(
    blue: Color(0xFF2D88FF), bg: Color(0xFF18191A), card: Color(0xFF242526), text: Color(0xFFE4E6EB),
    secondary: Color(0xFFB0B3B8), divider: Color(0xFF3E4042), green: Color(0xFF42B72A), lightBlue: Color(0xFF263951),
    red: Color(0xFFFF6B6B), redBg: Color(0xFF3A1A1A), amber: Color(0xFFFFB74D), amberBg: Color(0xFF3A2A1A),
    greenText: Color(0xFF6BCB5F), greenBg: Color(0xFF1D3A1A), faint: Color(0xFF6A6D72), snack: Color(0xFF3A3B3C),
  );

  static AppColors of(BuildContext context) => Theme.of(context).extension<AppColors>() ?? light;

  @override
  AppColors copyWith() => this;

  @override
  AppColors lerp(AppColors? other, double t) => other == null || t < 0.5 ? this : other;
}

extension StateColors on State {
  AppColors get colors => AppColors.of(context);
}

/// An on/off choice in the Menu tab, kept on the phone. Off until the reader switches it on.
class PhoneSetting {
  final String prefsKey;
  final ValueNotifier<bool> on = ValueNotifier(false);
  PhoneSetting(this.prefsKey);

  /// Read the saved choice; call before the first frame.
  Future<void> load() async {
    try {
      on.value = (await SharedPreferences.getInstance()).getBool(prefsKey) ?? false;
    } catch (_) {}
  }

  Future<void> set(bool value) async {
    on.value = value;
    try {
      await (await SharedPreferences.getInstance()).setBool(prefsKey, value);
    } catch (_) {}
  }
}

final darkMode = PhoneSetting('dark_mode');

/// The Current bill card (Print bill) on the reading screen.
final showCurrentBill = PhoneSetting('show_current_bill');

/// Status bar icons that can be read on the app's background.
SystemUiOverlayStyle overlayStyle(bool dark) => SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
      statusBarBrightness: dark ? Brightness.dark : Brightness.light,
    );

ThemeData appTheme({required bool dark}) {
  final c = dark ? AppColors.dark : AppColors.light;
  return ThemeData(
    useMaterial3: true,
    brightness: dark ? Brightness.dark : Brightness.light,
    extensions: [c],
    scaffoldBackgroundColor: c.bg,
    colorSchemeSeed: AppColors.light.blue,
    appBarTheme: AppBarTheme(
      backgroundColor: c.card,
      foregroundColor: c.text,
      elevation: 0,
      scrolledUnderElevation: 1,
      shadowColor: Colors.black26,
      systemOverlayStyle: overlayStyle(dark),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: c.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      margin: const EdgeInsets.symmetric(horizontal: 0, vertical: 0),
    ),
    dialogTheme: dark ? DialogThemeData(backgroundColor: c.card) : null,
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: c.blue,
        foregroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: c.blue,
        side: BorderSide(color: c.divider),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: c.card,
      elevation: 0,
      indicatorColor: c.lightBlue,
      labelTextStyle: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected)
          ? TextStyle(color: c.blue, fontWeight: FontWeight.w600, fontSize: 12)
          : TextStyle(color: c.secondary, fontSize: 12)),
      iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(color: states.contains(WidgetState.selected) ? c.blue : c.secondary)),
    ),
    badgeTheme: const BadgeThemeData(textColor: Colors.white),
    dividerTheme: DividerThemeData(color: c.divider, thickness: 0.5, space: 0),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: c.snack,
      contentTextStyle: dark ? TextStyle(color: c.text, fontSize: 14) : null,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    ),
  );
}
