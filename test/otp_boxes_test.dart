import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meter_reader/otp_boxes.dart';

void main() {
  late TextEditingController ctrl;
  late List<String> completed;

  Future<void> pump(WidgetTester tester, {bool error = false, bool enabled = true}) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(24),
              child: OtpBoxes(controller: ctrl, error: error, enabled: enabled, onCompleted: completed.add),
            ),
          ),
        ),
      );

  setUp(() {
    ctrl = TextEditingController();
    completed = [];
  });

  /// Digits drawn in the boxes, '_' for empty.
  String shown(WidgetTester tester) {
    final digits = tester.widgetList<Text>(find.byType(Text)).map((t) => t.data).toList();
    return digits.join().padRight(6, '_');
  }

  testWidgets('draws six boxes and fills them left to right', (tester) async {
    await pump(tester);
    expect(find.byType(AspectRatio), findsNWidgets(6));
    await tester.enterText(find.byType(TextField), '123');
    await tester.pump();
    expect(shown(tester), '123___');
    expect(completed, isEmpty);
  });

  testWidgets('pasted code with spaces and dashes keeps only six digits and completes once', (tester) async {
    await pump(tester);
    await tester.enterText(find.byType(TextField), ' 482-910 99');
    await tester.pump();
    expect(ctrl.text, '482910');
    expect(shown(tester), '482910');
    expect(completed, ['482910']);
    await tester.pump(); // a rebuild must not fire it again
    expect(completed, ['482910']);
  });

  testWidgets('backspace removes the last digit; retyping completes again', (tester) async {
    await pump(tester);
    await tester.enterText(find.byType(TextField), '482910');
    await tester.enterText(find.byType(TextField), '48291');
    await tester.pump();
    expect(shown(tester), '48291_');
    await tester.enterText(find.byType(TextField), '482911');
    await tester.pump();
    expect(completed, ['482910', '482911']);
  });

  testWidgets('parent clearing the code resets the boxes', (tester) async {
    await pump(tester, error: true);
    await tester.enterText(find.byType(TextField), '111111');
    ctrl.clear();
    await tester.pump();
    expect(shown(tester), '______');
  });

  testWidgets('disabled while checking a code', (tester) async {
    await pump(tester, enabled: false);
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);
  });
}
