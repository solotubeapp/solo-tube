import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/theme/app_theme.dart';
import 'package:solo_tube/widgets/common.dart';

Future<void> _pump(WidgetTester t, Widget child) => t.pumpWidget(
  MaterialApp(
    theme: buildTheme(Brightness.dark),
    home: Scaffold(body: Center(child: SizedBox(width: 160, height: 90, child: child))),
  ),
);

/// Lets the image loads fail (no network, no cache in tests) and the frames after.
Future<void> _settleLoads(WidgetTester t) async {
  for (var i = 0; i < 5; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await t.pump();
  }
}

/// A cache that cannot fetch anything (as offline, or a URL YouTube does not have).
class _FailingCache extends Fake implements BaseCacheManager {
  final asked = <String>[];
  @override
  Stream<FileResponse> getFileStream(String url, {String? key, Map<String, String>? headers, bool withProgress = false}) {
    asked.add(url);
    return Stream.error(const HttpExceptionWithStatus(404, 'not found'));
  }
}

void main() {
  late _FailingCache cache;
  setUp(() {
    // Not read first: the default cache would start the path_provider plugin. Each
    // test file runs in its own isolate, so nothing else sees this one.
    cache = _FailingCache();
    CachedNetworkImageProvider.defaultCacheManager = cache;
  });

  testWidgets("a channel's picture shows its initial while it loads or when it fails", (t) async {
    await _pump(t, const ChannelAvatar(channel: ChannelRef(id: 'c', title: 'city diaries', thumbnailUrl: 'https://example.com/c.jpg'), size: 40));
    expect(find.byType(CachedNetworkImage), findsOneWidget);
    expect(find.text('C'), findsOneWidget);
    await _settleLoads(t);
    expect(cache.asked, ['https://example.com/c.jpg']);
    expect(find.text('C'), findsOneWidget);
  });

  testWidgets("a thumbnail that fails falls back to YouTube's hqdefault, then shows the error icon", (t) async {
    await _pump(t, const ThumbImage(videoId: 'abcdefghijk', url: 'https://example.com/maxres.jpg', errorIconColor: Colors.red));
    String url() => t.widget<CachedNetworkImage>(find.byType(CachedNetworkImage)).imageUrl;
    expect(url(), 'https://example.com/maxres.jpg');
    await _settleLoads(t);
    expect(url(), ThumbImage.fallbackUrl('abcdefghijk'));
    await _settleLoads(t);
    expect(find.byIcon(Icons.image_not_supported_outlined), findsOneWidget);
    expect(cache.asked, ['https://example.com/maxres.jpg', ThumbImage.fallbackUrl('abcdefghijk')]);

    // A new video starts again from its own URL.
    await _pump(t, const ThumbImage(videoId: 'bbbbbbbbbbb', url: 'https://example.com/b.jpg', errorIconColor: Colors.red));
    expect(url(), 'https://example.com/b.jpg');
  });
}
