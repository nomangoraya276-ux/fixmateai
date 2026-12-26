import 'dart:typed_data';

import 'package:fixmate_ai/api.dart';
import 'package:fixmate_ai/dashboard.dart';
import 'package:fixmate_ai/main.dart';
import 'package:fixmate_ai/session_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class TestApi implements TroubleshootingApi {
  int calls = 0;
  String lastFeedback = '';
  String problem = 'The laptop cannot connect to wireless internet.';
  String status = 'draft';

  TroubleshootingSession get snapshot => TroubleshootingSession({
    'problem': problem,
    'status': status,
    'attempts': [
      for (var number = 1; number <= calls; number++)
        {
          'number': number,
          'status': 'completed',
          'feedback': number == 1 ? '' : lastFeedback,
          'events': [
            {
              'message': 'Network evidence check matched zero known codes.',
              'at': '2026-01-01T10:00:00Z',
            },
          ],
          'result': {
            'category': 'network',
            'summary': 'Identify the scope of the connectivity issue.',
            'steps': ['Check whether a second device can connect.'],
            'verification': 'Retry your laptop connection.',
            'screenshot_observations': '',
          },
        },
    ],
  });

  @override
  Future<AccountAccess> profile() async =>
      const AccountAccess('free', false, 5);

  HistoryFilter lastFilter = const HistoryFilter();

  @override
  Future<HistoryPage> history({
    String? after,
    HistoryFilter filter = const HistoryFilter(),
  }) async {
    lastFilter = filter;
    return HistoryPage({'items': [], 'next_cursor': null});
  }

  @override
  Future<TroubleshootingSession> create(String id, String problem) async {
    this.problem = problem;
    return snapshot;
  }

  @override
  Future<TroubleshootingSession> get(String id) async => snapshot;

  @override
  Future<TroubleshootingSession> attempt(
    String id,
    int number,
    String feedback,
    Uint8List? screenshot,
  ) async {
    calls++;
    lastFeedback = feedback;
    status = 'active';
    return snapshot;
  }

  @override
  Future<TroubleshootingSession> resolve(
    String id,
    int number,
    String feedback,
  ) async {
    status = 'resolved';
    return snapshot;
  }
}

void main() {
  testWidgets('dashboard loads Free access and opens a diagnosis', (
    tester,
  ) async {
    final api = TestApi();
    await tester.pumpWidget(
      FixMateApp(
        home: Dashboard(
          api: api,
          email: 'student@example.test',
          signOut: () async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Free access'), findsOneWidget);
    await tester.tap(find.text('New diagnosis'));
    await tester.pumpAndSettle();
    expect(find.text('Describe the problem'), findsOneWidget);
    expect(find.text('Attach screenshot'), findsNothing);
    expect(
      find.text('Available on Premium and evaluator plans.'),
      findsOneWidget,
    );
  });

  testWidgets(
    'diagnosis displays real API activity and forwards observations on retry',
    (tester) async {
      final api = TestApi();
      await tester.pumpWidget(
        FixMateApp(
          home: SessionScreen(
            api: api,
            access: const AccountAccess('free', false, 5),
          ),
        ),
      );
      await tester.enterText(find.byType(TextField), api.problem);
      await tester.ensureVisible(find.text('Run diagnosis'));
      await tester.tap(find.text('Run diagnosis'));
      await tester.pumpAndSettle();
      expect(api.calls, 1);

      final scrollable = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('Agent activity'),
        170,
        scrollable: scrollable,
      );
      expect(
        find.text('Network evidence check matched zero known codes.'),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(
        find.byType(TextField),
        140,
        scrollable: scrollable,
      );
      await tester.enterText(find.byType(TextField), 'My phone can connect.');
      await tester.scrollUntilVisible(
        find.text('Run another attempt'),
        140,
        scrollable: scrollable,
      );
      await tester.tap(find.text('Run another attempt'));
      await tester.pumpAndSettle();
      expect(api.calls, 2);
      expect(api.lastFeedback, 'My phone can connect.');

      await tester.scrollUntilVisible(
        find.text('Mark resolved'),
        140,
        scrollable: scrollable,
      );
      await Scrollable.ensureVisible(
        tester.element(find.text('Mark resolved')),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mark resolved'));
      await tester.pumpAndSettle();
      expect(api.status, 'resolved');
    },
  );

  testWidgets('history filters ask the server for matching sessions', (
    tester,
  ) async {
    final api = TestApi();
    await tester.pumpWidget(
      FixMateApp(
        home: Dashboard(api: api, email: '', signOut: () async {}),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'Software'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'Unresolved'));
    await tester.pumpAndSettle();
    expect(api.lastFilter.toJson(), {
      'category': 'software',
      'status': 'unresolved',
    });
    expect(find.text('No sessions match your choices.'), findsOneWidget);
  });

  testWidgets('a quick-start template fills an editable problem', (
    tester,
  ) async {
    final api = TestApi();
    await tester.pumpWidget(
      FixMateApp(
        home: Dashboard(api: api, email: '', signOut: () async {}),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('App keeps crashing'));
    await tester.tap(find.text('App keeps crashing'));
    await tester.pumpAndSettle();
    expect(
      find.text('An app keeps crashing or closing by itself.'),
      findsOneWidget,
    );
    await tester.enterText(find.byType(TextField), 'My game app crashes.');
    expect(find.text('My game app crashes.'), findsOneWidget);
    expect(api.calls, 0);
  });

  testWidgets('evaluator has the screenshot option', (tester) async {
    await tester.pumpWidget(
      FixMateApp(
        home: SessionScreen(
          api: TestApi(),
          access: const AccountAccess('evaluator', true, 5),
        ),
      ),
    );
    expect(find.text('Attach screenshot'), findsOneWidget);
  });
}
