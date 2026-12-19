import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:just_audio/just_audio.dart';

import '../../core/platform/web_url.dart';
import '../../core/providers.dart';
import '../../models/models.dart';
import '../../core/platform/app_platform.dart';

enum Voice { us, uk, slow }

/// Plays one short audio clip at a time.
abstract class ClipPlayer {
  /// Loads [url] so a later [play] of the same URL starts at once.
  Future<void> preload(Uri url);

  /// Starts [url] from the beginning, replacing whatever was playing. Completes
  /// once playback has started (or was stopped meanwhile); throws if the clip can't
  /// be loaded or the platform refused to play it (a browser blocking sound).
  Future<void> play(Uri url);

  Future<void> stop();
  Future<void> dispose();
}

/// The device's text-to-speech voices, used when a word has no recording or the
/// recording can't be fetched (offline, new word from the LLM).
abstract class SpeechFallback {
  Future<void> speak(String word, Voice v, {required Voice accent});
  Future<void> stop();
}

/// Word pronunciation: the entry's Kokoro recordings (US af_heart, UK bf_emma,
/// and a slow take of each), falling back to the device voices.
///
/// Only one sound plays at a time: every call stops the previous one, and a tap
/// that is overtaken by a newer tap while its clip loads never starts.
/// "Slow" follows the accent played last (US until the learner picks UK).
class Pronouncer {
  Pronouncer({required this._clips, required this._speech, this._lookup, this._base, this.loadTimeout = const Duration(seconds: 5)});

  final ClipPlayer _clips;
  final SpeechFallback _speech;
  final Future<DictEntry> Function(String word)? _lookup;
  final Uri? _base;
  final Duration loadTimeout;

  Voice _accent = Voice.us;
  int _token = 0;
  bool _disposed = false;

  /// The accent "Slow" plays in: [Voice.us] or [Voice.uk].
  Voice get accent => _accent;

  /// Pronounces [word], using its dictionary entry's recordings when the
  /// dictionary has one and the device voices otherwise.
  Future<void> speak(String word, Voice v) async {
    final token = ++_token;
    DictEntry? e;
    if (_lookup != null) {
      try {
        e = await _lookup(word).timeout(loadTimeout);
      } catch (_) {
        e = null;
      }
    }
    if (token != _token || _disposed) return;
    if (e != null) return play(e, v);
    _setAccent(v);
    await _stopAll();
    if (token != _token || _disposed) return;
    await _speech.speak(word, v, accent: _accent);
  }

  /// Pronounces [e] in voice [v].
  Future<void> play(DictEntry e, Voice v) async {
    final token = ++_token;
    _setAccent(v);
    await _stopAll();
    if (token != _token || _disposed) return;
    final url = urlFor(e, v);
    if (url != null) {
      try {
        await _clips.play(url).timeout(loadTimeout);
        return;
      } on PlayerInterruptedException {
        return; // overtaken by a newer tap or by stop()
      } catch (err) {
        debugPrint('pronouncer: $url failed ($err), using device voice');
        if (token != _token || _disposed) return;
        await _clips.stop();
      }
    }
    if (token != _token || _disposed) return;
    await _speech.speak(e.lemma, v, accent: _accent);
  }

  /// Loads the US clip of [e] so the first tap plays without a delay.
  Future<void> preload(DictEntry e) async {
    final url = urlFor(e, Voice.us);
    if (url == null || _disposed) return;
    try {
      await _clips.preload(url);
    } catch (_) {
      // A failed preload is retried (and falls back) on play.
    }
  }

  /// The recording to play for [e] in voice [v], or null when there is none.
  Uri? urlFor(DictEntry e, Voice v) {
    final accent = v == Voice.slow ? _accent : v;
    final raw = switch ((accent, v)) {
      (Voice.uk, Voice.slow) => e.audioUkSlow,
      (_, Voice.slow) => e.audioUsSlow,
      (Voice.uk, _) => e.audioUk,
      _ => e.audioUs,
    };
    return resolveAudioUrl(raw, base: _base);
  }

  Future<void> stop() {
    _token++;
    return _stopAll();
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _token++;
    await _stopAll();
    await _clips.dispose();
  }

  void _setAccent(Voice v) {
    if (v != Voice.slow) _accent = v;
  }

  Future<void> _stopAll() async {
    await Future.wait([_clips.stop().catchError((Object _) {}), _speech.stop().catchError((Object _) {})]);
  }
}

