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
///
/// Like just_audio_web 0.4.16, a player keeps the source of its first `setUrl` for
/// good: the plugin caches its source players by playlist id, so a second
/// `setUrl` loads but still plays the first recording. [played] records what the
/// "speaker" really played.
class FakeAudioPlayer extends Fake implements AudioPlayer {
  FakeAudioPlayer(this.played);

  final List<String> played;
  final _states = StreamController<PlayerState>.broadcast(sync: true);
  final log = <String>[];
  String? _source;
  bool disposed = false;
  Completer<void>? loadGate; // holds setUrl until completed
  bool _playing = false;
  ProcessingState _ps = ProcessingState.idle;
  Completer<void>? _playCall;

  /// What the next play() does.
  String mode = 'plays'; // plays | refused

  /// Errors pause() and dispose() fail with.
  Object? pauseError, disposeError;

  /// The platform reports a playback error on the state stream.
  void streamError(Object err) => _states.addError(err);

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
    if (disposed) throw StateError('used after dispose');
    log.add('load $url');
    _source ??= url;
    final g = loadGate;
    if (g != null) {
      await g.future;
      if (disposed) throw PlayerInterruptedException('Loading interrupted');
    }
    _ps = ProcessingState.ready;
    _emit();
    return const Duration(seconds: 1);
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async => log.add('seek');

  @override
  Future<void> play() {
    if (disposed) throw StateError('used after dispose');
    log.add('play');
    if (_playing) return Future.value();
    played.add(_source!);
    _playing = true;
    _emit();
    final c = _playCall = Completer<void>();
    if (mode == 'refused') scheduleMicrotask(refuse);
    return c.future;
  }

  @override
  Future<void> pause() async {
    log.add('pause');
    if (pauseError != null) throw pauseError!;
    _playing = false;
    _emit();
    final c = _playCall;
    if (c != null && !c.isCompleted) c.complete();
  }

  @override
  Future<void> dispose() async {
    log.add('dispose');
    if (disposeError != null) throw disposeError!;
    disposed = true;
    _playing = false;
    final c = _playCall;
    if (c != null && !c.isCompleted) c.complete();
    final g = loadGate;
    if (g != null && !g.isCompleted) g.complete();
  }
}

final url = Uri.parse('https://cdn.example.com/audio/v1/think/us.mp3');

DictEntry think() => DictEntry.fromJson({'lemma': 'think', 'meaning': 'nghĩ', 'audio_us': '$url'});

