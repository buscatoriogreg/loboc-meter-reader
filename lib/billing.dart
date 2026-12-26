/// The bill worked out on the phone before a reading is saved, the same way the office
/// system does it (water_billing/app/Services/BillBalance.php: waterCharge, total =
/// water + past due, no penalty). Keep the two in step.
library;

/// One consumer type's three tiers from /reader/rates: minimum (1-10 cu.m.), then per cu.m.
/// up to 15, then per cu.m. above 15.
class RateTiers {
  final double minimum;
  final double tier2;
  final double tier3;
  const RateTiers(this.minimum, this.tier2, this.tier3);

  /// null when the rates for [consumerType] are not on the phone yet.
  static RateTiers? of(List<dynamic> rates, String consumerType) {
    final rows = rates.where((r) => r is Map && r['consumer_type'] == consumerType).toList()
      ..sort((a, b) => ((a['min_cu_m'] as num?) ?? 0).compareTo((b['min_cu_m'] as num?) ?? 0));
    if (rows.isEmpty) return null;
    double rate(int i) => i < rows.length ? (double.tryParse('${rows[i]['rate']}') ?? 0) : 0;
    return RateTiers(rate(0), rate(1), rate(2));
  }
}

/// Water charge: 0 cu.m. = nothing, 1-10 = minimum, then tier 2 to 15, tier 3 above.
double waterCharge(int consumption, RateTiers tiers) {
  if (consumption <= 0) return 0;
  if (consumption <= 10) return tiers.minimum;
  if (consumption <= 15) return tiers.minimum + (consumption - 10) * tiers.tier2;
  return tiers.minimum + 5 * tiers.tier2 + (consumption - 15) * tiers.tier3;
}

/// How the water charge was reached, e.g. "Minimum 80.00 + 5 x 8.00 + 21 x 8.50".
String chargeBreakdown(int consumption, RateTiers tiers) {
  if (consumption <= 0) return 'No water used';
  final parts = ['Minimum ${money(tiers.minimum)}'];
  if (consumption > 10) parts.add('${(consumption > 15 ? 15 : consumption) - 10} x ${money(tiers.tier2)}');
  if (consumption > 15) parts.add('${consumption - 15} x ${money(tiers.tier3)}');
  return parts.join(' + ');
}

/// Bills fall due on this day of the month after their billing period (the office's rule,
/// BillBalance::DUE_DAY on the server). Keep the two in step.
const int dueDay = 20;

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// Due date of the bill for a reading taken on [readingDate] ("2026-12-21"): the office bills a
/// reading under its month (2026-12), due on the 20th of the next month (2027-01-20).
/// null when the date can't be read.
DateTime? dueDateFor(String readingDate) {
  final d = DateTime.tryParse(readingDate.trim());
  if (d == null) return null;
  return DateTime(d.year, d.month + 1, dueDay); // DateTime rolls month 13 over into January
}

/// 2027-01-20 -> "Jan 20, 2027"
String dateText(DateTime d) => '${_months[d.month - 1]} ${d.day}, ${d.year}';

/// "2027-01-20" -> "Jan 20, 2027"; anything that isn't a date is shown as it is.
String isoDateText(dynamic date) {
  final text = '${date ?? ''}';
  final d = DateTime.tryParse(text);
  return d == null ? text : dateText(d);
}

/// "2026-11" -> "Nov 2026"; anything else is shown as it is.
String periodText(dynamic period) {
  final m = RegExp(r'^(\d{4})-(0[1-9]|1[0-2])$').firstMatch('${period ?? ''}');
  return m == null ? '${period ?? ''}' : '${_months[int.parse(m[2]!) - 1]} ${m[1]}';
}

/// 17:05 -> "5:05 PM"
String timeText(DateTime d) =>
    '${d.hour % 12 == 0 ? 12 : d.hour % 12}:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'AM' : 'PM'}';

