import 'dart:async';

// Markdown renders SDK Material selectable text.
// ignore: deprecated_member_use
import 'package:flutter/material.dart' as material;
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:turnspan_mobile/connection.dart';
import 'package:turnspan_mobile/session_data.dart';
import 'package:turnspan_mobile/session_directory.dart';
import 'package:turnspan_mobile/session_page.dart';

const session = {
  'title': 'Fixture session',
  'reference': 'fixture-ref',
  'accountID': 'secondary',
  'project': 'Web app',
};

class FixtureConnection implements StudioConnection {
  Completer<void>? pending;
  Object? failure;
  int attempts = 0;
  bool canReply = true;
  List<Json> commands = [];
  List<Json> messages = [
    {'id': '1', 'author': 'Claude', 'text': 'Fixture reply'},
  ];

  @override
  Future<Json> snapshot({bool scan = false}) async => {};

  @override
  Future<Json> activity(Json session) async => {
    'status': 'Working in Claude Code',
    'canReply': canReply,
    'messages': messages,
    'commands': commands,
  };

  @override
  Future<void> reply(Json session, String text) async {
    expect(session['reference'], 'fixture-ref');
    attempts++;
    if (failure case final Object problem) throw problem;
    await pending?.future;
  }
}

void main() {
  test('matches words across the title, provider and project', () {
    final accounts = {
      'secondary': {'name': 'Claude · Secondary', 'provider': 'Claude Code'},
    };
    expect(
      matchingSessions([session], accounts, query: 'secondary web fixture'),
      [session],
    );
    expect(
      matchingSessions(
        [session],
        accounts,
        query: 'fixture',
        project: 'Server',
      ),
      isEmpty,
    );
  });

  test('keeps an uncertain draft and requires an explicit retry', () async {
    final fixture = FixtureConnection()..failure = StateError('Disconnected');
    final draft = SessionDraft()..edit('Continue');
    await draft.send(fixture, session);
    expect(draft.text, 'Continue');
    expect(draft.state, FollowUpState.unconfirmed);
    await draft.send(fixture, session);
    expect(fixture.attempts, 1);
    fixture.failure = null;
    await draft.send(fixture, session, confirmRetry: true);
    expect(fixture.attempts, 2);
    expect(draft.state, FollowUpState.accepted);
    expect(draft.text, isEmpty);
  });

  test(
    'stores drafts by account and prevents duplicate in-flight sends',
    () async {
      final cached = SessionDrafts();
      final draft = cached.forSession(session)..edit('One message');
      final other = cached.forSession({...session, 'accountID': 'primary'});
      expect(other.text, isEmpty);
      final fixture = FixtureConnection()..pending = Completer<void>();
      final first = draft.send(fixture, session);
      await draft.send(fixture, session);
      expect(fixture.attempts, 1);
      fixture.pending!.complete();
      await first;
      expect(draft.state, FollowUpState.accepted);
    },
  );

  testWidgets('draft survives closing and reopening the conversation', (
    tester,
  ) async {
    final draft = SessionDraft();
    final connection = FixtureConnection();
    Future<void> show() async {
      await tester.pumpWidget(
        MaterialApp(
          home: SessionPage(
            studio: connection,
            session: session,
            compose: draft,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await show();
    await tester.enterText(find.byType(TextField), 'An unfinished message');
    await tester.pumpWidget(const SizedBox());
    await show();
    expect(find.text('An unfinished message'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('dark transcripts render readable text at larger phone sizes', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const background = Color(0xff121719);
    final colors = ColorScheme.fromSeed(
      seedColor: const Color(0xff83ebbf),
      brightness: Brightness.dark,
      surface: background,
    );
    final draft = SessionDraft();
    final connection = FixtureConnection()
      ..messages = [
        {
          'id': '1',
          'author': 'Muse',
          'text':
              '## Summary\n\nA readable reply.\n\n1. First answer\n\n'
              '> A note\n\n```text\nCommand output\n```',
        },
      ];
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          colorScheme: colors,
          scaffoldBackgroundColor: background,
        ),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(360, 780),
            textScaler: TextScaler.linear(1.4),
          ),
          child: SessionPage(
            studio: connection,
            session: session,
            compose: draft,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final readable = <String, TextStyle>{};
    void readSpan(InlineSpan span, TextStyle inherited) {
      if (span is! TextSpan) return;
      final style = inherited.merge(span.style);
      if (span.text?.trim() case final String text when text.isNotEmpty) {
        readable[text] = style;
      }
      for (final child in span.children ?? const <InlineSpan>[]) {
        readSpan(child, style);
      }
    }

    for (final text in tester.widgetList<material.SelectableText>(
      find.descendant(
        of: find.byType(MarkdownBody),
        matching: find.byType(material.SelectableText),
      ),
    )) {
      readSpan(text.textSpan!, text.style ?? const TextStyle());
    }
    for (final phrase in [
      'Summary',
      'A readable reply.',
      'First answer',
      'A note',
      'Command output',
    ]) {
      final style = readable[phrase];
      expect(style, isNotNull, reason: phrase);
      final foreground = style!.color!.computeLuminance();
      final backdrop = (style.backgroundColor ?? background).computeLuminance();
      expect(
        (foreground + 0.05) / (backdrop + 0.05),
        greaterThan(4.5),
        reason: phrase,
      );
    }
    expect(readable['A readable reply.']!.fontSize, greaterThanOrEqualTo(16));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    draft.dispose();
  });

  testWidgets('slash suggestions insert a prompt without sending', (
    tester,
  ) async {
    final draft = SessionDraft();
    final connection = FixtureConnection()
      ..commands = [
        {
          'name': '/summarize',
          'detail': 'Summarize this conversation',
          'kind': 'prompt',
          'prompt': 'Summarize the key points.',
        },
        {'name': '/model', 'detail': 'Choose a model', 'kind': 'native'},
      ];
    await tester.pumpWidget(
      MaterialApp(
        home: SessionPage(studio: connection, session: session, compose: draft),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '/su');
    await tester.pump();
    expect(find.text('/model'), findsNothing);
    await tester.tap(find.text('/summarize'));
    await tester.pump();
    expect(draft.text, 'Summarize the key points.');
    expect(connection.attempts, 0);
    await tester.tap(find.byTooltip('Send follow-up'));
    await tester.pumpAndSettle();
    expect(connection.attempts, 1);
    await tester.pumpWidget(const SizedBox());
    draft.dispose();
  });

  testWidgets('saved and draft sessions appear once on a narrow screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(340, 680);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final drafts = SessionDrafts();
    drafts.forSession(session).edit('Unfinished');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SessionDirectory(
            snapshot: {
              'accounts': [
                {
                  'id': 'secondary',
                  'name': 'Claude · Secondary',
                  'provider': 'Claude Code',
                },
              ],
              'sessions': [
                {...session, 'bookmarked': true},
                {
                  ...session,
                  'title': 'A saved session',
                  'reference': 'saved-ref',
                  'bookmarked': true,
                },
              ],
            },
            drafts: drafts,
            refresh: () async {},
            open: (_, _) async {},
          ),
        ),
      ),
    );
    expect(find.text('Drafts'), findsOneWidget);
    expect(find.text('Saved'), findsOneWidget);
    expect(find.text('Fixture session'), findsOneWidget);
    drafts.forSession(session).edit('');
    await tester.pump();
    expect(find.text('Drafts'), findsNothing);
    expect(find.text('Fixture session'), findsOneWidget);
    await tester.tap(find.byTooltip('Filter sessions'));
    await tester.pumpAndSettle();
    expect(find.text('Apply filters'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
