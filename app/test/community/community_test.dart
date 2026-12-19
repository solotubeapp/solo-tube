import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/core/connectivity.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/core/streak.dart' show clockProvider;
import 'package:solo_tube/data/community_repository.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/auth/guest_prompt.dart';
import 'package:solo_tube/features/channel_vote/channel_vote_controller.dart';
import 'package:solo_tube/features/channel_vote/channel_vote_screen.dart';
import 'package:solo_tube/features/offline/offline_view.dart';
import 'package:solo_tube/features/player/video_unavailable.dart';
import 'package:solo_tube/models/community_models.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/theme/app_theme.dart';
import 'package:solo_tube/widgets/common.dart' show VideoThumb;

import '../discover/fakes.dart' show card;
import '../support/contrast.dart';
import '../support/fakes.dart';
import '../support/harness.dart' show loadFonts;

final now = DateTime.utc(2026, 12, 18, 2); // Friday 09:00 in Vietnam
final weekStart = DateTime.utc(2026, 12, 13, 17); // Monday Dec 14, 00:00 ICT

ChannelSuggestion cand(int id, String title, int votes, {bool voted = false}) =>
    ChannelSuggestion(id: id, title: title, channelId: 'UC$id', handle: '@c$id', levelLabel: 'B1', topicId: 1, votes: votes, voted: voted);

ChannelVoteBoard makeBoard({
  bool canVote = true,
  bool readOnly = false,
  int votesLeft = 3,
  List<ChannelSuggestion>? candidates,
  List<ChannelSuggestion> mine = const [],
}) {
  final c = candidates ?? [cand(1, 'Easy English Kitchen', 512), cand(2, 'Tech in 10 Minutes', 398), cand(3, 'Slow News Daily', 214)];
  return ChannelVoteBoard(
    weekStart: weekStart,
    endsAt: weekStart.add(const Duration(days: 7)),
    votesLeft: votesLeft,
    totalVotes: c.fold(0, (s, x) => s + x.votes),
    canVote: canVote,
    readOnly: readOnly,
    candidates: c,
    mySuggestions: mine,
    winners: [ChannelSuggestion(id: 9, title: 'Morning Walks London', channelId: 'UC9', status: 'won', wonWeek: DateTime.utc(2026, 12, 6, 17))],
  );
}

class CommunityRepo extends FakeRepo implements CommunityRepository {
  CommunityRepo({ChannelVoteBoard? board}) : board = board ?? _default();
  static ChannelVoteBoard _default() => makeBoard();
  ChannelVoteBoard board;
  Object? boardError;
  final votes = <(int, bool)>[];
  final suggestions = <String>[];
  final reports = <(String, UnavailableReason)>[];
  Object? voteError;
  Completer<void>? voteGate;
  SuggestResult Function(String)? onSuggest;
  int loads = 0;

  @override
  Future<ChannelVoteBoard> channelVote() async {
    loads++;
    if (boardError != null) throw boardError!;
    return board;
  }

  @override
  Future<VoteResult> voteChannel(int id, bool vote) async {
    votes.add((id, vote));
    await voteGate?.future;
    if (voteError != null) throw voteError!;
    final c = board.candidates.firstWhere((c) => c.id == id);
    return VoteResult(votes: c.votes + (vote ? 1 : -1) + 10, votesLeft: board.votesLeft - (vote ? 1 : -1), voted: vote);
  }

  @override
  Future<SuggestResult> suggestChannel(String input) async {
    suggestions.add(input);
    return onSuggest!(input);
  }

  @override
  Future<List<VideoCard>> seasonalPlaylist(String packId) async => [];

  @override
  Future<void> reportUnavailable(String videoId, UnavailableReason reason) async => reports.add((videoId, reason));
}

class SignInAuth extends FakeAuth {
  SignInAuth() : super();
  int google = 0;
  @override
  bool get supportsGoogle => true;
  @override
  bool get supportsApple => true;
  @override
  bool get supportsEmail => true;
  @override
  Future<void> signInWithGoogle() async {
    google++;
    switchTo(const AuthState(AuthKind.account, uid: 'u1', email: 'a@b.c'));
  }
}

class Pumped {
  Pumped(this.container, this.repo, this.router);
  final ProviderContainer container;
  final CommunityRepo repo;
  final GoRouter router;
}

