import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/data/repository.dart' show FeedTab;
import 'package:solo_tube/data/static_repository.dart';
import 'package:solo_tube/features/home/home_screen.dart';
import 'package:solo_tube/features/seasonal/seasonal_controller.dart';
import 'package:solo_tube/models/level.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/theme/app_theme.dart';

import '../discover/fakes.dart' show card, memoryStore;
import '../support/fakes.dart';
import '../support/harness.dart' show loadFonts;

/// The web preview's catalog in miniature: only B1–B2 videos (review #8).
Map<String, Object?> _video(String id, double level, {double popularity = 0.5}) => {
  'id': id,
  'title': 'Video $id',
  'thumbnail_url': '',
  'duration_sec': 420,
  'published_at': '2026-12-01T10:00:00Z',
  'level': level,
  'topic_ids': [1],
  'topic_weights': {'1': 1.0},
  'popularity': popularity,
  'description': '',
  'channel': {'id': 'UCaaaaaaaaaaaaaaaaaaaaaa', 'title': 'Channel', 'thumbnail_url': ''},
};

class _Snapshot implements HttpClientAdapter {
  _Snapshot(this.videos);
  final List<Map<String, Object?>> videos;
  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    if (!o.uri.path.endsWith('/catalog.json')) return ResponseBody.fromString('not found', 404);
    return ResponseBody.fromString(
      jsonEncode({'videos': videos}),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _FeedRepo extends FakeRepo {
  _FeedRepo(this.levels);
  final List<double> levels;
  @override
  Future<FeedPage> feed(FeedTab tab, {String? cursor}) async => FeedPage([for (var i = 0; i < levels.length; i++) card('vid0000000$i', title: 'Video $i', level: levels[i])], null);
}

void main() {
  group('level fit', () {
    test('labels are relative to the learner, by CEFR band', () {
      expect(fitLabel(7.7, 3), 'Hard'); // B2 for an A2 learner
      expect(fitLabel(5.6, 3), 'A bit hard'); // B1
      expect(fitLabel(3.5, 3), 'Just right');
      expect(fitLabel(1.5, 3), 'Easy');
      expect(fitLabel(7.7, 7), 'Just right', reason: 'the same video fits a B2 learner');
      expect(bandGap(8.2, 3), 2);
      expect(bandGap(1, 5), -2);
    });

    test('nothing at the level: every video is in another band', () {
      expect(nothingAtLevel([7.2, 8.2, 7.7, 5.6], 3), isTrue);
      expect(nothingAtLevel([7.2, 3.6], 3), isFalse);
      expect(nothingAtLevel(const [], 3), isFalse, reason: 'an empty feed has its own message');
    });
  });

  group('static For You ranks the nearest level first', () {
    Future<List<String>> feedFor(double level) async {
      final local = await memoryStore({'level': level});
      final repo = StaticRepository(
        local,
        dio: Dio()..httpClientAdapter = _Snapshot([_video('b2hard01', 8.2, popularity: 1), _video('b1easy01', 5.6, popularity: 0), _video('b2mid001', 7.2)]),
        base: 'http://snapshot',
      );
      return [for (final v in (await repo.feed(FeedTab.forYou)).items) v.id];
    }

    test('an A2 learner gets the B1 video before the B2 ones, even if less popular', () async {
      expect((await feedFor(3)).first, 'b1easy01');
    });

    test('a B2 learner gets B2 first, then a step down', () async {
      expect((await feedFor(7.5)).last, 'b1easy01');
    });
  });

  group('Home says when nothing is at the level', () {
    Future<void> pump(WidgetTester tester, List<double> levels, {double level = 3, bool light = false}) async {
      await tester.runAsync(loadFonts);
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({'level': level});
      final local = LocalStore(await SharedPreferences.getInstance());
      final c = ProviderContainer(
        overrides: [
          localStoreProvider.overrideWithValue(local),
          repositoryProvider.overrideWithValue(_FeedRepo(levels)),
          seasonalPreviewProvider.overrideWithValue('none'),
        ],
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(theme: buildTheme(light ? Brightness.light : Brightness.dark), home: const HomeScreen()),
        ),
      );
      await tester.pumpAndSettle();
    }

    for (final light in [false, true]) {
      testWidgets('A2 learner, only B1–B2 videos: an honest note above the cards (${light ? 'light' : 'dark'})', (tester) async {
        await pump(tester, [5.6, 7.2, 8.2], light: light);
        expect(find.byKey(const ValueKey('level-gap-notice')), findsOneWidget);
        expect(find.text('Not many A2 videos yet'), findsOneWidget);
        expect(find.textContaining('closest to A2, a step or two harder'), findsOneWidget);
        expect(tester.getRect(find.byKey(const ValueKey('level-gap-notice'))).bottom, lessThan(tester.getTopLeft(find.text('Video 0')).dy));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('an A2 video in the feed: no note', (tester) async {
      await pump(tester, [3.5, 7.2]);
      expect(find.byKey(const ValueKey('level-gap-notice')), findsNothing);
    });

    testWidgets('a C2 learner with only easier videos is told they are easier', (tester) async {
      await pump(tester, [5.6, 7.2], level: 10);
      expect(find.textContaining('a bit easier than your level'), findsOneWidget);
    });
  });
}
