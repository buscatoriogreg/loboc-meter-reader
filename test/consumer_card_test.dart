import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meter_reader/consumer_card.dart';

void main() {
  Widget card({dynamic reading, bool sent = false, num balance = 1246, VoidCallback? onTap, VoidCallback? onPrint}) => MaterialApp(
        home: Scaffold(body: SizedBox(width: 320, child: ConsumerCard(
          consumer: {'id': 1, 'name': 'ADORABLE, MARIA ARLENE H.', 'account_code': 'LWS-AGA-001',
            'last_reading': 384, 'last_reading_date': '2026-11-30', 'balance': balance},
          reading: reading, sent: sent, onTap: onTap ?? () {}, onPrint: onPrint ?? () {},
        ))));

  testWidgets('not read yet: past due, no reading box, tap opens the consumer', (t) async {
    var opened = 0;
    await t.pumpWidget(card(onTap: () => opened++));
    expect(find.text('Past due P 1,246.00'), findsOneWidget);
    expect(find.textContaining('Owes'), findsNothing);
    expect(find.text('Last: 384  |  Nov 30, 2026'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Reading'), findsNothing);
    expect(find.text('Print'), findsNothing);
    await t.tap(find.text('ADORABLE, MARIA ARLENE H.'));
    expect(opened, 1);
  });

  testWidgets('already read: shows the reading; Print does not open the consumer', (t) async {
    var opened = 0, printed = 0;
    await t.pumpWidget(card(reading: 400, sent: true, onTap: () => opened++, onPrint: () => printed++));
    expect(find.text('400'), findsOneWidget);
    expect(find.byIcon(Icons.cloud_done), findsOneWidget);
    await t.tap(find.text('Print'));
    expect([opened, printed], [0, 1]);
  });

  testWidgets('nothing owed: no past due', (t) async {
    await t.pumpWidget(card(balance: 0));
    expect(find.textContaining('Past due'), findsNothing);
  });
}
