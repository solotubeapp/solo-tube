import 'dart:async';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/platform/youtube_embed.dart';

import '../support/fake_webview.dart';

/// Hosts [view] in one of two places of the tree, like a page that lays itself out
/// differently in portrait and landscape without keeping the player's place.
class _Host extends StatelessWidget {
  const _Host({required this.view, required this.wide});
  final Widget view;
  final bool wide;

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: wide ? Row(children: [SizedBox(width: 320, child: view)]) : Column(children: [SizedBox(width: 320, child: view)]),
  );
}

Widget _box() => const ColoredBox(color: Colors.black);

void main() {
  late FakeWebViewPlatform platform;
  setUp(() {
    platform = FakeWebViewPlatform.install();
    rootBundle.evict(playerHtmlAsset);
  });

  // The player page says its API is up, so closing the player doesn't wait for it.
  void pageReady(String key) {
    for (final c in platform.controllers) {
      c.send('youtube_${key.replaceAll('-', '_')}', {'Ready': true});
    }
  }

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 6; i++) {
      await t.pump(IframeYoutubeEmbed.reloadPoll);
    }
  }

  testWidgets('the first mount is the page\'s first load: no reload is reported', (t) async {
    final embed = IframeYoutubeEmbed(key: 'clip-first', playerReady: () async => true, playerView: _box);
    var reloads = 0;
    embed.reloads.listen((_) => reloads++);
    await t.pumpWidget(_Host(view: embed.view(), wide: false));
    pageReady('clip-first');
    await settle(t);
    expect(reloads, 0);
    // A rebuild in the same place keeps the page.
    await t.pumpWidget(_Host(view: embed.view(), wide: false));
    await settle(t);
    expect(reloads, 0);
    await t.pumpWidget(const SizedBox());
    unawaited(embed.close());
    await t.pump();
  });

  testWidgets('a view built anew elsewhere reloads the page: reported once its player is ready', (t) async {
    var ready = false;
    final embed = IframeYoutubeEmbed(key: 'clip-moved', playerReady: () async => ready, playerView: _box);
    var reloads = 0;
    embed.reloads.listen((_) => reloads++);
    await t.pumpWidget(_Host(view: embed.view(), wide: false));
    pageReady('clip-moved');
    await t.pumpWidget(_Host(view: embed.view(), wide: true));
    await settle(t);
    expect(reloads, 0, reason: 'the new page is not ready yet');
    ready = true;
    await settle(t);
    expect(reloads, 1);
    await settle(t);
    expect(reloads, 1, reason: 'once per reload');
    await t.pumpWidget(const SizedBox());
    unawaited(embed.close());
    await t.pump();
  });

  testWidgets('a closed player reports nothing', (t) async {
    final embed = IframeYoutubeEmbed(key: 'clip-closed', playerReady: () async => true, playerView: _box);
    var reloads = 0;
    embed.reloads.listen((_) => reloads++);
    await t.pumpWidget(_Host(view: embed.view(), wide: false));
    pageReady('clip-closed');
    await t.pumpWidget(_Host(view: embed.view(), wide: true));
    unawaited(embed.close());
    await t.pump();
    await settle(t);
    expect(reloads, 0);
    await t.pumpWidget(const SizedBox());
  });
}
