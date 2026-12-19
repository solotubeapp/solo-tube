import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// QA round 6 Android L2: web/index.html painted a dark page before the app drew,
/// even for a learner in Light. Its inline script picks the learner's theme.
void main() {
  final html = File('web/index.html').readAsStringSync();
  final script = RegExp(r'<script id="splash-theme">([\s\S]*?)</script>').firstMatch(html)?.group(1);

  test('the page follows the system theme without script, and the picked class over it', () {
    expect(script, isNotNull);
    expect(html, contains('@media (prefers-color-scheme: light) { html, body { background: #ffffff; } }'));
    expect(html, contains('html.light, html.light body { background: #ffffff; }'));
    expect(html, contains('html.dark, html.dark body { background: #212121; }'));
    // The script runs after the address-bar tag it updates.
    expect(html.indexOf('id="flutterweb-theme"'), lessThan(html.indexOf('<script id="splash-theme">')));
  });

  final node = Process.runSync('which', ['node']).exitCode == 0;

  /// Runs the splash script with a saved settings value (as shared_preferences on the
  /// web stores it: a JSON string) and the system's light/dark preference.
  Future<(String, String)> run({Object? settings, required bool systemLight, bool noMatchMedia = false}) async {
    // shared_preferences_web keeps jsonEncode(value); value is LocalStore's JSON text.
    final value = settings is String ? settings : jsonEncode(settings);
    final stored = settings == null ? 'null' : jsonEncode(jsonEncode(value));
    final js =
        '''
const store = {}; if ($stored !== null) store['flutter.settings'] = $stored;
global.localStorage = { getItem: (k) => (k in store ? store[k] : null) };
global.window = global;
${noMatchMedia ? '' : 'global.matchMedia = (q) => ({ matches: q === "(prefers-color-scheme: light)" && $systemLight });'}
const bar = { attrs: { content: '#212121' }, setAttribute(k, v) { this.attrs[k] = v; } };
global.document = { documentElement: { className: '' }, getElementById: (id) => (id === 'flutterweb-theme' ? bar : null) };
$script
console.log(JSON.stringify([document.documentElement.className, bar.attrs.content]));
''';
    final r = await Process.run('node', ['-e', js]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    final out = (jsonDecode((r.stdout as String).trim()) as List).cast<String>();
    return (out[0], out[1]);
  }

  test('no saved choice: the system theme', () async {
    expect(await run(systemLight: true), ('light', '#ffffff'));
    expect(await run(systemLight: false), ('dark', '#212121'));
  }, skip: node ? false : 'needs node');

  test('a saved Light or Dark wins over the system', () async {
    expect(await run(settings: {'theme_mode': 'light'}, systemLight: false), ('light', '#ffffff'));
    expect(await run(settings: {'theme_mode': 'dark'}, systemLight: true), ('dark', '#212121'));
    expect(await run(settings: {'theme_mode': 'system', 'other': 1}, systemLight: true), ('light', '#ffffff'));
  }, skip: node ? false : 'needs node');

  test('broken settings or no matchMedia: falls back without an error', () async {
    expect(await run(settings: '{not json', systemLight: true), ('light', '#ffffff'));
    expect(await run(systemLight: true, noMatchMedia: true), ('dark', '#212121'));
  }, skip: node ? false : 'needs node');
}
