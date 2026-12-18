import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:solo_tube/features/translate/pronouncer.dart';
import 'package:solo_tube/models/models.dart';

import 'support/fake_audio.dart';

/// just_audio's player as the web plugin behaves: play() flips `playing` at once,
/// then either the browser plays the clip (play() completes when it ends) or it
/// refuses (play() fails, `playing` stays set).
class FakeAudioPlayer extends Fake implements AudioPlayer {
  final _states = StreamController<PlayerState>.broadcast(sync: true);
  final log = <String>[];
  bool _playing = false;
  ProcessingState _ps = ProcessingState.idle;
  Completer<void>? _playCall;

  /// What the next play() does.
  String mode = 'plays'; // plays | refused

  void _emit() => _states.add(PlayerState(_playing, _ps));

  /// The browser refuses the pending play() (NotAllowedError).
  void refuse() => _playCall?.completeError(StateError('NotAllowedError: play() can only be initiated by a user gesture'));

  /// The player waits for data (neither playing nor refused yet).
  void buffering() {
    _ps = ProcessingState.buffering;
    _emit();
  }

  /// The clip ended.
  void end() {
    _ps = ProcessingState.completed;
    _emit();
    _playCall?.complete();
  }

  @override
  Stream<PlayerState> get playerStateStream => _states.stream;
  @override
  bool get playing => _playing;

  @override
  Future<Duration?> setUrl(String url, {Map<String, String>? headers, Duration? initialPosition, bool preload = true, dynamic tag}) async {
    log.add('load $url');
    _ps = ProcessingState.ready;
    _emit();
    return const Duration(seconds: 1);
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async => log.add('seek');

  @override
  Future<void> play() {
    log.add('play');
    if (_playing) return Future.value();
    _playing = true;
    _emit();
    final c = _playCall = Completer<void>();
    if (mode == 'refused') scheduleMicrotask(refuse);
    return c.future;
  }

  @override
  Future<void> pause() async {
    log.add('pause');
    _playing = false;
    _emit();
    final c = _playCall;
    if (c != null && !c.isCompleted) c.complete();
  }

  @override
  Future<void> dispose() async => log.add('dispose');
}

final url = Uri.parse('https://cdn.example.com/audio/v1/think/us.mp3');

DictEntry think() => DictEntry.fromJson({'lemma': 'think', 'meaning': 'nghĩ', 'audio_us': '$url'});

void main() {
  late FakeAudioPlayer fake;
  JustAudioClipPlayer player({required bool web}) {
    fake = FakeAudioPlayer();
    return JustAudioClipPlayer(createPlayer: () => fake, configureSession: false, web: web, startGrace: const Duration(milliseconds: 300));
  }

  test('web: completes once the browser has let the clip play for a moment', () {
    fakeAsync((async) {
      final p = player(web: true);
      var done = false;
      p.play(url).then((_) => done = true);
      async.flushMicrotasks();
      expect(fake.log, ['load $url', 'seek', 'play']);
      expect(done, isFalse, reason: 'not before the browser had a chance to refuse');
      async.elapse(const Duration(milliseconds: 300));
      expect(done, isTrue);
    });
  });

  test('web: a refused play throws (so the device voice speaks) and resets the player', () {
    fakeAsync((async) {
      final p = player(web: true);
      fake.mode = 'refused';
      Object? error;
      p.play(url).catchError((Object e) {
        error = e;
      });
      async.elapse(const Duration(milliseconds: 50));
      expect(error, isA<StateError>());
      expect(fake.playing, isFalse, reason: 'the next tap must be able to start it');
      expect(fake.log.last, 'pause');
    });
  });

  test('a short clip that ends before the grace period counts as played', () {
    fakeAsync((async) {
      final p = player(web: true);
      var done = false;
      p.play(url).then((_) => done = true);
      async.flushMicrotasks();
      fake.end();
      async.flushMicrotasks();
      expect(done, isTrue);
    });
  });

  test('stop() while starting completes the play quietly', () {
    fakeAsync((async) {
      final p = player(web: true);
      var done = false;
      Object? error;
      p
          .play(url)
          .then(
            (_) => done = true,
            onError: (Object e) {
              error = e;
              return false;
            },
          );
      async.flushMicrotasks();
      p.stop();
      async.flushMicrotasks();
      expect(done, isTrue);
      expect(error, isNull);
    });
  });

  test('native: playing and ready is enough', () {
    fakeAsync((async) {
      final p = player(web: false);
      var done = false;
      p.play(url).then((_) => done = true);
      async.flushMicrotasks();
      expect(done, isTrue);
    });
  });

  test('Pronouncer falls back to the device voice when the browser refuses the recording', () {
    fakeAsync((async) {
      final clips = player(web: true);
      fake.mode = 'refused';
      final speech = FakeSpeech();
      final pr = Pronouncer(clips: clips, speech: speech);
      final e = think();
      pr.play(e, Voice.us);
      async.elapse(const Duration(seconds: 1));
      expect(speech.spoken, ['think us us']);

      // Allowed this time: the recording plays and the voice stays quiet.
      fake.mode = 'plays';
      pr.play(e, Voice.us);
      async.elapse(const Duration(seconds: 1));
      expect(speech.spoken, ['think us us']);
      expect(fake.playing, isTrue);
    });
  });

  test('Pronouncer falls back when a start never comes (times out)', () {
    fakeAsync((async) {
      final clips = player(web: true);
      final speech = FakeSpeech();
      final pr = Pronouncer(clips: clips, speech: speech, loadTimeout: const Duration(seconds: 2));
      pr.play(think(), Voice.us);
      async.flushMicrotasks();
      fake.buffering(); // stuck: never ready, never refused
      async.elapse(const Duration(seconds: 3));
      expect(speech.spoken, ['think us us']);
      expect(fake.playing, isFalse, reason: 'stopped before the voice speaks');
    });
  });
}
