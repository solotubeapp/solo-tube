import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/theme/seasonal.dart';
import 'package:solo_tube/core/growth.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/share/share_card.dart';
import 'package:solo_tube/features/share/share_screen.dart';
import 'package:solo_tube/models/clip.dart';
import 'package:solo_tube/models/growth.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/theme/app_theme.dart';
import 'package:solo_tube/widgets/logo.dart';

import '../support/fake_browser.dart';
import '../support/fakes.dart' show FakeAuth;
import '../support/harness.dart' show loadFonts;
import '../support/touch_area.dart';
import 'fakes.dart';

const _video = VideoCard(
  id: 'vid00000001',
  title: 'I tried living on \$10 a day in London',
  thumbnailUrl: '',
  durationSec: 600,
  publishedAt: null,
  level: 5,
  topicIds: [],
  channel: ChannelRef(id: 'UC1', title: 'Rail Stories', thumbnailUrl: ''),
);

const sentence = SentenceCardData(
  en: 'My daily commute costs more than my lunch.',
  native: 'Tiền đi lại mỗi ngày còn đắt hơn bữa trưa của tôi.',
  videoId: 'vid00000001',
  cue: 12,
  startSec: 258.4,
  videoTitle: 'I tried living on \$10 a day in London',
  channelTitle: 'Rail Stories',
  highlight: 'commute',
);

final cards = <ShareCardData>[
  sentence,
  const ClipCardData(
    Clip(
      id: 'c1',
      videoId: 'vid00000001',
      startSec: 30,
      endSec: 62,
      firstCue: 4,
      lastCue: 9,
      title: 'Why rent in London is so high',
      level: 5,
      quality: 0.9,
      video: _video,
    ),
  ),
  const WordCardData(
    word: 'commute',
    meaning: 'đi lại (đi làm hằng ngày)',
    ipa: '/kəˈmjuːt/',
    pos: 'noun',
    example: 'My daily commute costs more than my lunch.',
    videoId: 'vid00000001',
    at: 258,
    videoTitle: 'I tried living on \$10 a day in London',
  ),
  const StreakCardData(days: 45, best: 60, tzOffsetMinutes: 420),
];

/// Width and height from a PNG header.
(int, int) pngSize(Uint8List png) {
  final d = ByteData.sublistView(png);
  expect(png.sublist(1, 4), 'PNG'.codeUnits);
  return (d.getUint32(16), d.getUint32(20));
}

Future<ProviderContainer> _container({FakeGrowth? growth, List<Override> overrides = const []}) async {
  SharedPreferences.setMockInitialValues({});
  final local = LocalStore(await SharedPreferences.getInstance());
  final c = ProviderContainer(
    overrides: [
      localStoreProvider.overrideWithValue(local),
      authServiceProvider.overrideWithValue(FakeAuth()),
      growthRepositoryProvider.overrideWithValue(growth ?? FakeGrowth()),
      ...overrides,
    ],
  );
  addTearDown(c.dispose);
  return c;
}

/// Thumbnails (image cache) and shared files go through the temp directory.
void mockTempDir() {
  final dir = Directory.systemTemp.createTempSync('share_card_test');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (call) async => dir.path,
  );
}