void main() {
  late List<FakeAudioPlayer> players;
  late List<String> played;
  var mode = 'plays'; // what new players' play() does
  Completer<void>? nextLoadGate; // holds the next new player's setUrl
  FakeAudioPlayer fake() => players.last;
  JustAudioClipPlayer player({required bool web}) {
    players = [];
    played = [];
    mode = 'plays';
    return JustAudioClipPlayer(
      createPlayer: () {
        final f = FakeAudioPlayer(played)
          ..mode = mode
          ..loadGate = nextLoadGate;
        nextLoadGate = null;
        players.add(f);
        return f;
      },
      configureSession: false,
      web: web,
      startGrace: const Duration(milliseconds: 300),
    );
  }

  test('web: completes once the browser has let the clip play for a moment', () {
    fakeAsync((async) {
      final p = player(web: true);
      var done = false;
      p.play(url).then((_) => done = true);
      async.flushMicrotasks();
      expect(fake().log, ['load $url', 'seek', 'play']);
      expect(done, isFalse, reason: 'not before the browser had a chance to refuse');
      async.elapse(const Duration(milliseconds: 300));
      expect(done, isTrue);
    });
  });

  test('web: a refused play throws (so the device voice speaks) and resets the player', () {
    fakeAsync((async) {
      final p = player(web: true);
      mode = 'refused';
      Object? error;
      p.play(url).catchError((Object e) {
        error = e;
      });
      async.elapse(const Duration(milliseconds: 50));
      expect(error, isA<StateError>());
      expect(fake().playing, isFalse, reason: 'the next tap must be able to start it');
      expect(fake().log.last, 'pause');
    });
  });

  test('a short clip that ends before the grace period counts as played', () {
    fakeAsync((async) {
      final p = player(web: true);
      var done = false;
      p.play(url).then((_) => done = true);
      async.flushMicrotasks();
      fake().end();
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
      mode = 'refused';
      final speech = FakeSpeech();
      final pr = Pronouncer(clips: clips, speech: speech);
      final e = think();
      pr.play(e, Voice.us);
      async.elapse(const Duration(seconds: 1));
      expect(speech.spoken, ['think us us']);

      // Allowed this time: the recording plays and the voice stays quiet.
      fake().mode = 'plays';
      pr.play(e, Voice.us);
      async.elapse(const Duration(seconds: 1));
      expect(speech.spoken, ['think us us']);
      expect(fake().playing, isTrue);
    });
  });

  test('Pronouncer falls back when a start never comes (times out)', () {
    fakeAsync((async) {
      final clips = player(web: true);
      final speech = FakeSpeech();
      final pr = Pronouncer(clips: clips, speech: speech, loadTimeout: const Duration(seconds: 2));
      pr.play(think(), Voice.us);
      async.flushMicrotasks();
      fake().buffering(); // stuck: never ready, never refused
      async.elapse(const Duration(seconds: 3));
      expect(speech.spoken, ['think us us']);
      expect(fake().playing, isFalse, reason: 'stopped before the voice speaks');
    });
  });

  group('every tap plays exactly the requested recording', () {
    const base = 'https://cdn.example.com/audio/v1';
    DictEntry word(String w) => DictEntry.fromJson({
      'lemma': w,
      'meaning': w,
      'audio_us': '$base/$w/us.mp3',
      'audio_uk': '$base/$w/uk.mp3',
      'audio_us_slow': '$base/$w/us-slow.mp3',
      'audio_uk_slow': '$base/$w/uk-slow.mp3',
    });

    void expectNoLeaks() {
      expect(players.where((p) => !p.disposed), hasLength(lessThanOrEqualTo(1)), reason: 'only the last clip keeps a player');
      expect(players.where((p) => p.playing), hasLength(lessThanOrEqualTo(1)), reason: 'never two clips at once');
    }

    for (final web in [true, false]) {
      test('US, UK, Slow and other words, sheet and flashcard (${web ? 'web' : 'native'})', () {
        fakeAsync((async) {
          final clips = player(web: web);
          final speech = FakeSpeech();
          final dict = {
            for (final w in ['island', 'country', 'a', 'drive', 'oil']) w: word(w),
          };
          final pr = Pronouncer(clips: clips, speech: speech, lookup: (w) async => dict[w]!);
          void tap(Future<void> Function() f) {
            f();
            async.elapse(const Duration(seconds: 1));
            expectNoLeaks();
          }

          // The word sheet preloads US, then the learner taps US, UK, Slow (UK), US, Slow (US).
          pr.preload(dict['island']!);
          async.flushMicrotasks();
          tap(() => pr.play(dict['island']!, Voice.us));
          tap(() => pr.play(dict['island']!, Voice.uk));
          tap(() => pr.play(dict['island']!, Voice.slow));
          tap(() => pr.play(dict['island']!, Voice.us));
          tap(() => pr.play(dict['island']!, Voice.slow));
          // Another word's sheet, then flashcards (which look the word up).
          tap(() => pr.play(dict['a']!, Voice.us));
          tap(() => pr.play(dict['country']!, Voice.uk));
          tap(() => pr.speak('oil', Voice.us));
          tap(() => pr.speak('drive', Voice.us));
          tap(() => pr.speak('drive', Voice.us)); // the same clip again

          expect(played, [
            '$base/island/us.mp3',
            '$base/island/uk.mp3',
            '$base/island/uk-slow.mp3',
            '$base/island/us.mp3',
            '$base/island/us-slow.mp3',
            '$base/a/us.mp3',
            '$base/country/uk.mp3',
            '$base/oil/us.mp3',
            '$base/drive/us.mp3',
            '$base/drive/us.mp3',
          ]);
          expect(speech.spoken, isEmpty);
          // The preloaded player served the first tap, and a repeat reuses its player.
          expect(players, hasLength(9));
          expect(players.every((p) => p.log.where((l) => l.startsWith('load')).length == 1), isTrue, reason: 'a player loads one URL only');

          pr.dispose();
          async.flushMicrotasks();
          expect(players.every((p) => p.disposed), isTrue);
        });
      });
    }

    test('a tap overtaken while its clip loads never plays, and its player is disposed', () {
      fakeAsync((async) {
        final clips = player(web: true);
        final pr = Pronouncer(clips: clips, speech: FakeSpeech());
        nextLoadGate = Completer<void>();
        pr.play(word('island'), Voice.us);
        async.flushMicrotasks();
        pr.play(word('island'), Voice.uk);
        async.elapse(const Duration(seconds: 1));
        expect(played, ['$base/island/uk.mp3']);
        expect(players.first.disposed, isTrue);
        expectNoLeaks();
      });
    });

    test('a clip that fails to load is not kept: the next tap loads it afresh', () {
      fakeAsync((async) {
        final clips = player(web: true);
        final gate = nextLoadGate = Completer<void>();
        Object? error;
        clips.play(Uri.parse('$base/x/us.mp3')).catchError((Object e) {
          error = e;
        });
        async.flushMicrotasks();
        gate.completeError(StateError('404'));
        async.flushMicrotasks();
        expect(error, isA<StateError>());
        expect(clips.loadedUrl, isNull);
        expect(players.single.disposed, isTrue);

        clips.play(Uri.parse('$base/x/us.mp3'));
        async.elapse(const Duration(seconds: 1));
        expect(played, ['$base/x/us.mp3']);
        expect(players, hasLength(2));
      });
    });

    test('a preload while a clip plays leaves that clip alone', () {
      fakeAsync((async) {
        final clips = player(web: true);
        clips.play(Uri.parse('$base/a/us.mp3'));
        async.elapse(const Duration(seconds: 1));
        clips.preload(Uri.parse('$base/b/us.mp3'));
        async.flushMicrotasks();
        expect(players, hasLength(1));
        expect(players.single.playing, isTrue);
      });
    });

    test('nothing plays after dispose', () {
      fakeAsync((async) {
        final clips = player(web: true);
        final pr = Pronouncer(clips: clips, speech: FakeSpeech());
        pr.play(word('a'), Voice.us);
        async.elapse(const Duration(seconds: 1));
        pr.dispose();
        async.flushMicrotasks();
        pr.play(word('b'), Voice.us);
        clips.play(Uri.parse('$base/c/us.mp3')).catchError((Object _) {});
        async.elapse(const Duration(seconds: 1));
        expect(played, ['$base/a/us.mp3']);
        expect(players.single.disposed, isTrue);
      });
    });
  });

  group('platform errors', () {
    test('an error from the player while starting fails the play (so the device voice speaks)', () {
      fakeAsync((async) {
        final p = player(web: true);
        Object? error;
        p.play(url).catchError((Object e) {
          error = e;
        });
        async.flushMicrotasks();
        fake().streamError(StateError('decoder failed'));
        async.flushMicrotasks();
        expect(error, isA<StateError>());
      });
    });

    test('an error after the clip started playing is only logged', () {
      fakeAsync((async) {
        final p = player(web: false);
        var done = false;
        Object? error;
        p.play(url).then((_) => done = true, onError: (Object e) {
          error = e;
          return false;
        });
        async.flushMicrotasks();
        expect(done, isTrue);
        fake().refuse(); // play() fails late (the stream dropped mid-clip)
        async.flushMicrotasks();
        expect(error, isNull);
      });
    });

    test('a player that fails to pause or to be disposed does not break stop() or dispose()', () {
      fakeAsync((async) {
        final p = player(web: false);
        p.play(url);
        async.flushMicrotasks();
        fake()
          ..pauseError = StateError('gone')
          ..disposeError = StateError('gone');
        Object? error;
        p.stop().catchError((Object e) => error = e);
        async.flushMicrotasks();
        p.dispose().catchError((Object e) => error = e);
        async.flushMicrotasks();
        expect(error, isNull);
        expect(fake().log, containsAllInOrder(['pause', 'dispose']));
      });
    });
  });
}
