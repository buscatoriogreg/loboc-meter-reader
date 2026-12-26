import 'billing.dart';

/// Characters per line in the printer's built-in Font A on 58 mm paper.
const int receiptWidth = 32;

/// Label left, value right. A value too long for the line goes on the next one, right-aligned.
String receiptLine(String left, String right) {
  final gap = receiptWidth - left.length - right.length;
  return gap > 0 ? '$left${' ' * gap}$right' : '$left\n${right.padLeft(receiptWidth)}';
}

/// The printed slip for one reading, as ESC/POS bytes in the printer's own font.
///
/// Printed in bold (emphasized), which reads better on thermal paper: normal weight was tried
/// in 2.6.2 and the office preferred bold. ESC E 1 = emphasis on; ESC ! 8 = emphasized,
/// 24 = emphasized and double height.
List<int> receiptBytes({
  required Map<String, dynamic> consumer,
  required dynamic reading,
  required String readingDate,
  required List<dynamic> rates,
  required DateTime printedAt,
  String? readerName,
}) {
  const normal = [27, 33, 8], tall = [27, 33, 24];
  final bytes = <int>[];
  void line(String s) => bytes.addAll('$s\n'.codeUnits);
  void rule() => line('-' * receiptWidth);

  bytes.addAll([27, 64]); // reset
  bytes.addAll([27, 69, 1]);
  bytes.addAll([27, 97, 1]); // centre
  bytes.addAll(tall);
  line('LOBOC MUNICIPAL');
  line('WATERWORKS');
  bytes.addAll(normal);
  line('Meter Reading Receipt');
  bytes.addAll([27, 97, 0]); // left
  rule();
  line(receiptLine('Date:', '${dateText(printedAt)} ${timeText(printedAt)}'));
  line(receiptLine('Name:', '${consumer['name'] ?? ''}'));
  line(receiptLine('Account:', '${consumer['account_code'] ?? ''}'));
  rule();
  final prev = consumer['last_reading'];
  if (prev != null) {
    line(receiptLine('Prev Reading:', '$prev'));
    line(receiptLine('Prev Date:', isoDateText(consumer['last_reading_date'])));
  }
  line(receiptLine('New Reading:', '$reading'));
  line(receiptLine('Reading Date:', isoDateText(readingDate)));
  if (prev != null) {
    final usage = (int.tryParse('$reading') ?? 0) - (int.tryParse('$prev') ?? 0);
    final type = '${consumer['consumer_type'] ?? 'Residential'}';
    final tiers = RateTiers.of(rates, type);
    final pastDue = consumer['balance'] == null ? null : double.tryParse('${consumer['balance']}');
    rule();
    line(receiptLine('Usage (cu.m.):', '$usage'));
    line(receiptLine('Type:', type));
    if (tiers != null) {
      final water = waterCharge(usage, tiers);
      line(receiptLine('Water Charge:', 'P ${money(water)}'));
      if (pastDue != null) line(receiptLine('Past Due:', 'P ${money(pastDue)}'));
      rule();
      bytes.addAll(tall);
      line(receiptLine('AMOUNT DUE:', 'P ${money(water + (pastDue ?? 0))}'));
      bytes.addAll(normal);
      final due = dueDateFor(readingDate);
      if (due != null) line(receiptLine('Due Date:', dateText(due)));
    }
  }
  rule();
  final reader = readerName?.trim() ?? '';
  if (reader.isNotEmpty) {
    line(receiptLine('Meter Reader:', reader));
    rule();
  }
  bytes.addAll([27, 97, 1]);
  line('Thank you!');
  bytes.addAll('\n\n\n'.codeUnits);
  return bytes;
}