/// Resolves an entry's audio URL. Absolute http(s) URLs are used as they are;
/// relative ones (the static snapshot's `data/audio/...`) resolve against
/// [base], which defaults to the app's base address on the web. Returns null when there
/// is no usable URL.
Uri? resolveAudioUrl(String raw, {Uri? base}) {
  if (raw.isEmpty) return null;
  final u = Uri.tryParse(raw);
  if (u == null) return null;
  if (u.hasScheme) return u.isScheme('http') || u.isScheme('https') ? u : null;
  final b = base ?? (AppPlatform.isWeb ? appBaseUri() : null); // the app's <base href>, not the page (/channel/x)
  if (b == null) return null;
  final r = b.resolveUri(u);
  return r.isScheme('http') || r.isScheme('https') ? r : null;
}

/// [ClipPlayer] on just_audio, with the audio session set up like a dictionary
/// app: playback category (plays with the iOS silent switch on), spoken-audio
/// mode, and other apps' audio ducked only while a word plays.
///
/// Every URL gets its own [AudioPlayer]: one is kept for the clip loaded last
/// (so replaying or a preloaded first tap starts at once), and it is disposed as
/// soon as another URL is asked for. A player is never pointed at a second URL,
/// because just_audio's platform side caches its sources by id (the web plugin
/// keeps the first `<audio>` source of a player for good), so `setUrl` on a used
/// player can keep playing the old recording.
class JustAudioClipPlayer implements ClipPlayer {
  JustAudioClipPlayer({
    @visibleForTesting AudioPlayer Function()? createPlayer,
    @visibleForTesting this._configureSession = true,
    @visibleForTesting bool? web,
    @visibleForTesting this.startGrace = const Duration(milliseconds: 300),
    @visibleForTesting Future<AudioSession> Function()? audioSession,
  }) : _create = createPlayer ?? AudioPlayer.new,
       _audioSession = audioSession ?? (() => AudioSession.instance),
       _web = web ?? AppPlatform.isWeb;

  final AudioPlayer Function() _create;
  final Future<AudioSession> Function() _audioSession;
  final bool _configureSession, _web;

  /// Web: how long playback must run without the browser refusing it before the
  /// clip counts as playing. Browsers refuse a play() that isn't close enough to a
  /// tap (WebKit, when loading the clip took a while) by rejecting it right away.
  final Duration startGrace;

  _Clip? _clip; // the player for the URL loaded last
  Future<void>? _session;
  int _gen = 0; // bumped by stop(): a play still loading then never starts
  Completer<void>? _starting;
  bool _disposed = false;

  /// The URL whose player is kept, for tests.
  @visibleForTesting
  Uri? get loadedUrl => _clip?.url;

  Future<void> _configure() => _session ??= () async {
    if (!_configureSession) return;
    try {
      final s = await _audioSession();
      await s.configure(
        const AudioSessionConfiguration.speech().copyWith(
          avAudioSessionCategoryOptions: AVAudioSessionCategoryOptions.duckOthers,
          androidAudioFocusGainType: AndroidAudioFocusGainType.gainTransientMayDuck,
          androidWillPauseWhenDucked: false,
        ),
      );
    } catch (err) {
      debugPrint('pronouncer: audio session not configured ($err)');
    }
  }();

  /// Lets other apps' audio come back to full volume after a word.
  Future<void> _release() async {
    if (_web || !_configureSession) return;
    try {
      await (await _audioSession()).setActive(false);
    } catch (_) {}
  }

  /// The player for [url], loaded: the kept one when it already holds [url],
  /// otherwise a new one (and the old one is disposed).
  Future<_Clip> _clipFor(Uri url) async {
    if (_disposed) throw PlayerInterruptedException('Player disposed');
    final kept = _clip;
    if (kept != null && kept.url == url) {
      await kept.loaded;
      return kept;
    }
    final c = _clip = _Clip(url, _create(), onCompleted: () => unawaited(_release()));
    if (kept != null) unawaited(kept.dispose());
    try {
      await c.loaded;
    } catch (_) {
      // Not kept: a later tap loads it afresh.
      if (identical(_clip, c)) _clip = null;
      unawaited(c.dispose());
      rethrow;
    }
    return c;
  }

  @override
  Future<void> preload(Uri url) async {
    await _configure();
    // Never replace a clip that is playing: the learner hears it out.
    if (_disposed || (_clip?.player.playing ?? false)) return;
    await _clipFor(url);
  }

  @override
  Future<void> play(Uri url) async {
    final gen = ++_gen;
    await _configure();
    if (gen != _gen) return;
    final _Clip c;
    try {
      c = await _clipFor(url);
    } catch (_) {
      if (gen != _gen) return; // overtaken: its player was disposed on purpose
      rethrow;
    }
    if (gen != _gen || c.disposed) return;
    await c.player.seek(Duration.zero);
    if (gen != _gen || c.disposed) return;
    await _start(c.player, gen);
  }

