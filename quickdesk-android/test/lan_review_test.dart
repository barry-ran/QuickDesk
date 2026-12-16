import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/controller/local_access.dart';
import 'package:quickdesk_android/l10n/app_strings.dart';
import 'package:quickdesk_android/protocol/session_access.dart';
import 'package:quickdesk_android/protocol/signaling/lan_pair.dart';

void main() {
  setUp(() => L10n.locale = AppLocale.en);
  testWidgets(
      'LAN dialog never approves an unchecked code or an ended challenge',
      (tester) async {
    final prompt = LanReview('192.168.1.2', '01234ABCDE', SessionRole.view, 7,
        DateTime.now().add(const Duration(seconds: 90)));
    bool? outcome;
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) => Scaffold(
                body: TextButton(
                    onPressed: () async {
                      outcome = await reviewLan(context, prompt, host: true);
                    },
                    child: const Text('Open'))))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('01234 ABCDE'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNotNull);
    prompt.end();
    await tester.pumpAndSettle();
    expect(outcome, isFalse);
    expect(find.byType(LanCheckDialog), findsNothing);
  });
}
