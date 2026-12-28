import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meter_reader/billing.dart';
import 'package:meter_reader/location.dart';
import 'package:meter_reader/reading_screen.dart';

/// Rates as /reader/rates sends them (live values, 2026-12).
final rates = [
  {'consumer_type': 'Residential', 'tier': 'Minimum', 'min_cu_m': 1, 'max_cu_m': 10, 'rate': '80.00'},
  {'consumer_type': 'Residential', 'tier': 'Tier2', 'min_cu_m': 11, 'max_cu_m': 15, 'rate': '8.00'},
  {'consumer_type': 'Residential', 'tier': 'Tier3', 'min_cu_m': 16, 'max_cu_m': null, 'rate': '8.50'},
  {'consumer_type': 'Commercial', 'tier': 'Tier3', 'min_cu_m': 16, 'max_cu_m': null, 'rate': '10.50'},
  {'consumer_type': 'Commercial', 'tier': 'Minimum', 'min_cu_m': 1, 'max_cu_m': 10, 'rate': '100.00'},
  {'consumer_type': 'Commercial', 'tier': 'Tier2', 'min_cu_m': 11, 'max_cu_m': 15, 'rate': '10.00'},
];

BillPreview bill(String typed, {dynamic prev = 2000, String type = 'Residential', dynamic balance = 2129, dynamic last = 30, List<dynamic>? r}) =>
    BillPreview.compute(typed: typed, previousReading: prev, consumerType: type, rates: r ?? rates, balance: balance, lastConsumption: last);

/// Location on, no position: saving goes on without waiting.
class NoGps extends LocationTracker {
  @override
  Future<void> start({bool ask = true}) async {}
  @override
  Future<Map<String, dynamic>> capture() async => {'status': 'no_signal'};
}

