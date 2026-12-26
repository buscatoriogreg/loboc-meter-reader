import 'billing.dart';

/// Characters per line in the printer's built-in Font A on 58 mm paper.
const int receiptWidth = 32;

/// Label left, value right. A value too long for the line goes on the next one, right-aligned.
String receiptLine(String left, String right) {
  final gap = receiptWidth - left.length - right.length;
  return gap > 0 ? '$left${' ' * gap}$right' : '$left\n${right.padLeft(receiptWidth)}';
}

/// Collects the lines of a slip as ESC/POS bytes, in the printer's own font.
///
/// Printed in bold (emphasized), which reads better on thermal paper: normal weight was tried
/// in 2.6.2 and the office preferred bold. ESC E 1 = emphasis on; ESC ! 8 = emphasized,
/// 24 = emphasized and double height.
class _Slip {
  final bytes = <int>[];

  _Slip(String title) {
    bytes.addAll([27, 64]); // reset
    bytes.addAll([27, 69, 1]);
    bytes.addAll([27, 97, 1]); // centre
    tall(() {
      line('LOBOC MUNICIPAL');
      line('WATERWORKS');
    });
    line(title);
    bytes.addAll([27, 97, 0]); // left
    rule();
  }

  void line(String s) => bytes.addAll('$s\n'.codeUnits);
  void row(String left, String right) => line(receiptLine(left, right));
  void amount(String left, num value) => row(left, 'P ${money(value)}');
  void rule() => line('-' * receiptWidth);

  void tall(void Function() body) {
    bytes.addAll([27, 33, 24]);
    body();
    bytes.addAll([27, 33, 8]);
  }

  List<int> end(String closing) {
    bytes.addAll([27, 97, 1]);
    line(closing);
    bytes.addAll('\n\n\n'.codeUnits);
    return bytes;
  }
}

/// The printed slip for one reading.
List<int> receiptBytes({
  required Map<String, dynamic> consumer,
  required dynamic reading,
  required String readingDate,
  required List<dynamic> rates,
  required DateTime printedAt,
  String? readerName,
}) {
  final s = _Slip('Meter Reading Receipt');
  s.row('Date:', '${dateText(printedAt)} ${timeText(printedAt)}');
  s.row('Name:', '${consumer['name'] ?? ''}');
  s.row('Account:', '${consumer['account_code'] ?? ''}');
  s.rule();
  final prev = consumer['last_reading'];
  if (prev != null) {
    s.row('Prev Reading:', '$prev');
    s.row('Prev Date:', isoDateText(consumer['last_reading_date']));
  }
  s.row('New Reading:', '$reading');
  s.row('Reading Date:', isoDateText(readingDate));
  if (prev != null) {
    final usage = (int.tryParse('$reading') ?? 0) - (int.tryParse('$prev') ?? 0);
    final type = '${consumer['consumer_type'] ?? 'Residential'}';
    final tiers = RateTiers.of(rates, type);
    final pastDue = consumer['balance'] == null ? null : double.tryParse('${consumer['balance']}');
    s.rule();
    s.row('Usage (cu.m.):', '$usage');
    s.row('Type:', type);
    if (tiers != null) {
      final water = waterCharge(usage, tiers);
      s.amount('Water Charge:', water);
      if (pastDue != null) s.amount('Past Due:', pastDue);
      s.rule();
      s.tall(() => s.amount('AMOUNT DUE:', water + (pastDue ?? 0)));
      final due = dueDateFor(readingDate);
      if (due != null) s.row('Due Date:', dateText(due));
    }
  }
  s.rule();
  final reader = readerName?.trim() ?? '';
  if (reader.isNotEmpty) {
    s.row('Meter Reader:', reader);
    s.rule();
  }
  return s.end('Thank you!');
}

/// The consumer's current bill, printed when they ask for it on any day (2.6.6). All amounts are
/// the server's (`current_bill` in the downloaded list), payments included, as of [consumer]'s
/// `balance_as_of`, which is printed because the phone may have been offline since.
List<int> billBytes({required Map<String, dynamic> consumer, required DateTime printedAt, String? printedBy}) {
  final b = Map<String, dynamic>.from(consumer['current_bill'] as Map);
  num n(String key) => num.tryParse('${b[key]}') ?? 0;
  final asOf = DateTime.tryParse('${consumer['balance_as_of'] ?? ''}')?.toLocal();

  final s = _Slip('Water Bill');
  s.row('Name:', '${consumer['name'] ?? ''}');
  s.row('Account:', '${consumer['account_code'] ?? ''}');
  s.row('Type:', '${consumer['consumer_type'] ?? 'Residential'}');
  s.row('Bill For:', periodText(b['period']));
  s.rule();
  s.row('Prev Reading:', '${b['previous_reading']}');
  if (b['previous_reading_date'] != null) s.row('Prev Date:', isoDateText(b['previous_reading_date']));
  s.row('Reading:', '${b['reading']}');
  if (b['reading_date'] != null) s.row('Reading Date:', isoDateText(b['reading_date']));
  s.row('Usage (cu.m.):', '${b['consumption']}');
  s.rule();
  s.amount('Water Charge:', n('water_charge'));
  if (n('meter_rental') > 0) s.amount('Meter:', n('meter_rental'));
  s.amount('Past Due:', n('past_due'));
  if (n('penalty') > 0) s.amount('Penalty:', n('penalty'));
  if (n('paid') > 0) {
    s.amount('Total:', n('total'));
    s.row('Less Payment:', '-P ${money(n('paid'))}');
  }
  s.rule();
  s.tall(() => s.amount('AMOUNT DUE:', n('amount_due')));
  if (n('amount_due') > 0) {
    if (b['due_date'] != null) s.row('Due Date:', isoDateText(b['due_date']));
  } else {
    s.row('Status:', 'PAID');
  }
  s.rule();
  if (asOf != null) s.row('As of:', '${dateText(asOf)} ${timeText(asOf)}');
  s.row('Printed:', '${dateText(printedAt)} ${timeText(printedAt)}');
  final by = printedBy?.trim() ?? '';
  if (by.isNotEmpty) s.row('Printed By:', by);
  s.rule();
  return s.end('Thank you!');
}
