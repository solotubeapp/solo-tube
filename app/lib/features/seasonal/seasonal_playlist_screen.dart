import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/community_repository.dart';
import '../../data/repository.dart';
import '../../models/models.dart';
import '../../theme/colors.dart';
import '../../theme/seasonal.dart';
import '../../widgets/common.dart';
import '../../widgets/nav.dart';
import '../home/video_card.dart';
import 'seasonal_controller.dart';
import 'seasonal_home.dart';

/// The videos of a pack's playlist (wave 3).
final seasonalPlaylistProvider = FutureProvider.autoDispose.family<List<VideoCard>, String>((ref, id) async {
  final repo = ref.watch(communityRepositoryProvider);
  if (repo == null) return const [];
  return repo.seasonalPlaylist(id);
});

/// The themed playlist opened from the Home banner (/season/:id).
class SeasonalPlaylistScreen extends ConsumerWidget {
  const SeasonalPlaylistScreen({super.key, required this.packId});
  final String packId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final active = ref.watch(activeSeasonProvider);
    // A link to a pack that is not on now still opens its playlist (as configured on
    // the server or in theme.json, else the built-in look).
    final listed = ref.watch(seasonalThemeProvider.select((s) => s.packs.where((x) => x.id == packId).firstOrNull));
    final pack = active?.id == packId ? active : (listed ?? SeasonalCatalog.builtIn(packId));
    final title = pack?.playlistTitle ?? 'Playlist';
    if (pack == null) return _NotFound(title: title);
    final items = ref.watch(seasonalPlaylistProvider(packId));
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 10, 8, 4),
              child: Row(
                children: [
                  IconButton(onPressed: () => popOrGo(context, '/home'), icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20), tooltip: 'Back'),
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: items.when(
                loading: () => const Center(child: CircularProgressIndicator(strokeWidth: 2)),
                error: (e, _) => e is NotFoundException
                    ? const _NotFoundBody()
                    : MessageView(
                        icon: Icons.wifi_off_rounded,
                        title: "Can't load this playlist",
                        body: 'Check your connection and try again.',
                        action: 'Try again',
                        onAction: () => ref.invalidate(seasonalPlaylistProvider(packId)),
                      ),
                data: (list) => ListView(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 32),
                  children: [
                    SeasonalBannerCard(pack: pack, showCount: false),
                    if (pack.playlistSample) ...[
                      const SizedBox(height: 10),
                      Text(
                        'Preview: these are sample videos. In the app this playlist has videos picked for the season.',
                        style: TextStyle(fontSize: 13, height: 1.45, color: p.muted),
                      ),
                    ],
                    const SizedBox(height: 18),
                    if (list.isEmpty)
                      const MessageView(icon: Icons.video_library_outlined, title: 'No videos yet', body: 'Videos for this season are being prepared.')
                    else
                      for (final v in list) ...[VideoCardTile(video: v), const SizedBox(height: 20)],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// `/season/<id>` for a season Solo Tube doesn't have (a mistyped or old link).
class _NotFound extends StatelessWidget {
  const _NotFound({required this.title});
  final String title;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 10, 8, 4),
            child: Row(
              children: [
                IconButton(onPressed: () => popOrGo(context, '/home'), icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20), tooltip: 'Back'),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
          const Expanded(child: _NotFoundBody()),
        ],
      ),
    ),
  );
}

class _NotFoundBody extends StatelessWidget {
  const _NotFoundBody();

  @override
  Widget build(BuildContext context) => MessageView(
    key: const ValueKey('season-not-found'),
    icon: Icons.search_off_rounded,
    title: 'Playlist not found',
    body: 'This seasonal playlist doesn’t exist or is no longer available.',
    action: 'Go to Home',
    onAction: () => context.go('/home'),
  );
}