void main() {
  group('due date (same as the office system: the 20th of the next month)', () {
    test('a reading is billed under its month, due the 20th of the next', () {
      expect(dueDateFor('2026-11-30'), DateTime(2026, 12, 20));
      expect(dueDateFor('2026-12-21'), DateTime(2027, 1, 20)); // December rolls into January
      expect(dueDateFor('2027-01-31'), DateTime(2027, 2, 20));
      expect(dueDateFor(''), isNull);
      expect(dueDateFor('not a date'), isNull);
    });
    test('printed as month day, year', () {
      expect(dateText(DateTime(2027, 1, 20)), 'Jan 20, 2027');
      expect(dateText(DateTime(2026, 12, 20)), 'Dec 20, 2026');
    });
  });

  group('water charge (same as the office system)', () {
    final res = RateTiers.of(rates, 'Residential')!;
    final com = RateTiers.of(rates, 'Commercial')!; // listed out of order on purpose
    test('tiers', () {
      expect(waterCharge(0, res), 0);
      expect(waterCharge(1, res), 80);
      expect(waterCharge(10, res), 80);
      expect(waterCharge(15, res), 120);
      expect(waterCharge(36, res), 298.5); // REQUIERME, JOSE on the office sheet
      expect(waterCharge(36, com), 370.5);
      expect(waterCharge(13, com), 130); // TOLEDO, SERAPION
    });
    test('breakdown', () {
      expect(chargeBreakdown(36, res), 'Minimum 80.00 + 5 x 8.00 + 21 x 8.50');
      expect(chargeBreakdown(12, res), 'Minimum 80.00 + 2 x 8.00');
      expect(chargeBreakdown(0, res), 'No water used');
    });
    test('money', () {
      expect(money(2427.5), '2,427.50');
      expect(money(1234567), '1,234,567.00');
      expect(money(80), '80.00');
      expect(money(-80), '-80.00');
    });
  });

  group('bill preview', () {
    test('a normal reading: consumption, water, past due and total', () {
      final b = bill('2036');
      expect(b.canSave, true);
      expect(b.consumption, 36);
      expect(b.water, 298.5);
      expect(b.pastDue, 2129);
      expect(b.total, 2427.5);
      expect(b.warning, isNull);
    });
    test('lower than the previous reading cannot be saved', () {
      final b = bill('1999');
      expect(b.canSave, false);
      expect(b.error, contains('Lower than the previous reading (2000)'));
    });
    test('empty box: nothing to save, past due still shown', () {
      final b = bill('');
      expect(b.canSave, false);
      expect(b.pastDue, 2129);
      expect(b.total, isNull);
    });
    test('much higher than last bill warns but can be saved', () {
      final b = bill('2100', last: 20);
      expect(b.canSave, true);
      expect(b.warning, contains('Much higher than the last bill (20 cu.m.)'));
      expect(bill('2035', last: 20).warning, isNull); // 35 cu.m. after 20: not double + 20
      expect(bill('2015', last: 2).warning, isNull); // small amounts never warn
    });
    test('no water used after a month with usage warns', () {
      final b = bill('2000', last: 12);
      expect(b.consumption, 0);
      expect(b.water, 0);
      expect(b.total, 2129);
      expect(b.warning, contains('no water used'));
    });
    test('first reading of a meter makes no charge', () {
      final b = bill('57', prev: null, last: null);
      expect(b.canSave, true);
      expect(b.consumption, isNull);
      expect(b.water, 0);
      expect(b.total, 2129);
      expect(b.note, contains('starting reading'));
    });
    test('no rates on the phone: says so instead of P 0.00', () {
      final b = bill('2036', r: []);
      expect(b.water, isNull);
      expect(b.total, isNull);
      expect(b.warning, contains('rates are not on this phone'));
    });
    test('commercial rate is used for commercial accounts', () {
      expect(bill('2036', type: 'Commercial').water, 370.5);
    });
    test('older server without balance: past due unknown, total is water only', () {
      final b = bill('2036', balance: null);
      expect(b.pastDue, isNull);
      expect(b.total, 298.5);
    });
  });

  group('reading screen', () {
    late List<String> saved;
    late Map<int, dynamic> store;
    late Set<int> sent;
    late String billDate;
    late bool showBill;

    Widget screen({int index = 0}) {
      final consumers = [
        {'id': 1, 'name': 'REQUIERME, JOSE', 'account_code': 'LWS-SAW-077', 'consumer_type': 'Residential',
         'last_reading': 2000, 'last_reading_date': '2026-11-30', 'balance': 2129, 'last_consumption': 30, 'last_bill_period': '2026-11',
         'current_bill': {'period': '2026-11', 'reading_date': billDate, 'amount_due': 2129, 'due_date': '2026-12-20'}},
        {'id': 2, 'name': 'TOLEDO, SERAPION', 'account_code': 'LWS-SO-067', 'consumer_type': 'Commercial',
         'last_reading': 4407, 'last_reading_date': '2026-11-30', 'balance': 0, 'last_consumption': 13},
      ];
      return MaterialApp(home: ReadingScreen(
        consumers: consumers, initialIndex: index, readingDate: '2026-12-20', barangayName: 'Pob. Sawang', rates: rates,
        savedReading: (id) => store[id],
        isSent: sent.contains,
        onSave: (c, r, _) async { saved.add('${c['id']}=$r'); if (r == null) { store.remove(c['id']); } else { store[c['id']] = r; } },
        onPrint: (c, r) async {},
        onPrintBill: (c) async => saved.add('bill ${c['id']}'),
        showCurrentBill: showBill,
        tracker: NoGps(), // locations: location_test.dart
      ));
    }

    setUp(() { saved = []; store = {}; sent = {}; billDate = '2026-11-30'; showBill = true; });

    testWidgets('shows the bill as the reading is typed, then Save & Next', (t) async {
      await t.pumpWidget(screen());
      expect(find.text('REQUIERME, JOSE'), findsOneWidget);
      expect(find.text('P 2,129.00'), findsWidgets); // current bill, and past due before typing
      await t.enterText(find.byType(TextField), '2036');
      await t.pump();
      expect(find.text('36 cu.m.'), findsOneWidget);
      expect(find.text('P 298.50'), findsOneWidget);
      expect(find.text('P 2,427.50'), findsOneWidget);
      await t.tap(find.text('Save & Next'));
      await t.pumpAndSettle();
      expect(saved, ['1=2036']);
      expect(find.text('TOLEDO, SERAPION'), findsOneWidget);
      expect(find.text('2 of 2  ·  Pob. Sawang'), findsOneWidget);
    });

    testWidgets('a reading lower than the previous one cannot be saved', (t) async {
      await t.pumpWidget(screen());
      await t.enterText(find.byType(TextField), '1999');
      await t.pump();
      expect(find.textContaining('Lower than the previous reading'), findsOneWidget);
      await t.tap(find.text('Save & Next'));
      await t.pump();
      expect(saved, isEmpty);
    });

    testWidgets('leaving with an unsaved reading asks first', (t) async {
      await t.pumpWidget(screen());
      await t.enterText(find.byType(TextField), '2036');
      await t.pump();
      await t.tap(find.byTooltip('Next consumer'));
      await t.pumpAndSettle();
      expect(find.text('Reading not saved'), findsOneWidget);
      await t.tap(find.text('Stay'));
      await t.pumpAndSettle();
      expect(find.text('REQUIERME, JOSE'), findsOneWidget);
      expect(saved, isEmpty);
    });

    testWidgets('the current bill can be printed without entering a reading', (t) async {
      await t.pumpWidget(screen());
      expect(find.text('Nov 2026  ·  Due Dec 20, 2026'), findsOneWidget);
      await t.ensureVisible(find.text('Print bill'));
      await t.pumpAndSettle();
      await t.tap(find.text('Print bill'));
      expect(saved, ['bill 1']);
      await t.enterText(find.byType(TextField), '2036'); // reading the meter: only the new bill shows
      await t.pump();
      expect(find.text('Print bill'), findsNothing);
    });

    testWidgets('the current bill is hidden when the setting is off', (t) async {
      showBill = false;
      await t.pumpWidget(screen());
      expect(find.text('Print bill'), findsNothing);
      expect(find.text('CURRENT BILL'), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
    });

    testWidgets('no current bill to print: none made, read today, or already on the server today', (t) async {
      await t.pumpWidget(screen(index: 1)); // no bill
      expect(find.text('Print bill'), findsNothing);
      store[1] = 2036;
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(screen());
      expect(find.text('Print bill'), findsNothing);
      store.clear();
      billDate = '2026-12-20';
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(screen());
      expect(find.text('Print bill'), findsNothing);
    });

    testWidgets('the bill shows when it is due', (t) async {
      await t.pumpWidget(screen(index: 0));
      await t.scrollUntilVisible(find.text('Due date'), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text('Jan 20, 2027'), findsOneWidget); // read on 2026-12-20: December bill
    });

    testWidgets('a saved reading is shown and can be removed', (t) async {
      store[2] = 4420;
      await t.pumpWidget(screen(index: 1));
      expect(find.text('Saved: 4420'), findsOneWidget);
      expect(find.text('P 130.00'), findsWidgets); // commercial: 100 + 3 x 10
      await t.scrollUntilVisible(find.text('Remove reading'), 200, scrollable: find.byType(Scrollable).first);
      await t.tap(find.text('Remove reading'));
      await t.pumpAndSettle();
      await t.tap(find.text('Remove'));
      await t.pumpAndSettle();
      expect(saved, ['2=null']);
      expect(find.text('Saved: 4420'), findsNothing);
    });

    testWidgets('removing a reading already sent says it leaves the office records too', (t) async {
      store[2] = 4420;
      sent = {2};
      await t.pumpWidget(screen(index: 1));
      expect(find.text('Sent: 4420'), findsOneWidget);
      await t.scrollUntilVisible(find.text('Remove reading'), 200, scrollable: find.byType(Scrollable).first);
      await t.tap(find.text('Remove reading'));
      await t.pumpAndSettle();
      expect(find.textContaining('already sent'), findsOneWidget);
      await t.tap(find.text('Remove'));
      await t.pumpAndSettle();
      expect(saved, ['2=null']);
    });
  });

  test('a sent reading is compared with the one before it, not with itself', () {
    final c = {
      'id': 1, 'last_reading': 6290, 'last_reading_date': '2026-12-31', 'balance': 1450.5, 'last_consumption': 15,
      'before_last': {'last_reading': 6275, 'last_reading_date': '2026-11-30', 'balance': 1330.5, 'last_consumption': 21},
    };
    final same = consumerBefore(c, '2026-12-31');
    expect([same['last_reading'], same['last_reading_date'], same['balance'], same['last_consumption']], [6275, '2026-11-30', 1330.5, 21]);
    expect(consumerBefore(c, '2027-01-31')['last_reading'], 6290);
    expect(consumerBefore({'id': 1, 'last_reading': 5, 'last_reading_date': '2026-12-31'}, '2026-12-31')['last_reading'], 5);
  });
}
