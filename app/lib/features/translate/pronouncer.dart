import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tts/flutter_tts.dart';

enum Voice { us, uk, slow }

/// Word pronunciation. Wave 1 uses the device's voices (US/UK, slow at ~0.6x);
/// the Kokoro recordings (af_heart / bf_emma) replace them once generated, through
/// the entry's audio URLs.
class Pronouncer {
  final _tts = FlutterTts();
  bool _ready = false;

  Future<void> _init() async {
    if (_ready) return;
    _ready = true;
    await _tts.awaitSpeakCompletion(false);
    await _tts.setVolume(1);
  }

  Future<void> speak(String word, Voice v) async {
    await _init();
    await _tts.stop();
    await _tts.setLanguage(v == Voice.uk ? 'en-GB' : 'en-US');
    await _tts.setSpeechRate(v == Voice.slow ? 0.3 : 0.5);
    await _tts.speak(word);
  }

  Future<void> stop() => _tts.stop();
}

final pronouncerProvider = Provider<Pronouncer>((ref) => Pronouncer());