Future<Pumped> pumpScreen(
  WidgetTester tester,
  Widget Function() screen, {
  CommunityRepo? repo,
  AuthService? auth,
  bool light = false,
  List<Override> overrides = const [],
}) async {
  await tester.runAsync(loadFonts);
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final local = LocalStore(await SharedPreferences.getInstance());
  repo ??= CommunityRepo();
  final c = ProviderContainer(
    overrides: [
      localStoreProvider.overrideWithValue(local),
      authServiceProvider.overrideWithValue(auth ?? FakeAuth()),
      repositoryProvider.overrideWithValue(repo),
      clockProvider.overrideWithValue(() => now),
      ...overrides,
    ],
  );
  addTearDown(c.dispose);
  Widget placeholder(String name) => Scaffold(body: Center(child: Text('route:$name')));
  final router = GoRouter(
    initialLocation: '/x',
    routes: [
      GoRoute(path: '/x', builder: (_, _) => screen()),
      GoRoute(path: '/signin', builder: (_, _) => placeholder('signin')),
      GoRoute(path: '/profile', builder: (_, _) => placeholder('profile')),
      GoRoute(path: '/home', builder: (_, _) => placeholder('home')),
      GoRoute(path: '/words', builder: (_, _) => placeholder('words')),
      GoRoute(path: '/channel/:id', builder: (_, s) => placeholder('channel ${s.pathParameters['id']}')),
      GoRoute(path: '/watch/:id', builder: (_, s) => placeholder('watch ${s.pathParameters['id']}')),
    ],
  );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: MaterialApp.router(
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark),
        themeMode: light ? ThemeMode.light : ThemeMode.dark,
        routerConfig: router,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return Pumped(c, repo, router);
}

/// Every text on screen reaches 4.5:1 on the fill behind it (where one can be read).
void expectReadable(WidgetTester tester, String why) {
  // Icons are graphics (3:1), and thumbnails draw their badges over the image.
  final skip = {
    ...find.descendant(of: find.byType(Icon), matching: find.byType(RichText)).evaluate().map((e) => e.renderObject),
    ...find.descendant(of: find.byType(VideoThumb), matching: find.byType(RichText)).evaluate().map((e) => e.renderObject),
  };
  for (final e in find.byType(RichText).evaluate()) {
    final ro = e.renderObject! as RenderParagraph;
    if (skip.contains(ro)) continue;
    final color = ro.text.style?.color;
    final bg = backgroundOf(ro);
    if (color == null || bg == null || color.a < 1 || ro.text.toPlainText().trim().isEmpty) continue;
    expect(contrastRatio(color, bg), greaterThanOrEqualTo(4.5), reason: '$why: "${ro.text.toPlainText()}"');
  }
}

ChannelVoteScreen voteScreen() => ChannelVoteScreen(now: () => now);

