import 'package:flutter_test/flutter_test.dart';
import 'package:meter_reader/billing.dart';
import 'package:meter_reader/receipt.dart';

void main() {
  const rates = [
    {'consumer_type': 'Residential', 'tier': 'Minimum', 'min_cu_m': 1, 'max_cu_m': 10, 'rate': '80.00'},
    {'consumer_type': 'Residential', 'tier': 'Tier2', 'min_cu_m': 11, 'max_cu_m': 15, 'rate': '8.00'},
    {'consumer_type': 'Residential', 'tier': 'Tier3', 'min_cu_m': 16, 'max_cu_m': null, 'rate': '8.50'},
  ];
  const consumer = <String, dynamic>{
    'name': 'ABAYA, MARIVIE T.', 'account_code': 'LWS-JIM-001', 'consumer_type': 'Residential',
    'last_reading': 6275, 'last_reading_date': '2026-11-30', 'balance': 1330.5,
  };

  List<int> slip({String? reader = 'Juan Dela Cruz'}) => receiptBytes(
      consumer: consumer, reading: 6290, readingDate: '2026-12-26', rates: rates,
      printedAt: DateTime(2026, 12, 26, 17, 5), readerName: reader);

  /// The slip's text without the printer commands (ESC @ has no value; ESC E/a/! have one).
  List<String> lines(List<int> b) {
    final out = <int>[];
    for (var i = 0; i < b.length; i++) {
      if (b[i] == 27) { i += b[i + 1] == 64 ? 1 : 2; } else { out.add(b[i]); }
    }
    return String.fromCharCodes(out).split('\n');
  }

  test('the whole slip', () {
    expect(lines(slip()).join('\n').trimRight(), '''
LOBOC MUNICIPAL
WATERWORKS
Meter Reading Receipt
--------------------------------
Date:       Dec 26, 2026 5:05 PM
Name:          ABAYA, MARIVIE T.
Account:             LWS-JIM-001
--------------------------------
Prev Reading:               6275
Prev Date:          Nov 30, 2026
New Reading:                6290
Reading Date:       Dec 26, 2026
--------------------------------
Usage (cu.m.):                15
Type:                Residential
Water Charge:           P 120.00
Past Due:             P 1,330.50
--------------------------------
AMOUNT DUE:           P 1,450.50
Due Date:           Jan 20, 2027
--------------------------------
Meter Reader:     Juan Dela Cruz
--------------------------------
Thank you!''');
  });

  test('everything is printed in bold', () {
    final b = slip();
    final text = String.fromCharCodes(b);
    expect(text, contains('\x1bE\x01'));
    final modes = [for (var i = 0; i < b.length - 2; i++) if (b[i] == 27 && b[i + 1] == 33) b[i + 2]];
    expect(modes, [24, 8, 24, 8]);
  });

  test('a long name goes on its own line; no name, no line', () {
    final l = lines(slip(reader: 'MA. CONCEPCION VILLANUEVA'));
    final i = l.indexOf('Meter Reader:');
    expect(l[i + 1], '       MA. CONCEPCION VILLANUEVA');
    expect(lines(slip(reader: null)).any((s) => s.contains('Meter Reader')), isFalse);
  });

  test('dates and times', () {
    expect(isoDateText('2026-01-01'), 'Jan 1, 2026');
    expect(isoDateText(null), '');
    expect(isoDateText('Unknown'), 'Unknown');
    expect([0, 9, 12, 23].map((h) => timeText(DateTime(2026, 1, 1, h, 7))), ['12:07 AM', '9:07 AM', '12:07 PM', '11:07 PM']);
  });

  Map<String, dynamic> billed(Map<String, dynamic> change) => {
        ...consumer,
        'balance_as_of': DateTime(2027, 1, 8, 14, 30).toUtc().toIso8601String(),
        'current_bill': {
          'period': '2026-12', 'previous_reading': 6275, 'previous_reading_date': '2026-11-30', 'reading': 6290, 'reading_date': '2026-12-26',
          'consumption': 15, 'water_charge': 120, 'meter_rental': 0, 'past_due': 1330.5, 'penalty': 0,
          'total': 1450.5, 'paid': 1000, 'amount_due': 450.5, 'due_date': '2027-01-20', ...change,
        },
      };

  test('the current bill, printed on another day, with a payment', () {
    final b = billBytes(consumer: billed({}), printedAt: DateTime(2027, 1, 8, 15, 0), printedBy: 'Juan Dela Cruz');
    expect(lines(b).join('\n').trimRight(), '''
LOBOC MUNICIPAL
WATERWORKS
Water Bill
--------------------------------
Name:          ABAYA, MARIVIE T.
Account:             LWS-JIM-001
Type:                Residential
Bill For:               Dec 2026
--------------------------------
Prev Reading:               6275
Prev Date:          Nov 30, 2026
Reading:                    6290
Reading Date:       Dec 26, 2026
Usage (cu.m.):                15
--------------------------------
Water Charge:           P 120.00
Past Due:             P 1,330.50
Total:                P 1,450.50
Less Payment:        -P 1,000.00
--------------------------------
AMOUNT DUE:             P 450.50
Due Date:           Jan 20, 2027
--------------------------------
As of:      Jan 8, 2027 2:30 PM
Printed:    Jan 8, 2027 3:00 PM
Printed By:       Juan Dela Cruz
--------------------------------
Thank you!'''.replaceAll('As of:      ', 'As of:       ').replaceAll('Printed:    ', 'Printed:     '));
  });

  test('nothing paid: no total or payment lines; fully paid: PAID and no due date', () {
    final open = lines(billBytes(consumer: billed({'paid': 0, 'amount_due': 1450.5}), printedAt: DateTime(2027, 1, 8)));
    expect(open.any((l) => l.startsWith('Total') || l.startsWith('Less')), isFalse);
    final paid = lines(billBytes(consumer: billed({'paid': 1450.5, 'amount_due': 0}), printedAt: DateTime(2027, 1, 8)));
    expect(paid, contains('Status:                     PAID'));
    expect(paid.any((l) => l.startsWith('Due Date')), isFalse);
  });
}
