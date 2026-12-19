import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/data/api_repository.dart';
import 'package:solo_tube/data/static_repository.dart';
import 'package:solo_tube/features/explain/explain_button.dart';
import 'package:solo_tube/models/explain_dictation.dart';
import 'package:solo_tube/theme/colors.dart';
import 'package:solo_tube/widgets/sheets.dart';

import '../support/dictation_fakes.dart';

/// Serves static preview files from a map (404 for anything else).
class _FilesAdapter implements HttpClientAdapter {
  _FilesAdapter(this.files);
  final Map<String, Object> files;
  final requested = <String>[];

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    requested.add(o.path);
    final f = files[o.path];
    if (f == null) return ResponseBody.fromString('not found', 404);
    return ResponseBody.fromString(
      jsonEncode(f),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// Answers every request with [body] (status 200), as SPA hosting does for a
/// missing file.
class _RawAdapter implements HttpClientAdapter {
  _RawAdapter(this.body);
  final String body;

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async => ResponseBody.fromString(this.body, 200);

  @override
  void close({bool force = false}) {}
}

/// Records request bodies and answers with an empty explanation.
class _EchoAdapter implements HttpClientAdapter {
  _EchoAdapter(this.sent);
  final List<Object?> sent;

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    sent.add(o.data);
    return ResponseBody.fromString(
      jsonEncode({'id': 'e1', 'answer': _answer('M')}),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Map<String, Object> _answer(String meaning) => {
  'meaning': meaning,
  'points': [
    {
      'term': 'commute',
      'kind': 'word',
      'explain': 'quãng đường đi làm',
      'example': {'en': 'I commute.', 'tr': 'Tôi đi làm.'},
    },
  ],
  'tip': '',
  'suggestions': ['Give me 2 more examples'],
};

void main() {
  setUpAll(loadAppFonts);

  Future<FakeRepo> pumpButton(WidgetTester tester, {FakeRepo? repo, AuthKind auth = AuthKind.account, bool routed = false}) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final r = repo ?? FakeRepo();
    final local = await freshStore();
    await tester.pumpWidget(
      harness(
        local: local,
        repo: r,
        auth: FakeAuth(kind: auth),
        routed: routed,
        child: const Scaffold(
          body: Center(
            child: SizedBox(
              width: 180,
              child: AiExplainButton(videoId: 'vid00000001', at: 4, sentence: 'My daily commute costs more than my lunch.', focus: 'commute'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return r;
  }

  Future<void> open(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('ai-explain-button')));
    await tester.pumpAndSettle();
  }

  group('button', () {
    testWidgets('Free uses left are counted on the button, not a Premium crown (review #16)', (tester) async {
      final handle = tester.ensureSemantics();
      for (final (used, label) in [(0, '5 FREE'), (2, '3 FREE'), (3, '2 FREE')]) {
        await tester.pumpWidget(const SizedBox()); // a fresh ProviderScope each time
        await pumpButton(tester, repo: FakeRepo()..freeUsed = used);
        expect(find.text(label), findsOneWidget, reason: '$used used');
        expect(find.byIcon(Icons.workspace_premium_outlined), findsNothing, reason: 'not labelled a Premium feature while free uses are left');
        expect(find.bySemanticsLabel('Premium feature'), findsNothing);
        expect(find.text('AI explain'), findsOneWidget);
      }
      expect(find.bySemanticsLabel(RegExp('2 free uses left')), findsOneWidget);
      handle.dispose();
    });

    testWidgets('"1 FREE" when one use is left, the crown again when none are', (tester) async {
      await pumpButton(tester, repo: FakeRepo()..freeUsed = 4);
      expect(find.text('1 FREE'), findsOneWidget);
      expect(find.byIcon(Icons.workspace_premium_outlined), findsNothing);
      await tester.pumpWidget(const SizedBox()); // a fresh ProviderScope
      await pumpButton(tester, repo: FakeRepo()..freeUsed = 5);
      expect(find.textContaining('FREE'), findsNothing);
      expect(find.byIcon(Icons.workspace_premium_outlined), findsOneWidget);
    });

    testWidgets('Premium: no badge, no crown', (tester) async {
      await pumpButton(tester, repo: FakeRepo()..premium = true);
      expect(find.text('5 FREE'), findsNothing);
      expect(find.byIcon(Icons.workspace_premium_outlined), findsNothing);
    });
  });

  group('sheet', () {
    testWidgets('explains the sentence in the native language', (tester) async {
      final repo = await pumpButton(tester);
      await open(tester);
      expect(repo.explainCalls.single, startsWith('vid00000001|null|4.0|commute|'));
      expect(find.text('AI explain'), findsWidgets);
      expect(find.text('“My daily commute costs more than my lunch.”'), findsOneWidget);
      expect(find.textContaining('Ý chính:', findRichText: true), findsOneWidget);
      expect(find.textContaining('quãng đường đi làm hằng ngày', findRichText: true), findsOneWidget);
      expect(find.textContaining('I commute by train.', findRichText: true), findsOneWidget);
      expect(find.textContaining('Mẹo:', findRichText: true), findsOneWidget);
      expect(find.text('Give me 2 more examples'), findsOneWidget);
      expect(find.textContaining('4 of 5 free left'), findsOneWidget, reason: 'QA round 4 #18: how many are left');
      // 4 of 5 left: more than 20%, so no counter.
      expect(find.text('Last free use'), findsNothing);
      // The example sentence is gold, the term bold.
      final rich = tester.widgetList<RichText>(find.byType(RichText)).map((r) => r.text).whereType<TextSpan>();
      final spans = <TextSpan>[];
      for (final t in rich) {
        t.visitChildren((s) {
          if (s is TextSpan) spans.add(s);
          return true;
        });
      }
      expect(spans.firstWhere((s) => s.text == 'I commute by train.').style?.color, StColors.gold);
      expect(spans.firstWhere((s) => s.text == 'danh từ').style?.fontWeight, FontWeight.w700);
    });

    testWidgets('last free use badge', (tester) async {
      await pumpButton(tester, repo: FakeRepo()..freeUsed = 4);
      await open(tester);
      expect(find.text('Last free use'), findsOneWidget);
    });

    testWidgets('re-opening a sentence explained before, with no uses left: no "Last free use"', (tester) async {
      await pumpButton(
        tester,
        repo: FakeRepo()
          ..freeUsed = 5
          ..chargesExplain = false,
      );
      await open(tester);
      expect(find.textContaining('Ý chính:', findRichText: true), findsOneWidget);
      expect(find.text('Last free use'), findsNothing);
      expect(find.text('No free uses left'), findsOneWidget);
    });

    testWidgets('a sentence without an answer: clear message, nothing to type into', (tester) async {
      final repo = await pumpButton(tester, repo: FakeRepo()..explainFails = ExplainFailure.fullAppOnly);
      await open(tester);
      expect(find.text('AI explain for this sentence works in the full app.'), findsOneWidget);
      expect(find.byKey(const ValueKey('explain-ask')), findsNothing);
      expect(find.bySemanticsLabel('Send'), findsNothing);
      expect(find.text('Try again'), findsNothing);
      expect(repo.freeUsed, 0);
    });

    testWidgets('the ask field looks disabled while the answer loads', (tester) async {
      final repo = FakeRepo()..explainGate = Completer<void>();
      await pumpButton(tester, repo: repo);
      await tester.tap(find.byKey(const ValueKey('ai-explain-button')));
      await tester.pump(const Duration(milliseconds: 300));
      final field = find.byKey(const ValueKey('explain-ask'));
      expect(tester.widget<TextField>(field).enabled, isFalse);
      expect(tester.widget<Opacity>(find.ancestor(of: field, matching: find.byType(Opacity)).first).opacity, lessThan(1));
      repo.explainGate!.complete();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).enabled, isTrue);
      expect(find.ancestor(of: field, matching: find.byType(Opacity)), findsNothing);
    });

    testWidgets('two follow-ups, then the input closes', (tester) async {
      final repo = await pumpButton(tester);
      await open(tester);
      await tester.tap(find.text('Give me 2 more examples'));
      await tester.pumpAndSettle();
      expect(repo.followupCalls.single, startsWith('e1|Give me 2 more examples|'));
      expect(repo.followupCalls.single, endsWith('|commute'), reason: 'asked about the word on screen');
      expect(find.text('Give me 2 more examples'), findsOneWidget, reason: 'the question bubble');
      expect(find.textContaining('Trả lời cho "Give me 2 more examples"', findRichText: true), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('explain-ask')), 'How do I pronounce it?');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pumpAndSettle();
      expect(repo.followupCalls, hasLength(2));
      final field = tester.widget<TextField>(find.byKey(const ValueKey('explain-ask')));
      expect(field.enabled, isFalse);
      expect(field.decoration?.hintText, 'No follow-up questions left');
    });

    testWidgets('follow-up error can be retried with the same key', (tester) async {
      final repo = await pumpButton(tester);
      await open(tester);
      repo.followupFails = ExplainFailure.unavailable;
      await tester.enterText(find.byKey(const ValueKey('explain-ask')), 'Why?');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pumpAndSettle();
      expect(find.text('AI explain is busy right now. Try again in a moment.'), findsOneWidget);
      repo.followupFails = null;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(repo.followupCalls, hasLength(2));
      expect(repo.followupCalls[0].split('|')[2], repo.followupCalls[1].split('|')[2]);
      expect(find.textContaining('Trả lời cho "Why?"', findRichText: true), findsOneWidget);
    });

    testWidgets('no Free uses left: the Premium sheet', (tester) async {
      final repo = await pumpButton(tester, repo: FakeRepo()..explainFails = ExplainFailure.limit);
      await open(tester);
      expect(repo.explainCalls, hasLength(1));
      expect(find.text('You’ve used your 5 free AI explanations'), findsOneWidget);
      expect(find.text('5 / 5'), findsOneWidget);
      expect(find.text('Keep using translations'), findsOneWidget);
      await tester.tap(find.text('Keep using translations'));
      await tester.pumpAndSettle();
      expect(find.text('You’ve used your 5 free AI explanations'), findsNothing);
    });

    testWidgets('guests are asked to sign in first', (tester) async {
      final repo = await pumpButton(tester, auth: AuthKind.guest);
      await open(tester);
      expect(find.text('Sign in to use AI explain'), findsOneWidget);
      expect(repo.explainCalls, isEmpty);
    });

    testWidgets('a guest\'s Sign in opens sign-in; Not now just closes', (tester) async {
      await pumpButton(tester, auth: AuthKind.guest, routed: true);
      await open(tester);
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(find.text('Sign in to use AI explain'), findsNothing);
      await open(tester);
      await tester.tap(find.text('Sign in'));
      await tester.pumpAndSettle();
      expect(find.text('Sign in to use AI explain'), findsNothing);
      expect(find.text('route:signin'), findsOneWidget);
    });

    testWidgets('busy model: try again', (tester) async {
      final repo = await pumpButton(tester, repo: FakeRepo()..explainFails = ExplainFailure.unavailable);
      await open(tester);
      expect(find.text('AI explain is busy right now. Try again in a moment.'), findsOneWidget);
      repo.explainFails = null;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Ý chính:', findRichText: true), findsOneWidget);
      // The retry reuses the opening's idempotency key: never counted twice.
      expect(repo.explainCalls[0].split('|').last, repo.explainCalls[1].split('|').last);
    });

    testWidgets('loading placeholder while the model thinks', (tester) async {
      final repo = FakeRepo()..explainGate = Completer<void>();
      await pumpButton(tester, repo: repo);
      await tester.tap(find.byKey(const ValueKey('ai-explain-button')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.bySemanticsLabel('Explaining'), findsOneWidget);
      repo.explainGate!.complete();
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Explaining'), findsNothing);
    });

    testWidgets('static preview: answer without follow-ups, note for missing answers', (tester) async {
      final repo = await pumpButton(tester, repo: FakeRepo()..followupsSupported = false);
      await open(tester);
      expect(find.text('Follow-up questions work in the full app.'), findsOneWidget);
      expect(find.byKey(const ValueKey('explain-ask')), findsNothing);
      expect(find.text('Give me 2 more examples'), findsNothing, reason: 'no follow-up chips in the preview');
      expect(repo.followupCalls, isEmpty);
      Navigator.of(tester.element(find.text('Follow-up questions work in the full app.'))).pop();
      await tester.pumpAndSettle();
      repo.explainFails = ExplainFailure.fullAppOnly;
      await open(tester);
      expect(find.text('AI explain for this sentence works in the full app.'), findsOneWidget);
      // Review #16: a one-line message is a short sheet, not 84% of the screen.
      final sheet = find.ancestor(of: find.text('AI explain for this sentence works in the full app.'), matching: find.byType(PointerInterceptor));
      expect(tester.getSize(sheet.first).height, lessThan(844 * 0.6));
    });
  });

  group('static repository', () {
    test('reads pre-generated answers, counts 5 sentences on the device', () async {
      final local = await freshStore();
      final items = [
        for (var i = 1; i <= 7; i++) {'i': i, 's': i * 2.0, 'en': 'Line $i.', 'answer': _answer('Ý $i')},
      ];
      final adapter = _FilesAdapter({
        'data/explain/vid00000001.vi.json': {'video_id': 'vid00000001', 'lang': 'vi', 'prompt_version': 'X1', 'items': items},
        'data/subs/vid00000001.vi.json': {
          'cues': [
            {'i': 1, 's': 2, 'e': 3, 'en': 'Line 1.', 'tr': 'Dòng 1.'},
          ],
        },
      });
      final dio = Dio()..httpClientAdapter = adapter;
      final repo = StaticRepository(local, dio: dio, base: 'data');
      final r = await repo.explain(videoId: 'vid00000001', at: 2.1, lang: 'vi', idempotencyKey: 'k');
      expect(r.cue, 1);
      expect(r.answer.meaning, 'Ý 1');
      expect(r.translation, 'Dòng 1.');
      expect(r.followupsSupported, isFalse);
      expect(r.quota.freeUsed, 1);
      // Same sentence again, or another word of it: free (1 use = 1 sentence).
      expect((await repo.explain(videoId: 'vid00000001', cue: 1, lang: 'vi', idempotencyKey: 'k2')).quota.freeUsed, 1);
      expect((await repo.explain(videoId: 'vid00000001', cue: 1, focus: 'line', lang: 'vi', idempotencyKey: 'k2b')).quota.freeUsed, 1);
      expect((await repo.explain(videoId: 'vid00000001', at: 2.2, focus: 'other', lang: 'vi', idempotencyKey: 'k2c')).quota.freeUsed, 1);
      for (var i = 2; i <= 5; i++) {
        await repo.explain(videoId: 'vid00000001', cue: i, lang: 'vi', idempotencyKey: 'k$i');
      }
      expect((await repo.explainQuota()).freeLeft, 0);
      await expectLater(
        repo.explain(videoId: 'vid00000001', cue: 6, lang: 'vi', idempotencyKey: 'k6'),
        throwsA(isA<ExplainException>().having((e) => e.failure, 'failure', ExplainFailure.limit)),
      );
      // Already explained sentences still open.
      expect((await repo.explain(videoId: 'vid00000001', cue: 3, lang: 'vi', idempotencyKey: 'k7')).answer.meaning, 'Ý 3');
      // A sentence with no preview answer, all uses spent: the limit, not "works in
      // the full app" (QA round 4 #18).
      await expectLater(
        repo.explain(videoId: 'vid00000001', cue: 99, lang: 'vi', idempotencyKey: 'k8'),
        throwsA(isA<ExplainException>().having((e) => e.failure, 'failure', ExplainFailure.limit)),
      );
      // The file is fetched once.
      expect(adapter.requested.where((p) => p.startsWith('data/explain')).length, 1);
      await expectLater(
        repo.explainFollowup('static:vid00000001:1', 'Why?', 'k'),
        throwsA(isA<ExplainException>().having((e) => e.failure, 'failure', ExplainFailure.fullAppOnly)),
      );
    });

    test('no file or no line: works in the full app; Premium (dev switch) is not counted', () async {
      final local = await freshStore();
      final dio = Dio()..httpClientAdapter = _FilesAdapter({});
      final repo = StaticRepository(local, dio: dio, base: 'data');
      await expectLater(
        repo.explain(videoId: 'vid00000009', cue: 1, lang: 'vi', idempotencyKey: 'k'),
        throwsA(isA<ExplainException>().having((e) => e.failure, 'failure', ExplainFailure.fullAppOnly)),
      );
      await local.mergeSettings({'dev_premium': true});
      expect((await repo.explainQuota()).premium, isTrue);
      expect(local.explainUsed, isEmpty);
    });

    test('a video without an answers file on SPA hosting (app page or odd JSON): full app, no use spent', () async {
      for (final body in ['<!DOCTYPE html><html></html>', '[1, 2]', '{"items": "x"}']) {
        final local = await freshStore();
        final dio = Dio()..httpClientAdapter = _RawAdapter(body);
        final repo = StaticRepository(local, dio: dio, base: 'data');
        await expectLater(
          repo.explain(videoId: 'm4sSThxGQL4', cue: 1, lang: 'vi', idempotencyKey: 'k'),
          throwsA(isA<ExplainException>().having((e) => e.failure, 'failure', ExplainFailure.fullAppOnly)),
          reason: body,
        );
        expect(local.explainUsed, isEmpty);
        expect((await repo.explainQuota()).freeUsed, 0);
      }
    });
  });

  group('api errors', () {
    test('server error codes map to what the app shows', () {
      DioException err(int status, String code) => DioException(
        requestOptions: RequestOptions(path: '/v1/explain'),
        response: Response(
          requestOptions: RequestOptions(path: '/v1/explain'),
          statusCode: status,
          data: {
            'error': {'code': code},
          },
        ),
      );
      expect(explainFailureOf(err(403, 'sign_in_required')), ExplainFailure.signInRequired);
      expect(explainFailureOf(err(403, 'explain_limit')), ExplainFailure.limit);
      expect(explainFailureOf(err(403, 'followup_limit')), ExplainFailure.followupLimit);
      expect(explainFailureOf(err(429, 'explain_daily_cap')), ExplainFailure.dailyCap);
      expect(explainFailureOf(err(404, 'not_found')), ExplainFailure.notFound);
      expect(explainFailureOf(err(503, 'explain_unavailable')), ExplainFailure.unavailable);
      expect(explainFailureOf(DioException(requestOptions: RequestOptions(path: '/'))), ExplainFailure.network);
    });

    test('parses a server explanation', () {
      final r = ExplainResult.fromJson({
        'id': 'e1',
        'video_id': 'vid00000001',
        'cue': 3,
        'sentence': 'S.',
        'translation': 'T.',
        'answer': _answer('M'),
        'followups': [
          {
            'q': 'Why?',
            'answer': {
              'answer': 'Vì.',
              'examples': [
                {'en': 'E.', 'tr': 'V.'},
              ],
              'suggestions': ['More?'],
            },
          },
        ],
        'followups_left': 1,
        'quota': {'premium': false, 'free_limit': 5, 'free_used': 2, 'free_left': 3},
      });
      expect(r.answer.points.single.example!.en, 'I commute.');
      expect(r.followups.single.examples.single.tr, 'V.');
      expect(r.quota.freeLeft, 3);
      expect(r.followupsSupported, isTrue);
      expect(r.focus, '');
      expect(ExplainResult.fromJson({'focus': 'commute'}).focus, 'commute');
    });

    test('a follow-up names the word whose answer is on screen', () async {
      final sent = <Object?>[];
      final dio = Dio()..httpClientAdapter = _EchoAdapter(sent);
      final repo = ApiRepository(FakeAuth(), dio: dio);
      await repo.explainFollowup('e1', 'Why?', 'key-1', focus: 'commute');
      await repo.explainFollowup('e1', 'Why?', 'key-2');
      expect(sent[0], {'question': 'Why?', 'idempotency_key': 'key-1', 'focus': 'commute'});
      expect(sent[1], {'question': 'Why?', 'idempotency_key': 'key-2'});
    });
  });

  group('a short sheet gives the explanation the room (QA round 7 iPad M2)', () {
    /// Opens AI explain from a button in a sheet kept to [room] under the player's
    /// subtitle line ([SheetRoom]; null: none) on a [size] screen.
    Future<void> openIn(WidgetTester tester, Size size, {double? room, bool followups = false}) async {
      tester.view.physicalSize = size * 2;
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final repo = FakeRepo()
        ..freeUsed = 1
        ..followupsSupported = followups;
      await tester.pumpWidget(
        harness(
          local: await freshStore(),
          repo: repo,
          auth: FakeAuth(kind: AuthKind.account),
          child: Scaffold(
            body: SheetRoom(
              maxHeight: room,
              child: const Center(
                child: SizedBox(
                  width: 180,
                  child: AiExplainButton(videoId: 'vid00000001', at: 4, sentence: 'My daily commute costs more than my lunch.', focus: 'commute'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ai-explain-button')));
      await tester.pumpAndSettle();
    }

    Finder inList(Finder f) => find.descendant(of: find.byType(Scrollable), matching: f);

    /// How tall the scrolling part of the sheet is.
    double listHeight(WidgetTester tester) => tester.getSize(find.descendant(of: find.byKey(const ValueKey('explain-sheet')), matching: find.byType(Scrollable)).first).height;

    for (final size in const [Size(1024, 768), Size(1180, 820)]) {
      testWidgets('${size.width.toInt()}x${size.height.toInt()} under the subtitle line: no quote, the rest scrolls after the answer', (tester) async {
        await openIn(tester, size, room: 320);
        expect(tester.getSize(find.byKey(const ValueKey('explain-sheet'))).height, lessThanOrEqualTo(320));
        expect(find.byKey(const ValueKey('explain-quote')), findsNothing, reason: 'the line is in view above the sheet');
        expect(inList(find.byKey(const ValueKey('explain-quota'))), findsOneWidget, reason: 'scrolls with the answer');
        expect(inList(find.byKey(const ValueKey('explain-full-app'))), findsOneWidget);
        // Most of the sheet is the answer (it was about 130 px: two lines).
        expect(listHeight(tester), greaterThan(220));
        final answer = tester.getRect(find.textContaining('commute', findRichText: true).first);
        final list = tester.getRect(find.descendant(of: find.byKey(const ValueKey('explain-sheet')), matching: find.byType(Scrollable)).first);
        expect(answer.top, greaterThanOrEqualTo(list.top));
        expect(answer.bottom, lessThanOrEqualTo(list.bottom), reason: 'the first point is in view without scrolling');
      });
    }

    testWidgets('short with follow-ups: the question field stays pinned, the quota row scrolls', (tester) async {
      await openIn(tester, const Size(1024, 768), room: 320, followups: true);
      expect(find.byKey(const ValueKey('explain-ask')), findsOneWidget);
      expect(inList(find.byKey(const ValueKey('explain-ask'))), findsNothing);
      // At the end of the answer and its suggested questions.
      final list = find.descendant(of: find.byKey(const ValueKey('explain-sheet')), matching: find.byType(Scrollable)).first;
      await tester.dragUntilVisible(find.byKey(const ValueKey('explain-quota')), list, const Offset(0, -80));
      expect(inList(find.byKey(const ValueKey('explain-quota'))), findsOneWidget);
      expect(listHeight(tester), greaterThan(150));
    });

    testWidgets('a phone held sideways (short, no subtitle line above): the quote stays', (tester) async {
      await openIn(tester, const Size(844, 390));
      expect(find.byKey(const ValueKey('explain-quote')), findsOneWidget);
      expect(inList(find.byKey(const ValueKey('explain-quota'))), findsOneWidget);
    });

    testWidgets('a tall sheet keeps the quote, and the quota row and the note pinned', (tester) async {
      await openIn(tester, const Size(390, 844));
      expect(find.byKey(const ValueKey('explain-quote')), findsOneWidget);
      expect(find.byKey(const ValueKey('explain-quota')), findsOneWidget);
      expect(inList(find.byKey(const ValueKey('explain-quota'))), findsNothing);
      expect(inList(find.byKey(const ValueKey('explain-full-app'))), findsNothing);
      expect(find.byKey(const ValueKey('explain-full-app')), findsOneWidget);
    });
  });
}