void main() {
  setUp(VideoUnavailableView.reported.clear);

  group('Channel vote', () {
    for (final light in [false, true]) {
      testWidgets('board, votes left, winners (${light ? 'light' : 'dark'})', (tester) async {
        await pumpScreen(tester, voteScreen, light: light);
        expect(find.text('Channel vote'), findsOneWidget);
        expect(find.text('This week’s vote'), findsOneWidget);
        expect(find.textContaining('Ends in 2 days'), findsOneWidget);
        expect(find.textContaining('1,124 votes'), findsOneWidget);
        expect(find.text('Easy English Kitchen'), findsOneWidget);
        expect(find.text('512'), findsOneWidget);
        await tester.scrollUntilVisible(find.text('Morning Walks London'), 200, scrollable: find.byType(Scrollable).first);
        expect(find.text('Added to Solo Tube'), findsOneWidget);
        expect(tester.takeException(), isNull);
        expectReadable(tester, light ? 'light' : 'dark');
      });
    }

    testWidgets('each bar fills in proportion to its votes (6 px tall, share of the track)', (tester) async {
      await pumpScreen(tester, voteScreen);
      for (final (id, votes) in [(1, 512), (2, 398), (3, 214)]) {
        final bar = find.byKey(ValueKey('vote-bar-$id'));
        final fill = tester.getSize(find.descendant(of: bar, matching: find.byType(ColoredBox)));
        final track = tester.getSize(find.ancestor(of: bar, matching: find.byType(Stack)).first);
        expect(fill.height, 6, reason: 'fill must be as tall as the track');
        expect(fill.width, closeTo(track.width * votes / 1124, 0.5));
        expect(
          tester.getTopLeft(find.descendant(of: bar, matching: find.byType(ColoredBox))).dx,
          tester.getTopLeft(find.ancestor(of: bar, matching: find.byType(Stack)).first).dx,
        );
      }
    });

    testWidgets('a vote counts at once, then takes the server numbers; a second tap takes it back', (tester) async {
      final repo = CommunityRepo()..voteGate = Completer();
      final p = await pumpScreen(tester, voteScreen, repo: repo);
      await tester.tap(find.text('Tech in 10 Minutes'));
      await tester.pump();
      expect(find.text('399'), findsOneWidget, reason: 'optimistic');
      repo.voteGate!.complete();
      await tester.pumpAndSettle();
      expect(find.text('409'), findsOneWidget, reason: 'server count');
      expect(p.container.read(channelVoteProvider).board!.votesLeft, 2);
      expect(repo.votes, [(2, true)]);

      repo.board = repo.board.copyWith(candidates: [for (final c in repo.board.candidates) c.id == 2 ? c.withVote(votes: 409, voted: true) : c]);
      await tester.tap(find.text('Tech in 10 Minutes'));
      await tester.pumpAndSettle();
      expect(repo.votes.last, (2, false));
    });

    testWidgets('no votes left: the vote is not sent and the limit is explained', (tester) async {
      final repo = CommunityRepo(board: makeBoard(votesLeft: 0));
      await pumpScreen(tester, voteScreen, repo: repo);
      expect(find.textContaining('You’ve used your 3 votes'), findsOneWidget);
      await tester.tap(find.text('Slow News Daily'));
      await tester.pump();
      expect(repo.votes, isEmpty);
      expect(find.textContaining('Take one back to vote for another channel'), findsOneWidget);
    });

    testWidgets('a refused vote is rolled back and the reason shown', (tester) async {
      final repo = CommunityRepo()..voteError = const ChannelVoteException('vote_limit', 'You’ve used your 3 votes this week.');
      await pumpScreen(tester, voteScreen, repo: repo);
      await tester.tap(find.text('Slow News Daily'));
      await tester.pumpAndSettle();
      expect(find.text('214'), findsOneWidget);
      expect(find.text('You’ve used your 3 votes this week.'), findsOneWidget);
    });

    testWidgets('a vote lost on the way is rolled back and the learner asked to try again', (tester) async {
      final repo = CommunityRepo()..voteError = Exception('connection reset');
      await pumpScreen(tester, voteScreen, repo: repo);
      await tester.tap(find.text('Slow News Daily'));
      await tester.pumpAndSettle();
      expect(repo.votes, hasLength(1));
      expect(find.text('214'), findsOneWidget, reason: 'the count it had');
      expect(find.text('Couldn’t send your vote. Check your connection and try again.'), findsOneWidget);
    });

    testWidgets('guests get the sign-in sheet instead of a vote', (tester) async {
      final repo = CommunityRepo(board: makeBoard(canVote: false));
      await pumpScreen(tester, voteScreen, repo: repo, auth: SignInAuth());
      await tester.tap(find.text('Easy English Kitchen'));
      await tester.pumpAndSettle();
      expect(find.text('Sign in to vote'), findsOneWidget);
      expect(find.text('Continue with Apple'), findsOneWidget);
      expect(find.text('Continue with Google'), findsOneWidget);
      expect(find.text('Continue with email'), findsOneWidget);
      expect(repo.votes, isEmpty);
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(find.text('Sign in to vote'), findsNothing);
    });

    testWidgets('signing in from the sheet reloads the board where the learner is', (tester) async {
      final auth = SignInAuth();
      final repo = CommunityRepo(board: makeBoard(canVote: false));
      await pumpScreen(tester, voteScreen, repo: repo, auth: auth);
      final loads = repo.loads;
      await tester.tap(find.text('Easy English Kitchen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue with Google'));
      await tester.pumpAndSettle();
      expect(auth.google, 1);
      expect(find.text('Sign in to vote'), findsNothing);
      expect(find.text('This week’s vote'), findsOneWidget);
      expect(repo.loads, loads + 1);
    });

    testWidgets('email sign-in continues on the sign-in screen', (tester) async {
      await pumpScreen(
        tester,
        voteScreen,
        repo: CommunityRepo(board: makeBoard(canVote: false)),
        auth: SignInAuth(),
      );
      await tester.tap(find.text('Easy English Kitchen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue with email'));
      await tester.pumpAndSettle();
      expect(find.text('route:signin'), findsOneWidget);
    });

    testWidgets('static preview: a sample, nothing is sent', (tester) async {
      final repo = CommunityRepo(board: makeBoard(readOnly: true, canVote: false));
      await pumpScreen(tester, voteScreen, repo: repo, light: true);
      expect(find.textContaining('This preview shows a sample vote'), findsOneWidget);
      await tester.tap(find.text('Easy English Kitchen'));
      await tester.pump();
      expect(find.textContaining('Voting works in the Solo Tube app'), findsOneWidget);
      expect(repo.votes, isEmpty);
      expect(find.text('Sign in to vote'), findsNothing);
    });

    testWidgets('suggesting: added, waiting for review, refused', (tester) async {
      final repo = CommunityRepo();
      repo.onSuggest = (input) => switch (input) {
        '@newchannel' => SuggestResult(suggestion: const ChannelSuggestion(id: 20, title: 'New Channel')),
        '@later' => SuggestResult(
          suggestion: const ChannelSuggestion(id: 21, title: '', input: '@later', status: 'pending_review'),
        ),
        _ => throw const ChannelVoteException('shorts_only', 'This channel only posts Shorts.'),
      };
      await pumpScreen(tester, voteScreen, repo: repo);
      final field = find.byType(TextField);
      await tester.scrollUntilVisible(field, 200, scrollable: find.byType(Scrollable).first);

      await tester.enterText(field, '  @newchannel ');
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();
      expect(repo.suggestions, ['@newchannel']);
      expect(find.text('Thanks! New Channel is now in this week’s vote.'), findsOneWidget);
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);

      await tester.enterText(field, '@later');
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();
      expect(find.text('Thanks! We’ll check @later and add it to the vote.'), findsOneWidget);

      await tester.enterText(field, 'youtube.com/@shorts');
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();
      expect(find.text('This channel only posts Shorts.'), findsOneWidget);
      expect(tester.widget<TextField>(field).controller!.text, 'youtube.com/@shorts', reason: 'kept to fix');
    });

    testWidgets('your suggestions with their status; an empty vote; Enter sends; winners open their channel', (tester) async {
      final repo = CommunityRepo(
        board: makeBoard(
          candidates: const [],
          mine: const [
            ChannelSuggestion(id: 30, title: '', input: '@waiting', status: 'pending_review'),
            ChannelSuggestion(id: 31, title: 'Kids Songs', status: 'rejected', statusReason: 'made_for_kids'),
            ChannelSuggestion(id: 32, title: '', handle: '@admin', status: 'rejected', statusReason: 'Duplicate of another channel'),
            ChannelSuggestion(id: 33, title: 'Plain No', status: 'rejected'),
          ],
        ),
      );
      repo.onSuggest = (input) => SuggestResult(suggestion: const ChannelSuggestion(id: 40, title: 'Typed'));
      await pumpScreen(tester, voteScreen, repo: repo);
      expect(find.text('No channels in the vote yet. Suggest one below.'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Plain No'), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text('Your suggestions'), findsOneWidget);
      expect(find.text('@waiting'), findsOneWidget);
      expect(find.text('Waiting for review'), findsOneWidget);
      expect(find.text('Not added · made for kids'), findsOneWidget);
      expect(find.text('@admin'), findsOneWidget);
      expect(find.text('Not added · Duplicate of another channel'), findsOneWidget, reason: 'an admin reason as written');
      expect(find.text('Not added'), findsOneWidget);

      final field = find.byType(TextField);
      await tester.scrollUntilVisible(field, -200, scrollable: find.byType(Scrollable).first);
      await tester.enterText(field, '@typed');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pumpAndSettle();
      expect(repo.suggestions, ['@typed']);

      await tester.scrollUntilVisible(find.text('Morning Walks London'), 200, scrollable: find.byType(Scrollable).first);
      await tester.tap(find.text('Morning Walks London'));
      await tester.pumpAndSettle();
      expect(find.text('route:channel UC9'), findsOneWidget);
    });

    testWidgets('offline: a message with Try again', (tester) async {
      final repo = CommunityRepo()..boardError = offlineError();
      await pumpScreen(tester, voteScreen, repo: repo);
      expect(find.text('You’re offline'), findsOneWidget);
      repo.boardError = null;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('This week’s vote'), findsOneWidget);
    });

    test('formatting', () {
      expect(groupThousands(1124), '1,124');
      expect(groupThousands(12), '12');
      expect(endsIn(weekStart.add(const Duration(days: 7)), now), 'Ends in 2 days');
      expect(endsIn(now.add(const Duration(hours: 5)), now), 'Ends in 5 hours');
      expect(endsIn(now.add(const Duration(minutes: 5)), now), 'Ends soon');
    });
  });

  group('Offline', () {
    for (final light in [false, true]) {
      testWidgets('offline screen with saved words to review (${light ? 'light' : 'dark'})', (tester) async {
        var retried = 0;
        final p = await pumpScreen(
          tester,
          () => Scaffold(body: OfflineView(onRetry: () async => retried++)),
          light: light,
          overrides: [networkProbeProvider.overrideWithValue(() async => false)],
        );
        expect(find.text('You’re offline'), findsOneWidget);
        expect(tester.takeException(), isNull);
        expectReadable(tester, light ? 'light' : 'dark');
        await tester.tap(find.text('Try again'));
        await tester.pumpAndSettle();
        expect(retried, 0, reason: 'the probe failed: still offline');
        expect(p.container.read(networkStatusProvider).online, isFalse);
      });
    }

    testWidgets('the banner shows while offline and goes away once the server answers', (tester) async {
      var reachable = false;
      final p = await pumpScreen(
        tester,
        () => Scaffold(
          body: Column(
            children: [
              OfflineBanner(onRetry: () async {}),
              const Expanded(child: Text('cached feed')),
            ],
          ),
        ),
        overrides: [networkProbeProvider.overrideWithValue(() async => reachable)],
      );
      expect(find.textContaining('offline'), findsNothing);
      p.container.read(networkStatusProvider.notifier).report(offlineError());
      await tester.pumpAndSettle();
      expect(find.textContaining('offline'), findsOneWidget);
      expect(find.text('cached feed'), findsOneWidget, reason: 'cached content stays');
      reachable = true;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.textContaining('offline'), findsNothing);
    });

    test('NetworkStatusNotifier: only network errors count; probes back off until the server answers', () {
      fakeAsync((async) {
        var reachable = false;
        var probes = 0;
        final c = ProviderContainer(
          overrides: [
            networkProbeProvider.overrideWithValue(() async {
              probes++;
              return reachable;
            }),
          ],
        );
        final n = c.read(networkStatusProvider.notifier);
        n.report(httpError(500));
        expect(c.read(networkStatusProvider).online, isTrue, reason: 'the server answered');
        n.report(offlineError());
        expect(c.read(networkStatusProvider).online, isFalse);
        async.elapse(const Duration(seconds: 5));
        expect(probes, 1);
        async.elapse(const Duration(seconds: 9));
        expect(probes, 1, reason: 'second probe after 10 s');
        async.elapse(const Duration(seconds: 1));
        expect(probes, 2);
        reachable = true;
        async.elapse(const Duration(seconds: 20));
        expect(probes, 3);
        expect(c.read(networkStatusProvider).online, isTrue);
        async.elapse(const Duration(minutes: 5));
        expect(probes, 3, reason: 'no probes while online');
        c.dispose();
      });
    });

    test('isNetworkError', () {
      expect(isNetworkError(offlineError()), isTrue);
      expect(isNetworkError(httpError(404)), isFalse);
      expect(isNetworkError(StateError('x')), isFalse);
    });
  });

  group('Video unavailable', () {
    final related = [card('rel00000001', title: 'A similar video'), card('rel00000002', title: 'Another one')];

    for (final light in [false, true]) {
      testWidgets('explains, offers similar videos, reports once (${light ? 'light' : 'dark'})', (tester) async {
        final repo = CommunityRepo();
        await pumpScreen(
          tester,
          () => Scaffold(
            body: VideoUnavailableView(videoId: 'gone0000001', reason: UnavailableReason.embedDisabled, related: Future.value(related)),
          ),
          repo: repo,
          light: light,
        );
        expect(find.text('This video can’t play in Solo Tube'), findsOneWidget);
        expect(find.text('Watch something similar'), findsOneWidget);
        expect(find.text('A similar video'), findsOneWidget);
        expect(repo.reports, [('gone0000001', UnavailableReason.embedDisabled)]);
        expect(tester.takeException(), isNull);
        expectReadable(tester, light ? 'light' : 'dark');

        await tester.pumpWidget(const SizedBox());
        await pumpScreen(
          tester,
          () => Scaffold(
            body: VideoUnavailableView(videoId: 'gone0000001', reason: UnavailableReason.embedDisabled, related: Future.value(related)),
          ),
          repo: repo,
          light: light,
        );
        expect(repo.reports, hasLength(1), reason: 'one report per video per session');
        VideoUnavailableView.reported.clear();
      });
    }

    testWidgets('a video the backend already removed is not reported; tapping an alternative opens it', (tester) async {
      final repo = CommunityRepo();
      await pumpScreen(
        tester,
        () => Scaffold(
          body: VideoUnavailableView(videoId: 'gone0000002', reason: UnavailableReason.removed, related: Future.value(related), report: false),
        ),
        repo: repo,
      );
      expect(find.text('This video isn’t available anymore'), findsOneWidget);
      expect(repo.reports, isEmpty);
      await tester.tap(find.text('Another one'));
      await tester.pumpAndSettle();
      expect(find.text('route:watch rel00000002'), findsOneWidget);
    });

    test('player errors map to reasons', () {
      for (final r in UnavailableReason.values) {
        final (title, body) = unavailableCopy(r);
        expect(title, isNotEmpty);
        expect(body, isNotEmpty);
      }
    });
  });

  group('Guest prompt', () {
    testWidgets('shown once, with the design’s three ways in; Not now closes it', (tester) async {
      final auth = SignInAuth();
      late WidgetRef ref;
      await pumpScreen(
        tester,
        () => Scaffold(
          body: Consumer(
            builder: (context, r, _) {
              ref = r;
              return Center(
                child: TextButton(onPressed: () => showGuestPrompt(context, r), child: const Text('save')),
              );
            },
          ),
        ),
        auth: auth,
        light: true,
      );
      await tester.tap(find.text('save'));
      await tester.pumpAndSettle();
      expect(find.text('Sign in to keep your words'), findsOneWidget);
      expect(find.text('Continue with Apple'), findsOneWidget);
      expectReadable(tester, 'guest prompt light');
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(find.byType(SignInSheet), findsNothing);
      await tester.tap(find.text('save'));
      await tester.pumpAndSettle();
      expect(find.byType(SignInSheet), findsNothing, reason: 'only the first time');
      expect(ref.read(localStoreProvider).settings['guest_prompt_shown'], true);
    });

    Future<void> openSheet(WidgetTester tester, AuthService auth) async {
      await pumpScreen(
        tester,
        () => Scaffold(
          body: Consumer(
            builder: (context, r, _) => TextButton(
              onPressed: () => showSignInSheet(context, r, icon: Icons.how_to_vote_rounded, title: 'Sign in to vote', body: 'Body'),
              child: const Text('open'),
            ),
          ),
        ),
        auth: auth,
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('a sign-in that fails says why, and the buttons work again', (tester) async {
      final auth = _FailingAuth()..error = const AuthException('That Google account is disabled.');
      await openSheet(tester, auth);
      await tester.tap(find.text('Continue with Google'));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget, reason: 'busy while Google answers');
      auth.gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('That Google account is disabled.'), findsOneWidget);
      expect(find.text('Continue with Google'), findsOneWidget);
      expect(find.byType(SignInSheet), findsOneWidget);
    });

    testWidgets("Google's mark is drawn in its four colours and never repainted", (tester) async {
      await openSheet(tester, SignInAuth());
      final mark = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is GoogleMarkPainter);
      expect(
        mark,
        paints
          ..arc(color: const Color(0xFFEA4335))
          ..arc(color: const Color(0xFFFBBC05))
          ..arc(color: const Color(0xFF34A853))
          ..arc(color: const Color(0xFF4285F4))
          ..rect(color: const Color(0xFF4285F4)),
      );
      expect(const GoogleMarkPainter().shouldRepaint(const GoogleMarkPainter()), isFalse);
    });

    testWidgets('an unexpected failure says something went wrong', (tester) async {
      final auth = _FailingAuth()..error = StateError('plugin');
      auth.gate.complete();
      await openSheet(tester, auth);
      await tester.tap(find.text('Continue with Google'));
      await tester.pumpAndSettle();
      expect(find.text('Something went wrong. Please try again.'), findsOneWidget);
    });

    testWidgets('a preview without sign-in says so', (tester) async {
      await pumpScreen(
        tester,
        () => Scaffold(
          body: Consumer(
            builder: (context, r, _) => TextButton(
              onPressed: () => showSignInSheet(context, r, icon: Icons.how_to_vote_rounded, title: 'Sign in to vote', body: 'Body'),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Sign-in is not available in this preview.'), findsOneWidget);
      expect(find.text('Continue with Google'), findsNothing);
    });
  });
}

class _FailingAuth extends SignInAuth {
  Object error = StateError('none');
  final gate = Completer<void>();
  @override
  Future<void> signInWithGoogle() async {
    await gate.future;
    throw error;
  }
}
