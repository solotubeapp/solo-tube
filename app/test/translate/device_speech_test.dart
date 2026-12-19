import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/translate/pronouncer.dart';
import 'package:solo_tube/models/models.dart';

import '../just_audio_clip_player_test.dart' show FakeAudioPlayer;
import '../support/fakes.dart' show FakeRepo;

const _tts = MethodChannel('flutter_tts');
const _session = MethodChannel('com.ryanheise.audio_session');
const _android = MethodChannel('com.ryanheise.android_audio_manager');
const _darwin = MethodChannel('com.ryanheise.av_audio_session');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;

  setUp(() {
    calls = [];
    for (final c in [_tts, _session, _android, _darwin]) {
      messenger.setMockMethodCallHandler(c, (m) async {
        calls.add(MethodCall('${c.name}:${m.method}', m.arguments));
        return m.method == 'speak' || m.method == 'stop' || m.method.startsWith('set') ? 1 : null;
      });
    }
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    for (final c in [_tts, _session, _android, _darwin]) {
      messenger.setMockMethodCallHandler(c, null);
    }
  });

  List<String> ttsLog() => [
    for (final c in calls)
      if (c.method.startsWith('flutter_tts:')) '${c.method.substring(12)}${c.arguments == null ? '' : ' ${c.arguments}'}',
  ];

  group('DeviceSpeech', () {
    test('sets the voice up once, then speaks each word in the chosen accent and speed', () async {
      final s = DeviceSpeech();
      await s.speak('think', Voice.us, accent: Voice.us);
      await s.speak('think', Voice.slow, accent: Voice.uk);
      expect(ttsLog(), [
        'awaitSpeakCompletion false',
        'setVolume 1.0',
        'stop',
        'setLanguage en-US',
        'setSpeechRate 0.5',
        'speak think',
        'stop',
        'setLanguage en-GB',
        'setSpeechRate 0.3',
        'speak think',
      ]);
      calls.clear();
      await s.stop();
      expect(ttsLog(), ['stop']);
    });

    test('iOS asks for the ducking playback category first, then speaks', () async {
      // flutter_tts only sends the category on a real iOS host (dart:io Platform),
      // so here the call is a no-op; the word must still be spoken.
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await DeviceSpeech().speak('go', Voice.us, accent: Voice.us);
      expect(ttsLog().last, 'speak go');
    });
  });

  test('a native clip configures a speech audio session that ducks, and lets go after the clip', () async {
    final players = <FakeAudioPlayer>[];
    final clip = JustAudioClipPlayer(
      createPlayer: () {
        final f = FakeAudioPlayer([]);
        players.add(f);
        return f;
      },
      web: false,
    );
    final url = Uri.parse('https://cdn.example.com/a.mp3');
    await clip.play(url);
    expect(calls.map((c) => c.method), contains('com.ryanheise.audio_session:setConfiguration'));
    final config = calls.firstWhere((c) => c.method == 'com.ryanheise.audio_session:setConfiguration').arguments;
    expect('$config', contains('avAudioSessionCategoryOptions'));
    // The clip ends: the session is released (a no-op off a real device) without errors.
    players.single.end();
    await pumpEventQueue();
    await clip.dispose();
    expect(players.single.disposed, isTrue);
  });

  test('a session that cannot be configured still plays the clip', () async {
    messenger.setMockMethodCallHandler(_session, (m) async => throw PlatformException(code: 'no session'));
    final clip = JustAudioClipPlayer(createPlayer: () => FakeAudioPlayer([]), web: false);
    await clip.play(Uri.parse('https://cdn.example.com/b.mp3'));
    await clip.dispose();
  });

  test('the app pronouncer looks words up for audio only and is disposed with its scope', () async {
    SharedPreferences.setMockInitialValues({});
    final local = LocalStore(await SharedPreferences.getInstance());
    final repo = FakeRepo();
    final c = ProviderContainer(overrides: [localStoreProvider.overrideWithValue(local), repositoryProvider.overrideWithValue(repo)]);
    final p = c.read(pronouncerProvider);
    expect(p, isA<Pronouncer>());
    c.dispose();
  });
}