  /// Starts [p] and completes once it is really playing: the player is playing and
  /// ready (on the web, for [startGrace] without the browser refusing), or the clip
  /// already ended. Throws when the platform refuses to play, so the caller can use
  /// the device voice instead. (just_audio's play() itself completes only when the
  /// clip ends.)
  Future<void> _start(AudioPlayer p, int gen) async {
    final started = _starting = Completer<void>();
    Timer? grace;
    void done([Object? err, StackTrace? st]) {
      grace?.cancel();
      if (started.isCompleted) return;
      err == null ? started.complete() : started.completeError(err, st);
    }

    final sub = p.playerStateStream.listen((s) {
      if (gen != _gen) return done();
      if (s.processingState == ProcessingState.completed) return done();
      final running = s.playing && s.processingState == ProcessingState.ready;
      if (!running) {
        grace?.cancel();
        grace = null;
      } else if (!_web) {
        done();
      } else {
        grace ??= Timer(startGrace, done);
      }
    }, onError: (Object err, StackTrace st) => done(err, st));
    unawaited(
      p.play().then(
        (_) => done(), // the clip ended (or was paused) without an error
        onError: (Object err, StackTrace st) {
          if (started.isCompleted) {
            debugPrint('pronouncer: playback error ($err)');
          } else {
            done(err, st);
          }
        },
      ),
    );
    try {
      await started.future;
    } catch (_) {
      // just_audio still counts itself as playing after a refused start: reset it so
      // the next tap starts afresh.
      if (p.playing) await p.pause().catchError((Object _) {});
      rethrow;
    } finally {
      unawaited(sub.cancel());
      if (identical(_starting, started)) _starting = null;
    }
  }

  @override
  Future<void> stop() async {
    _gen++;
    final s = _starting;
    if (s != null && !s.isCompleted) s.complete(); // a newer tap or stop(): nothing to wait for
    final c = _clip;
    if (c == null || c.disposed || !c.player.playing) return;
    try {
      await c.player.pause();
      await c.player.seek(Duration.zero);
    } catch (err) {
      debugPrint('pronouncer: stop failed ($err)');
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    await stop();
    _disposed = true;
    final c = _clip;
    _clip = null;
    await c?.dispose();
  }
}

/// One [AudioPlayer] bound to one URL for its whole life.
class _Clip {
  _Clip(this.url, this.player, {required void Function() onCompleted}) {
    _sub = player.playerStateStream.listen((s) {
      if (s.processingState == ProcessingState.completed) onCompleted();
    }, onError: (Object _) {});
    loaded = player.setUrl(url.toString());
    // Failures surface to whoever awaits [loaded]; don't report them as unhandled.
    loaded.ignore();
  }

  final Uri url;
  final AudioPlayer player;
  late final Future<void> loaded;
  late final StreamSubscription<PlayerState> _sub;
  bool disposed = false;

  Future<void> dispose() async {
    if (disposed) return;
    disposed = true;
    unawaited(_sub.cancel());
    try {
      await player.dispose();
    } catch (err) {
      debugPrint('pronouncer: dispose failed ($err)');
    }
  }
}

/// [SpeechFallback] on the device's TTS voices (US/UK, slow at ~0.6x).
class DeviceSpeech implements SpeechFallback {
  final _tts = FlutterTts();
  Future<void>? _ready;

  Future<void> _init() => _ready ??= () async {
    await _tts.awaitSpeakCompletion(false);
    await _tts.setVolume(1);
    if (!AppPlatform.isWeb && defaultTargetPlatform == TargetPlatform.iOS) {
      await _tts.setIosAudioCategory(IosTextToSpeechAudioCategory.playback, [
        IosTextToSpeechAudioCategoryOptions.duckOthers,
      ], IosTextToSpeechAudioMode.spokenAudio);
    }
  }();

  @override
  Future<void> speak(String word, Voice v, {required Voice accent}) async {
    await _init();
    await _tts.stop();
    await _tts.setLanguage(accent == Voice.uk ? 'en-GB' : 'en-US');
    await _tts.setSpeechRate(v == Voice.slow ? 0.3 : 0.5);
    await _tts.speak(word);
  }

  @override
  Future<void> stop() => _tts.stop();
}

final pronouncerProvider = Provider<Pronouncer>((ref) {
  final p = Pronouncer(
    clips: JustAudioClipPlayer(),
    speech: DeviceSpeech(),
    lookup: (w) => ref.read(repositoryProvider).lookup(w, ref.read(profileProvider).nativeLang, audioOnly: true),
  );
  ref.onDispose(p.dispose);
  return p;
});