/// 1234.5 -> "1,234.50"
String money(num v) {
  final neg = v < 0;
  final s = v.abs().toStringAsFixed(2);
  final whole = s.substring(0, s.length - 3);
  final buf = StringBuffer();
  for (var i = 0; i < whole.length; i++) {
    if (i > 0 && (whole.length - i) % 3 == 0) buf.write(',');
    buf.write(whole[i]);
  }
  return '${neg ? '-' : ''}$buf${s.substring(s.length - 3)}';
}

/// The consumer as they were before the reading of [date]. Once a reading is uploaded and the list
/// downloaded again, the consumer's latest reading (and maybe a new bill in the balance) is that
/// reading itself; correcting, removing or printing it must go by the one before (`before_last`).
Map<String, dynamic> consumerBefore(Map consumer, String date) {
  final c = Map<String, dynamic>.from(consumer);
  final before = c['before_last'];
  if (before is Map && c['last_reading_date']?.toString() == date) c.addAll(Map<String, dynamic>.from(before));
  return c;
}

/// The bill for one typed reading.
class BillPreview {
  /// The typed reading, or null when the box is empty or not a whole number.
  final int? reading;
  final int? consumption;
  /// null when no rates are on the phone (or no valid reading).
  final double? water;
  /// What the consumer owed when the list was downloaded (null: not sent by an older server).
  final double? pastDue;
  final String? breakdown;
  /// Blocks saving.
  final String? error;
  /// Saving is allowed, but the reader should look again.
  final String? warning;
  /// Plain information (e.g. first reading of a meter).
  final String? note;

  const BillPreview({this.reading, this.consumption, this.water, this.pastDue, this.breakdown, this.error, this.warning, this.note});

  bool get canSave => reading != null && error == null;
  double? get total => water == null ? null : water! + (pastDue ?? 0);

  static BillPreview compute({
    required String typed,
    required dynamic previousReading,
    required String consumerType,
    required List<dynamic> rates,
    dynamic balance,
    dynamic lastConsumption,
  }) {
    final pastDue = balance == null ? null : double.tryParse('$balance');
    final text = typed.trim();
    if (text.isEmpty) return BillPreview(pastDue: pastDue);
    final reading = int.tryParse(text);
    if (reading == null || reading < 0) {
      return BillPreview(pastDue: pastDue, error: 'Enter the meter reading in whole numbers only.');
    }
    final prev = previousReading == null ? null : int.tryParse('$previousReading');
    if (prev != null && reading < prev) {
      return BillPreview(
        reading: reading, pastDue: pastDue,
        error: 'Lower than the previous reading ($prev). Check the meter again. If the meter was replaced, tell the office.',
      );
    }
    if (prev == null) {
      // The office makes no bill from a meter's first reading: it is the starting reading.
      return BillPreview(
        reading: reading, pastDue: pastDue, water: 0, breakdown: 'No charge on the first reading',
        note: 'First reading for this meter. It becomes the starting reading; there is no water charge this time.',
      );
    }
    final consumption = reading - prev;
    final tiers = RateTiers.of(rates, consumerType);
    final last = lastConsumption == null ? null : int.tryParse('$lastConsumption');

    String? warning;
    if (tiers == null) {
      warning = 'Water rates are not on this phone yet. Connect to the internet once so the app can download them.';
    } else if (last != null && consumption >= 20 && consumption >= last * 2 && consumption >= last + 20) {
      warning = 'Much higher than the last bill ($last cu.m.). Please check the meter again before saving.';
    } else if (consumption == 0 && last != null && last > 0) {
      warning = 'Same as the previous reading: no water used, so no water charge. Is the meter working?';
    }

    return BillPreview(
      reading: reading,
      consumption: consumption,
      water: tiers == null ? null : waterCharge(consumption, tiers),
      pastDue: pastDue,
      breakdown: tiers == null ? null : chargeBreakdown(consumption, tiers),
      warning: warning,
    );
  }
}