void main() {
  setUp(mockTempDir);

  for (final data in cards) {
    for (final theme in [
      ShareCardTheme.dark,
      ShareCardTheme.light,
      for (final id in ['tet', 'noel', 'trung_thu'])
        for (final b in Brightness.values) ShareCardTheme.seasonal(SeasonalCatalog.builtIn(id)!, b),
    ]) {
      testWidgets(
        '${data.kind} card (${theme.brightness.name}${theme.decoration == null ? '' : ', seasonal ${theme.background.colors.first.toARGB32()}'}) renders a 1080x1920 PNG with the logo, link and QR',
        (tester) async {
          await tester.runAsync(loadFonts);
          final key = GlobalKey();
          const url = ShareUrl('https://watchsolotube.com/s/Ab3dE6gH', short: true);
          await tester.pumpWidget(
            MaterialApp(
              home: Center(
                child: FittedBox(
                  child: RepaintBoundary(
                    key: key,
                    child: ShareCard(data: data, theme: theme, url: url),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull, reason: 'nothing overflows the card');
          expect(find.byType(AppLogo), findsOneWidget);
          expect(find.byType(QrImageView), findsOneWidget);
          expect(tester.widget<QrImageView>(find.byType(QrImageView)).semanticsLabel, contains('watchsolotube.com/s/Ab3dE6gH'));
          expect(find.text('watchsolotube.com/s/Ab3dE6gH'), findsOneWidget);
          expect(find.text(data.cta), findsOneWidget);
          switch (data) {
            case SentenceCardData d:
              expect(find.textContaining(d.native), findsOneWidget);
              expect(find.textContaining('Rail Stories'), findsOneWidget);
            case WordCardData d:
              expect(find.text(d.word), findsOneWidget);
              expect(find.text(d.meaning), findsOneWidget);
            case StreakCardData d:
              expect(find.text('${d.days}'), findsOneWidget);
              expect(find.text('Best: 60 days'), findsOneWidget);
            case ClipCardData d:
              expect(find.text(d.clip.title), findsOneWidget);
          }
          final png = (await tester.runAsync(() => renderCardPng(key.currentContext!.findRenderObject()! as RenderRepaintBoundary)))!;
          expect(pngSize(png), (1080, 1920));
          expect(png.length, greaterThan(20000), reason: 'a real picture, not an empty frame');
          final out = Platform.environment['SHARE_CARD_OUT'];
          if (out != null) {
            File('$out/${data.kind}-${theme.brightness.name}${theme.decoration == null ? '' : '-${theme.background.colors.first.toARGB32()}'}.png')
                .writeAsBytesSync(png);
          }
        },
      );
    }
  }

  group('share text', () {
    final clip = (cards[1] as ClipCardData).clip;
    test('a clip names its title, or the video\'s when it has none, and the channel', () {
      expect(ClipCardData(clip).shareText, 'Why rent in London is so high · Rail Stories. Learn English with bilingual subtitles on Solo Tube:');
      final untitled = Clip(
        id: clip.id,
        videoId: clip.videoId,
        startSec: clip.startSec,
        endSec: clip.endSec,
        firstCue: clip.firstCue,
        lastCue: clip.lastCue,
        title: '',
        level: clip.level,
        quality: clip.quality,
        video: clip.video,
      );
      expect(ClipCardData(untitled).shareText, startsWith('I tried living on \$10 a day in London · Rail Stories.'));
      expect(ClipCardData(clip).title, 'A clip on Solo Tube');
      expect(ClipCardData(clip).fileName, 'solo-tube-clip.png');
    });

    test('a word and a streak', () {
      expect((cards[2] as WordCardData).shareText, 'commute — đi lại (đi làm hằng ngày). Learn English words from real YouTube videos on Solo Tube:');
      expect((cards[2] as WordCardData).title, 'A word from Solo Tube');
      expect(const WordCardData(word: 'a', meaning: 'b').cta, 'Learn it on Solo Tube');
      expect((cards[3] as StreakCardData).shareText, 'I’m on a 45-day streak learning English with real YouTube videos on Solo Tube!');
      expect(const StreakCardData(days: 0, tzOffsetMinutes: 0).shareText, 'I’m learning English with real YouTube videos on Solo Tube.');
      expect((cards[3] as StreakCardData).title, 'My Solo Tube streak');
    });
  });

  testWidgets('a clip card shows the spoken line and its translation', (tester) async {
    final clip = (cards[1] as ClipCardData).clip;
    Future<void> show(ClipCardData d) => tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: FittedBox(child: ShareCard(data: d, theme: ShareCardTheme.dark, url: null)),
        ),
      ),
    );
    await show(ClipCardData(clip, line: 'Rent is high.', lineNative: 'Tiền thuê cao.'));
    expect(find.text('“Rent is high.”'), findsOneWidget);
    expect(find.text('Tiền thuê cao.'), findsOneWidget);
    await show(ClipCardData(clip, line: 'Rent is high.'));
    expect(find.text('“Rent is high.”'), findsOneWidget);
    expect(find.text('Tiền thuê cao.'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('long text stays on the card', (tester) async {
    await tester.runAsync(loadFonts);
    final long = SentenceCardData(
      en: 'So what I really want to say is that every single thing you do here matters a lot, more than you think.',
      native: 'Vì vậy điều tôi thật sự muốn nói là mọi việc bạn làm ở đây đều rất quan trọng, quan trọng hơn bạn nghĩ rất nhiều, thật đấy.',
      videoId: 'vid00000001',
      cue: 1,
      startSec: 0,
      videoTitle: 'A very long video title that goes on and on about living in a big city on a small budget',
      channelTitle: 'A channel with a long name',
    );
    await tester.pumpWidget(
      const MaterialApp(
        home: Center(
          child: FittedBox(
            child: ShareCard(data: sentence, theme: ShareCardTheme.dark, url: null),
          ),
        ),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: FittedBox(
            child: ShareCard(data: long, theme: ShareCardTheme.light, url: const ShareUrl('https://solotube-preview.web.app/watch/vid00000001?t=12')),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('a seasonal theme plugs in through the provider (logo untouched)', (tester) async {
    await tester.runAsync(loadFonts);
    final c = await _container();
    final tet = ShareCardTheme(
      brightness: Brightness.dark,
      background: const LinearGradient(colors: [Color(0xFF7A0F14), Color(0xFF2A0507)]),
      text: Colors.white,
      muted: const Color(0xFFE8C9A0),
      native: const Color(0xFFFFD36B),
      accent: const Color(0xFFFFD36B),
      placeholder: const Color(0xFF5A1012),
      badge: 'Tết 2027',
      decoration: (_) => const Align(
        alignment: Alignment.topRight,
        child: Text('🏮', key: ValueKey('lantern')),
      ),
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: ProviderContainer(parent: c, overrides: [seasonalShareCardThemeProvider.overrideWithValue((b) => b == Brightness.dark ? tet : null)]),
        child: MaterialApp(
          theme: buildTheme(Brightness.dark),
          home: const ShareCardScreen(data: sentence),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Tết 2027'), findsOneWidget);
    expect(find.byKey(const ValueKey('lantern')), findsOneWidget);
    expect(find.byType(AppLogo), findsOneWidget);
    await tester.tap(find.text('Light'));
    await tester.pumpAndSettle();
    expect(find.text('Tết 2027'), findsNothing, reason: 'no seasonal light theme: the standard one');
  });

  group('Share screen', () {
    Future<(ProviderContainer, FakeGrowth)> pumpScreen(
      WidgetTester tester,
      ShareCardData data, {
      FakeGrowth? growth,
      bool light = false,
      List<Override> overrides = const [],
    }) async {
      await tester.runAsync(loadFonts);
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final g = growth ?? FakeGrowth();
      final c = await _container(growth: g, overrides: overrides);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            theme: buildTheme(Brightness.light),
            darkTheme: buildTheme(Brightness.dark),
            themeMode: light ? ThemeMode.light : ThemeMode.dark,
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(onPressed: () => showShareCard(context, data), child: const Text('open')),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return (c, g);
    }

    List<MethodCall> mockShare(WidgetTester tester, {bool fail = false}) {
      final calls = <MethodCall>[];
      const share = MethodChannel('dev.fluttercommunity.plus/share');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(share, (call) async {
        calls.add(call);
        if (fail) throw PlatformException(code: 'unavailable');
        return 'dev.fluttercommunity.plus/share/success';
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(share, null));
      return calls;
    }

    List<String> mockClipboard(WidgetTester tester, {bool deny = false}) {
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          if (deny) throw PlatformException(code: 'denied');
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      return copied;
    }

    for (final light in [false, true]) {
      testWidgets('asks for a short link once and prints it (${light ? 'light' : 'dark'} app)', (tester) async {
        final (_, g) = await pumpScreen(tester, sentence, light: light);
        expect(tester.takeException(), isNull);
        expect(find.text('Share'), findsWidgets);
        expect(g.linkRequests, [const SentenceShare('vid00000001', cue: 12, startSec: 258.4)]);
        expect(find.text('solo.test/s/Ab3dE6gH'), findsOneWidget);
        expect(find.text('Save image'), findsOneWidget);
        expect(find.text('Copy link'), findsOneWidget);
      });
    }

    testWidgets('the Dark / Light switch keeps its look and answers touches over the full size (QA round 4 #21)', (tester) async {
      await pumpScreen(tester, sentence);
      for (final label in ['Dark', 'Light']) {
        final drawn = find.ancestor(of: find.text(label), matching: find.byType(AnimatedContainer)).first;
        expect(tester.getSize(drawn).height, 36);
        expectTouchArea(tester, drawn, find.ancestor(of: find.text(label), matching: find.byType(GestureDetector)).first, reason: label);
      }
      // Laid out as before the larger touch area (the iOS layout, where it adds nothing).
      final track = tester.getRect(find.ancestor(of: find.text('Dark'), matching: find.byType(AnimatedContainer)).first).bottom + 4;
      expect(tester.getRect(find.text('Save image')).top - track, 78);
      expect(tester.getRect(find.byType(AspectRatio).first).bottom, 671);
    }, variant: phones);

    testWidgets('Copy link copies the short link', (tester) async {
      final copied = mockClipboard(tester);
      await pumpScreen(tester, sentence);
      await tester.tap(find.text('Copy link'));
      await tester.pumpAndSettle();
      expect(copied, ['https://solo.test/s/Ab3dE6gH']);
      expect(find.text('Link copied'), findsOneWidget);
      // The message floats above the three actions, never over their labels.
      final bar = tester.getRect(find.descendant(of: find.byType(SnackBar), matching: find.byType(Material)).first);
      for (final label in ['Share', 'Save image', 'Copy link']) {
        expect(bar.bottom, lessThanOrEqualTo(tester.getRect(find.text(label).last).top - 40), reason: '$label stays visible');
      }
      // ...and above the Dark / Light switch too (QA round 4 #20).
      for (final label in ['Dark', 'Light']) {
        expect(bar.bottom, lessThanOrEqualTo(tester.getRect(find.text(label).last).top), reason: '$label stays usable');
      }
    });

    testWidgets('Share sends the PNG and the link to the share sheet', (tester) async {
      final calls = mockShare(tester);
      await pumpScreen(tester, sentence);
      await tester.runAsync(() async {
        await tester.tap(find.text('Share').last);
        for (var i = 0; i < 20 && calls.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pump();
        }
      });
      await tester.pumpAndSettle();
      expect(calls, hasLength(1));
      final args = (calls.single.arguments as Map).cast<String, Object?>();
      expect('$args', contains('solo-tube-sentence.png'));
      expect('$args', contains('https://solo.test/s/Ab3dE6gH'));
    });

    testWidgets('without a share sheet the link is copied instead, and the learner is told', (tester) async {
      mockShare(tester, fail: true);
      final copied = mockClipboard(tester);
      await pumpScreen(tester, sentence);
      await tester.runAsync(() async {
        await tester.tap(find.text('Share').last);
        for (var i = 0; i < 20 && copied.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pump();
        }
      });
      await tester.pump();
      expect(copied, ['https://solo.test/s/Ab3dE6gH']);
      expect(find.text('Link copied. Save the image to post it as a story.'), findsOneWidget);
    });

    testWidgets('no clipboard either: says so instead of failing silently', (tester) async {
      mockClipboard(tester, deny: true);
      await pumpScreen(tester, sentence);
      await tester.tap(find.text('Copy link'));
      await tester.pumpAndSettle();
      // Under the buttons with the link to select, not a message over the card's QR
      // code (QA round 6 iPhone).
      expect(find.byType(SnackBar), findsNothing);
      final note = find.byKey(const ValueKey('share-link-note'));
      expect(find.descendant(of: note, matching: find.text("Couldn't copy the link on this device. Copy it from here:")), findsOneWidget);
      expect(find.descendant(of: note, matching: find.byType(SelectableText)), findsOneWidget);
      expect(find.descendant(of: note, matching: find.text('https://solo.test/s/Ab3dE6gH', findRichText: true)), findsOneWidget);
      final card = tester.getRect(find.byType(AspectRatio).first);
      expect(tester.getRect(note).top, greaterThanOrEqualTo(tester.getRect(find.text('Copy link')).bottom));
      expect(tester.getRect(note).overlaps(card), isFalse);
      expect(tester.getRect(note).bottom, lessThanOrEqualTo(tester.view.physicalSize.height / tester.view.devicePixelRatio));
    });

    testWidgets('the link note goes once a copy works', (tester) async {
      final deny = mockClipboard(tester, deny: true);
      await pumpScreen(tester, sentence);
      await tester.tap(find.text('Copy link'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('share-link-note')), findsOneWidget);
      expect(deny, isEmpty);
      final copied = mockClipboard(tester);
      await tester.tap(find.text('Copy link'));
      await tester.pumpAndSettle();
      expect(copied, ['https://solo.test/s/Ab3dE6gH']);
      expect(find.byKey(const ValueKey('share-link-note')), findsNothing);
      expect(find.text('Link copied'), findsOneWidget);
    });

    testWidgets('no share sheet and no clipboard: the link is shown to copy by hand', (tester) async {
      mockShare(tester, fail: true);
      mockClipboard(tester, deny: true);
      await pumpScreen(tester, sentence);
      await tester.runAsync(() async {
        await tester.tap(find.text('Share').last);
        for (var i = 0; i < 20 && find.byKey(const ValueKey('share-link-note')).evaluate().isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pump();
        }
      });
      await tester.pump();
      expect(find.text("Couldn't share or copy the link on this device. Copy it from here:"), findsOneWidget);
    });

    /// Taps [label] and lets the real image rendering run until [done].
    Future<void> tapAndWait(WidgetTester tester, String label, bool Function() done) async {
      await tester.runAsync(() async {
        await tester.tap(find.text(label).last);
        for (var i = 0; i < 40 && !done(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pump();
        }
      });
      await tester.pump();
    }

    testWidgets('Save image hands the PNG alone to the share sheet (Save Image, Files)', (tester) async {
      final calls = mockShare(tester);
      await pumpScreen(tester, sentence);
      await tapAndWait(tester, 'Save image', () => calls.isNotEmpty);
      await tester.pumpAndSettle();
      expect(calls, hasLength(1));
      expect('${calls.single.arguments}', contains('solo-tube-sentence.png'));
      expect('${calls.single.arguments}', isNot(contains('https://solo.test')));
    });

    testWidgets('an image that cannot be made says so and nothing is shared', (tester) async {
      final calls = mockShare(tester);
      await pumpScreen(
        tester,
        sentence,
        overrides: [cardPngRendererProvider.overrideWithValue((_) async => throw StateError('out of memory'))],
      );
      await tapAndWait(tester, 'Save image', () => find.byType(SnackBar).evaluate().isNotEmpty);
      expect(find.text("Couldn't make the image. Try again."), findsOneWidget);
      expect(calls, isEmpty);
    });

    testWidgets('Save image without a share sheet says so', (tester) async {
      mockShare(tester, fail: true);
      await pumpScreen(tester, sentence);
      await tapAndWait(tester, 'Save image', () => find.byType(SnackBar).evaluate().isNotEmpty);
      expect(find.text("Couldn't save the image on this device."), findsOneWidget);
    });

    group('in a browser', () {
      testWidgets('Share sends the PNG and the link through the Web Share API', (tester) async {
        final host = useWeb(host: FakeBrowserHost())!;
        await pumpScreen(tester, sentence);
        await tapAndWait(tester, 'Share', () => host.shares.isNotEmpty);
        expect(host.shares, hasLength(1));
        final shared = host.shares.single;
        expect(shared.file!.name, 'solo-tube-sentence.png');
        expect(shared.file!.mime, 'image/png');
        expect(shared.text, endsWith(' https://solo.test/s/Ab3dE6gH'));
        expect(shared.title, sentence.title);
        expect(find.byType(SnackBar), findsNothing);
      });

      testWidgets('a browser that cannot share files copies the link', (tester) async {
        useWeb(host: FakeBrowserHost()..canShareFiles = false);
        final copied = mockClipboard(tester);
        await pumpScreen(tester, sentence);
        await tapAndWait(tester, 'Share', () => copied.isNotEmpty);
        expect(copied, ['https://solo.test/s/Ab3dE6gH']);
        expect(find.text('Link copied. Save the image to post it as a story.'), findsOneWidget);
      });

      testWidgets('Save image downloads the PNG', (tester) async {
        final host = useWeb(host: FakeBrowserHost())!;
        await pumpScreen(tester, sentence);
        await tapAndWait(tester, 'Save image', () => host.downloads.isNotEmpty);
        expect(host.downloads.single.name, 'solo-tube-sentence.png');
        expect(host.objectUrls.values.single.mime, 'image/png');
        expect(find.text('Image downloaded'), findsOneWidget);
      });

      testWidgets('a refused download says so', (tester) async {
        useWeb(host: FakeBrowserHost()..downloadError = StateError('blocked'));
        await pumpScreen(tester, sentence);
        await tapAndWait(tester, 'Save image', () => find.byType(SnackBar).evaluate().isNotEmpty);
        expect(find.text("Couldn't download the image."), findsOneWidget);
      });
    });

    testWidgets('offline: the card carries the long app link', (tester) async {
      await pumpScreen(
        tester,
        const ClipCardData(
          Clip(id: 'c1', videoId: 'vid00000001', startSec: 30, endSec: 62, firstCue: 4, lastCue: 9, title: 'A clip', level: 5, quality: 0.9, video: _video),
        ),
        growth: FakeGrowth()..linksOffline = true,
      );
      expect(find.text('solotube-preview.web.app/clip/c1'), findsOneWidget);
    });

    testWidgets('Dark / Light switches the card look', (tester) async {
      await pumpScreen(tester, const StreakCardData(days: 7, tzOffsetMinutes: 0));
      ShareCardTheme look() => tester.widget<ShareCard>(find.byType(ShareCard)).theme;
      expect(look().brightness, Brightness.dark);
      await tester.tap(find.text('Light'));
      await tester.pumpAndSettle();
      expect(look().brightness, Brightness.light);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.byType(ShareCard), findsNothing);
    });
  });
}
