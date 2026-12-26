import 'package:flutter/material.dart';
import 'billing.dart';
import 'theme.dart';

/// One consumer on the barangay list. Readings are entered on the full screen that opens on tap;
/// a consumer already read shows the reading (cloud icon = sent) and a Print button.
class ConsumerCard extends StatelessWidget {
  final Map<String, dynamic> consumer;
  /// The day's reading, sent or not (null = not read yet).
  final dynamic reading;
  final bool sent;
  final VoidCallback onTap;
  final VoidCallback onPrint;

  const ConsumerCard({super.key, required this.consumer, required this.reading, required this.sent, required this.onTap, required this.onPrint});

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final c = consumer;
    final hasReading = reading != null;
    final pastDue = double.tryParse('${c['balance'] ?? ''}');
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: colors.card,
        borderRadius: BorderRadius.circular(12),
        border: hasReading ? Border.all(color: colors.blue.withValues(alpha: 0.3), width: 1.5) : null,
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(padding: const EdgeInsets.all(12), child: Row(children: [
          Container(
            width: 40, height: 40,
            decoration: BoxDecoration(color: hasReading ? colors.blue : colors.bg, borderRadius: BorderRadius.circular(20)),
            child: Icon(sent ? Icons.cloud_done : hasReading ? Icons.check : Icons.speed,
                color: hasReading ? Colors.white : colors.secondary, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${c['name']}', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15, color: colors.text)),
            const SizedBox(height: 2),
            Text('${c['account_code']}', style: TextStyle(color: colors.secondary, fontSize: 13)),
            if (c['last_reading'] != null)
              Padding(padding: const EdgeInsets.only(top: 4),
                child: Text('Last: ${c['last_reading']}  |  ${isoDateText(c['last_reading_date'])}',
                    style: TextStyle(color: colors.secondary, fontSize: 12))),
            Padding(padding: const EdgeInsets.only(top: 4), child: Wrap(spacing: 10, children: [
              if (pastDue != null && pastDue > 0)
                Text('Past due P ${money(pastDue)}', style: TextStyle(color: colors.red, fontSize: 12, fontWeight: FontWeight.w600)),
              Row(mainAxisSize: MainAxisSize.min, children: [
                Text('Bill', style: TextStyle(color: colors.blue, fontSize: 12, fontWeight: FontWeight.w600)),
                Icon(Icons.chevron_right, size: 16, color: colors.blue),
              ]),
            ])),
          ])),
          if (hasReading) ...[
            const SizedBox(width: 8),
            Column(children: [
              Text('$reading', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: colors.text)),
              const SizedBox(height: 6),
              SizedBox(width: 90, height: 30, child: TextButton.icon(
                onPressed: onPrint,
                icon: const Icon(Icons.print, size: 14),
                label: const Text('Print', style: TextStyle(fontSize: 12)),
                style: TextButton.styleFrom(
                  foregroundColor: colors.blue, backgroundColor: colors.lightBlue, padding: EdgeInsets.zero,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
              )),
            ]),
          ],
        ])),
      ),
    );
  }
}
