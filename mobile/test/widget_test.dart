import 'package:fixmate_ai/api.dart';
import 'package:fixmate_ai/dashboard.dart';
import 'package:fixmate_ai/main.dart';
import 'package:fixmate_ai/report.dart';
import 'package:fixmate_ai/session_screen.dart';
import 'package:fixmate_ai/share.dart';
import 'package:fixmate_ai/theme.dart';
import 'package:fixmate_ai/voice.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class TestApi implements TroubleshootingApi {
  int calls = 0;
  bool offline = false;
  bool loseReply = false;
  bool missing = false;

  void checkOnline() {
    if (offline) throw const ApiException('No connection.', offline: true);
  }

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
          'checked_steps': ticked.toList(),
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
  Future<AccountAccess> profile() async {
    checkOnline();
    return const AccountAccess('free', false, 5);
  }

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
    checkOnline();
    this.problem = problem;
    return snapshot;
  }

  @override
  Future<TroubleshootingSession> get(String id) async {
    checkOnline();
    if (missing) throw const ApiException('Not found.', status: 404);
    return snapshot;
  }

  Set<int> ticked = {};

  @override
  Future<TroubleshootingSession> check(
    String id,
    int number,
    Set<int> steps,
  ) async {
    checkOnline();
    ticked = steps;
    return snapshot;
  }

  int deletions = 0;

  @override
  Future<void> delete(String id) async {
    checkOnline();
    deletions++;
  }

  @override
  Future<TroubleshootingSession> attempt(
    String id,
    int number,
    String feedback,
    Uint8List? screenshot,
  ) async {
    checkOnline();
    calls++;
    lastFeedback = feedback;
    status = 'active';
    if (loseReply) offline = true;
    checkOnline();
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

class TestVoice implements VoiceInput {
  @override
  Future<bool> start({
    required ValueChanged<String> onWords,
    required VoidCallback onStopped,
  }) async {
    onWords('my speaker makes no sound');
    onStopped();
    return true;
  }

  @override
  Future<void> stop() async {}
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

  testWidgets('history search is sent with the chosen filters', (tester) async {
    final api = TestApi();
    await tester.pumpWidget(
      FixMateApp(
        home: Dashboard(api: api, email: '', signOut: () async {}),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'Network'));
    await tester.enterText(find.byType(TextField), '  printer ');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(api.lastFilter.toJson(), {
      'category': 'network',
      'query': 'printer',
    });
  });

  testWidgets('deleting a session needs confirmation', (tester) async {
    final api = TestApi()..status = 'active';
    await tester.pumpWidget(
      FixMateApp(
        home: SessionScreen(
          api: api,
          access: const AccountAccess('free', false, 5),
          initialId: 'saved',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Delete session'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(api.deletions, 0);
    await tester.tap(find.byTooltip('Delete session'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(api.deletions, 1);
  });

  testWidgets('repair steps can be copied and shared', (tester) async {
    String? copied;
    String? shared;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    shareSheet = (params) async => shared = params.text;
    await tester.pumpWidget(
      FixMateApp(
        home: SessionScreen(
          api: TestApi()
            ..calls = 1
            ..status = 'active',
          access: const AccountAccess('free', false, 5),
          initialId: 'saved',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Copy steps'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy steps'));
    await tester.tap(find.text('Share steps'));
    await tester.pumpAndSettle();
    expect(copied, contains('1. Check whether a second device can connect.'));
    expect(copied, contains('How to verify: Retry your laptop connection.'));
    expect(shared, copied);
  });

  testWidgets('appearance follows the system until overridden', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await tester.pumpWidget(
      FixMateApp(
        home: Dashboard(api: TestApi(), email: '', signOut: () async {}),
      ),
    );
    await tester.pumpAndSettle();
    Brightness shown() =>
        Theme.of(tester.element(find.text('New diagnosis'))).brightness;
    expect(shown(), Brightness.dark);
    await tester.tap(find.byTooltip('Appearance'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(CheckedPopupMenuItem<ThemeMode>, 'Light'),
    );
    await tester.pumpAndSettle();
    expect(shown(), Brightness.light);
    expect((await ThemeController.load()).value, ThemeMode.light);
  });

  testWidgets('offline dashboard recovers with Retry', (tester) async {
    final api = TestApi()..offline = true;
    await tester.pumpWidget(
      FixMateApp(
        home: Dashboard(api: api, email: '', signOut: () async {}),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text("Can't reach FixMate AI"), findsOneWidget);
    api.offline = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('New diagnosis'), findsOneWidget);
  });

  testWidgets('Retry after a lost reply never uses another attempt', (
    tester,
  ) async {
    final api = TestApi()..loseReply = true;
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
    expect(find.text('Retry'), findsOneWidget);
    api.offline = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('1 / 5 attempts'), findsOneWidget);
    expect(api.calls, 1);
  });

  testWidgets('Retry keeps the typed problem when nothing was saved', (
    tester,
  ) async {
    final api = TestApi()..offline = true;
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
    api.offline = false;
    api.missing = true;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text(api.problem), findsOneWidget);
    expect(find.text('Run diagnosis'), findsOneWidget);
    expect(api.calls, 0);
  });

  test(
    'the PDF report has the problem, attempts, feedback and result',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final api = TestApi()
        ..calls = 2
        ..lastFeedback = 'It still fails – “no internet”.'
        ..status = 'resolved';
      final sections = reportSections(api.snapshot);
      expect(sections, contains(('Problem', api.problem)));
      expect(sections, contains(('Result', 'Resolved')));
      expect(sections, contains(('Attempt 2', '')));
      expect(sections, contains(('Your feedback', api.lastFeedback)));
      final bytes = await buildReport(api.snapshot);
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    },
  );

  test('connection failures are reported as offline', () async {
    final api = FixMateApi(
      Uri.parse('https://example.test'),
      () async => 'token',
      client: MockClient((_) => throw http.ClientException('down')),
    );
    await expectLater(
      api.profile(),
      throwsA(predicate((Object error) => isOffline(error))),
    );
  });

  testWidgets('spoken words are added and can be edited before sending', (
    tester,
  ) async {
    final api = TestApi();
    await tester.pumpWidget(
      FixMateApp(
        home: SessionScreen(
          api: api,
          access: const AccountAccess('free', false, 5),
          voice: TestVoice(),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'On my laptop');
    await tester.tap(find.text('Speak instead'));
    await tester.pumpAndSettle();
    expect(find.text('On my laptop my speaker makes no sound'), findsOneWidget);
    expect(api.calls, 0);
    await tester.enterText(find.byType(TextField), 'My laptop has no sound.');
    expect(find.text('My laptop has no sound.'), findsOneWidget);
  });

  testWidgets('ticked steps are still ticked after reopening', (tester) async {
    final api = TestApi()
      ..calls = 1
      ..status = 'active';
    Widget screen(Key key) => FixMateApp(
      key: key,
      home: SessionScreen(
        api: api,
        access: const AccountAccess('free', false, 5),
        initialId: 'saved',
      ),
    );
    await tester.pumpWidget(screen(const ValueKey(1)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    expect(api.ticked, {0});

    await tester.pumpWidget(screen(const ValueKey(2)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(CheckboxListTile));
    expect(
      tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
      isTrue,
    );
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
