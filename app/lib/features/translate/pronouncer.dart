import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:just_audio/just_audio.dart';

import '../../core/providers.dart';
import '../../models/models.dart';

enum Voice { us, uk, slow }

/// Plays one short audio clip at a time.
abstract class ClipPlayer {
  /// Loads [url] so a later [play] of the same URL starts at once.
  Future<void> preload(Uri url);

  /// Starts [url] from the beginning, replacing whatever was playing. Completes
  /// once playback has started; throws if the clip can't be loaded.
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
/// [base], which defaults to the page URL on the web. Returns null when there
/// is no usable URL.
Uri? resolveAudioUrl(String raw, {Uri? base}) {
  if (raw.isEmpty) return null;
  final u = Uri.tryParse(raw);
  if (u == null) return null;
  if (u.hasScheme) return u.isScheme('http') || u.isScheme('https') ? u : null;
  final b = base ?? (kIsWeb ? Uri.base : null);
  if (b == null) return null;
  final r = b.resolveUri(u);
  return r.isScheme('http') || r.isScheme('https') ? r : null;
}

/// [ClipPlayer] on just_audio, with the audio session set up like a dictionary
/// app: playback category (plays with the iOS silent switch on), spoken-audio
/// mode, and other apps' audio ducked only while a word plays.
class JustAudioClipPlayer implements ClipPlayer {
  AudioPlayer? _player;
  Uri? _loaded;
  Future<void>? _session;
  StreamSubscription<PlayerState>? _sub;
  int _gen = 0; // bumped by stop(): a play still loading then never starts

  AudioPlayer get _p {
    final p = _player ??= AudioPlayer();
    _sub ??= p.playerStateStream.listen((s) {
      if (s.processingState == ProcessingState.completed) unawaited(_release());
    });
    return p;
  }

  Future<void> _configure() => _session ??= () async {
    try {
      final s = await AudioSession.instance;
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
    if (kIsWeb) return;
    try {
      await (await AudioSession.instance).setActive(false);
    } catch (_) {}
  }

  Future<void> _load(Uri url) async {
    if (_loaded == url) return;
    _loaded = null;
    await _p.setUrl(url.toString());
    _loaded = url;
  }

  @override
  Future<void> preload(Uri url) async {
    await _configure();
    if (_p.playing) return;
    await _load(url);
  }

  @override
  Future<void> play(Uri url) async {
    final gen = ++_gen;
    await _configure();
    final p = _p;
    try {
      await _load(url);
    } catch (_) {
      _loaded = null;
      rethrow;
    }
    if (gen != _gen) return;
    await p.seek(Duration.zero);
    if (gen != _gen) return;
    // play() completes when playback ends; errors after the start are logged.
    unawaited(p.play().catchError((Object err) => debugPrint('pronouncer: playback error ($err)')));
  }

  @override
  Future<void> stop() async {
    _gen++;
    final p = _player;
    if (p == null || !p.playing) return;
    await p.pause();
    await p.seek(Duration.zero);
  }

  @override
  Future<void> dispose() async {
    await _sub?.cancel();
    await _player?.dispose();
    _player = null;
    _loaded = null;
  }
}

/// [SpeechFallback] on the device's TTS voices (US/UK, slow at ~0.6x).
class DeviceSpeech implements SpeechFallback {
  final _tts = FlutterTts();
  Future<void>? _ready;

  Future<void> _init() => _ready ??= () async {
    await _tts.awaitSpeakCompletion(false);
    await _tts.setVolume(1);
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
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
    lookup: (w) => ref.read(repositoryProvider).lookup(w, ref.read(profileProvider).nativeLang),
  );
  ref.onDispose(p.dispose);
  return p;
});
