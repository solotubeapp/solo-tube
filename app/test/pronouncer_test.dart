import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' show PlayerInterruptedException;
import 'package:solo_tube/features/translate/pronouncer.dart';
import 'package:solo_tube/models/models.dart';

import 'support/fake_audio.dart';

const base = 'https://cdn.example.com/audio/v1/think';

DictEntry entry({bool audio = true, String lemma = 'think'}) => DictEntry.fromJson({
  'lemma': lemma,
  'ipa_us': '/θɪŋk/',
  'ipa_uk': '/θɪŋk/',
  'pos': 'verb',
  'meaning': 'nghĩ',
  'definition': '',
  'tip': '',
  'audio_us': audio ? '$base/us.mp3' : '',
  'audio_uk': audio ? '$base/uk.mp3' : '',
});

void main() {
  late FakeClips clips;
  late FakeSpeech speech;
  late Pronouncer p;

  setUp(() {
    clips = FakeClips();
    speech = FakeSpeech();
    p = Pronouncer(clips: clips, speech: speech, loadTimeout: const Duration(milliseconds: 200));
  });

  plays(FakeClips c) => [
    for (final l in c.log)
      if (l.startsWith('play ')) l.substring(5),
  ];

  group('DictEntry slow audio', () {
    test('derived from the naming convention when the payload has no slow keys', () {
      final e = entry();
      expect(e.audioUsSlow, '$base/us-slow.mp3');
      expect(e.audioUkSlow, '$base/uk-slow.mp3');
      expect(e.toJson()['audio_us_slow'], '$base/us-slow.mp3');
    });
    test('explicit keys win; no audio means no slow audio', () {
      final e = DictEntry.fromJson({'lemma': 'a', 'audio_us': 'x/us.mp3', 'audio_us_slow': 'y/slow.mp3'});
      expect(e.audioUsSlow, 'y/slow.mp3');
      expect(entry(audio: false).audioUsSlow, '');
      expect(entry(audio: false).toJson().containsKey('audio_us_slow'), isFalse);
    });
    test('slowAudioUrl keeps query and fragment', () {
      expect(slowAudioUrl('https://x/us.mp3?v=2#t'), 'https://x/us-slow.mp3?v=2#t');
      expect(slowAudioUrl('https://x/us.wav'), '');
      expect(slowAudioUrl(''), '');
    });
  });

  group('URL choice', () {
    test('US, UK, and slow following the last accent', () async {
      final e = entry();
      await p.play(e, Voice.us);
      await p.play(e, Voice.slow);
      await p.play(e, Voice.uk);
      await p.play(e, Voice.slow);
      expect(plays(clips), ['$base/us.mp3', '$base/us-slow.mp3', '$base/uk.mp3', '$base/uk-slow.mp3']);
      expect(p.accent, Voice.uk);
      expect(speech.spoken, isEmpty);
    });

    test('relative snapshot URLs resolve against the base; others are rejected', () {
      final b = Uri.parse('https://preview.example.com/app/');
      expect(resolveAudioUrl('data/audio/v1/think/us.mp3', base: b).toString(), 'https://preview.example.com/app/data/audio/v1/think/us.mp3');
      expect(resolveAudioUrl('data/audio/v1/think/us.mp3'), isNull, reason: 'no base off the web');
      expect(resolveAudioUrl('file:///etc/passwd', base: b), isNull);
      expect(resolveAudioUrl('', base: b), isNull);
    });

    test('preload loads only the US clip', () async {
      await p.preload(entry());
      await p.preload(entry(audio: false));
      expect(clips.log, ['preload $base/us.mp3']);
    });
  });

  group('fallback to device voices', () {
    test('entry without audio', () async {
      await p.play(entry(audio: false), Voice.uk);
      await p.play(entry(audio: false), Voice.slow);
      expect(plays(clips), isEmpty);
      expect(speech.spoken, ['think uk uk', 'think slow uk']);
    });

    test('clip that fails to load (offline, 404)', () async {
      clips.failing.add(Uri.parse('$base/us.mp3'));
      await p.play(entry(), Voice.us);
      expect(speech.spoken, ['think us us']);
    });

    test('clip that never loads times out', () async {
      clips.gate = Completer<void>();
      await p.play(entry(), Voice.us);
      expect(speech.spoken, ['think us us']);
      clips.gate?.complete();
    });

    test('speak() uses the entry from the dictionary, else the device voice', () async {
      final withLookup = Pronouncer(clips: clips, speech: speech, lookup: (w) async => w == 'thinking' ? entry() : throw Exception('not found'));
      await withLookup.speak('thinking', Voice.us);
      await withLookup.speak('zzz', Voice.uk);
      expect(plays(clips), ['$base/us.mp3']);
      expect(speech.spoken, ['zzz uk uk']);
    });
  });

  group('no overlap', () {
    test('every play stops what was playing', () async {
      await p.play(entry(), Voice.us);
      await p.play(entry(), Voice.uk);
      expect(clips.log.where((l) => l == 'stop').length, 2);
      expect(speech.stops, 2);
    });

    test('a tap overtaken while loading does not fall back to TTS', () async {
      final gate = Completer<void>();
      clips.gate = gate;
      clips.failing.add(Uri.parse('$base/us.mp3'));
      final first = p.play(entry(), Voice.us);
      await Future<void>.delayed(Duration.zero);
      await p.play(entry(), Voice.uk); // newer tap
      gate.complete();
      await first;
      expect(speech.spoken, isEmpty);
      expect(plays(clips), ['$base/uk.mp3']);
    });

    test('an interrupted load is not an error', () async {
      final c = _InterruptingClips();
      await Pronouncer(clips: c, speech: speech).play(entry(), Voice.us);
      expect(speech.spoken, isEmpty);
    });
  });

  test('stop on dispose; nothing plays afterwards', () async {
    await p.play(entry(), Voice.us);
    clips.log.clear();
    await p.dispose();
    expect(clips.log, ['stop']);
    expect(clips.disposed, isTrue);
    await p.play(entry(), Voice.uk);
    await p.speak('think', Voice.uk);
    expect(plays(clips), isEmpty);
    expect(speech.spoken, isEmpty);
  });
}

class _InterruptingClips extends FakeClips {
  @override
  Future<void> play(Uri url) async => throw PlayerInterruptedException('Loading interrupted');
}
