import 'dart:async';

import 'package:solo_tube/features/translate/pronouncer.dart';

/// Records what the Pronouncer asks of the audio player.
class FakeClips implements ClipPlayer {
  final log = <String>[];
  final failing = <Uri>{};
  Completer<void>? gate; // holds the next play() until completed
  bool disposed = false;

  @override
  Future<void> preload(Uri url) async => log.add('preload $url');

  @override
  Future<void> play(Uri url) async {
    log.add('load $url');
    final g = gate;
    if (g != null) {
      gate = null;
      await g.future;
    }
    if (failing.contains(url)) throw Exception('404');
    log.add('play $url');
  }

  @override
  Future<void> stop() async => log.add('stop');

  @override
  Future<void> dispose() async => disposed = true;
}

class FakeSpeech implements SpeechFallback {
  final spoken = <String>[];
  int stops = 0;

  @override
  Future<void> speak(String word, Voice v, {required Voice accent}) async => spoken.add('$word ${v.name} ${accent.name}');

  @override
  Future<void> stop() async => stops++;
}
