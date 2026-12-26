import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meter_reader/consumer_card.dart';
import 'package:meter_reader/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('light until switched; the choice is kept on the phone', () async {
    SharedPreferences.setMockInitialValues({});
    await darkMode.load();
    expect(darkMode.on.value, isFalse);
    await darkMode.set(true);
    darkMode.on.value = false; // app closed and opened again
    await darkMode.load();
    expect(darkMode.on.value, isTrue);
    await darkMode.set(false);
    await darkMode.load();
    expect(darkMode.on.value, isFalse);
  });

  test('the current bill is hidden until switched on; each switch is kept by itself', () async {
    SharedPreferences.setMockInitialValues({});
    await showCurrentBill.load();
    expect(showCurrentBill.on.value, isFalse);
    await showCurrentBill.set(true);
    showCurrentBill.on.value = false;
    await showCurrentBill.load();
    await darkMode.load();
    expect([showCurrentBill.on.value, darkMode.on.value], [true, false]);
  });

  double contrast(Color a, Color b) {
    final x = a.computeLuminance() + 0.05, y = b.computeLuminance() + 0.05;
    return x > y ? x / y : y / x;
  }

  test('text can be read on its background in both modes', () {
    for (final c in [AppColors.light, AppColors.dark]) {
      final pairs = {
        'text/card': (c.text, c.card), 'text/bg': (c.text, c.bg), 'text/lightBlue': (c.text, c.lightBlue),
        'secondary/card': (c.secondary, c.card), 'secondary/bg': (c.secondary, c.bg), 'red/card': (c.red, c.card),
        'red/redBg': (c.red, c.redBg), 'amber/amberBg': (c.amber, c.amberBg), 'greenText/greenBg': (c.greenText, c.greenBg),
        'blue/card': (c.blue, c.card),
      };
      pairs.forEach((name, p) => expect(contrast(p.$1, p.$2), greaterThan(3.8),
          reason: '$name in ${c == AppColors.dark ? 'dark' : 'light'}'));
    }
  });

  testWidgets('screens follow the switch', (t) async {
    Color cardColor() => ((t.widget<Container>(find.descendant(of: find.byType(ConsumerCard), matching: find.byType(Container)).first)
        .decoration) as BoxDecoration).color!;
    Widget app(bool dark) => MaterialApp(
      theme: appTheme(dark: false), darkTheme: appTheme(dark: true), themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: Scaffold(body: ConsumerCard(consumer: const {'name': 'A', 'account_code': 'B', 'balance': 5}, reading: null, sent: false, onTap: () {}, onPrint: () {})));
    await t.pumpWidget(app(false));
    expect(cardColor(), AppColors.light.card);
    await t.pumpWidget(app(true));
    await t.pumpAndSettle();
    expect(cardColor(), AppColors.dark.card);
  });
}
