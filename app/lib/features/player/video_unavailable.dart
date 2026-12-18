import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart' show YoutubeError;

import '../../core/providers.dart';
import '../../data/community_repository.dart';
import '../../data/repository.dart';
import '../../models/community_models.dart';
import '../../models/models.dart';
import '../../theme/app_theme.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../home/feed_controller.dart';

/// Video unavailable (wave 3, design VideoUnavailable): a removed, private,
/// region-blocked or embedding-disabled video. The top stays black like the player;
/// below, in the app theme, similar videos to watch instead. Reasons YouTube gave the
/// player are reported once to the backend, whose metadata refresh then rechecks the
/// video and hides it for everyone.

/// The reason behind a YouTube player error; null for errors that are not about the
/// video itself (a transient HTML5 error, a bad parameter).
UnavailableReason? unavailableReasonFor(YoutubeError? e) => switch (e) {
  YoutubeError.videoNotFound || YoutubeError.cannotFindVideo => UnavailableReason.removed,
  YoutubeError.notEmbeddable || YoutubeError.sameAsNotEmbeddable || YoutubeError.sameAsNotEmbeddable2 => UnavailableReason.embedDisabled,
  _ => null,
};

/// Title and explanation for a reason.
(String, String) unavailableCopy(UnavailableReason r) => switch (r) {
  UnavailableReason.removed || UnavailableReason.private => ('This video isn’t available anymore', 'The creator removed it or made it private.'),
  UnavailableReason.embedDisabled => ('This video can’t play in Solo Tube', 'The creator only allows it to be watched on YouTube.'),
  UnavailableReason.region => ('This video isn’t available in your country', 'YouTube blocks it in Vietnam.'),
  UnavailableReason.unknown => ('This video can’t be played right now', 'YouTube couldn’t play it. Try again later.'),
};

class VideoUnavailableView extends ConsumerStatefulWidget {
  const VideoUnavailableView({super.key, required this.videoId, required this.reason, required this.related, this.report = true, this.onBack});
  final String videoId;
  final UnavailableReason reason;

  /// Videos like this one (the player's related list).
  final Future<List<VideoCard>> related;

  /// Tell the backend (false when the backend itself said the video is gone).
  final bool report;
  final VoidCallback? onBack;

  /// Videos reported in this app session (one report per video).
  static final reported = <String>{};

  @override
  ConsumerState<VideoUnavailableView> createState() => _VideoUnavailableViewState();
}

class _VideoUnavailableViewState extends ConsumerState<VideoUnavailableView> {
  late final Future<List<VideoCard>> _alternatives = _load();

  @override
  void initState() {
    super.initState();
    if (widget.report && VideoUnavailableView.reported.add(widget.videoId)) {
      ref.read(communityRepositoryProvider)?.reportUnavailable(widget.videoId, widget.reason);
    }
  }

  /// Related videos, else the top of For You (never the unavailable video itself).
  Future<List<VideoCard>> _load() async {
    var list = await widget.related.catchError((_) => <VideoCard>[]);
    if (list.isEmpty) {
      final feed = ref.read(feedProvider(FeedTab.forYou));
      list = feed.items.isNotEmpty ? feed.items : await ref.read(repositoryProvider).feed(FeedTab.forYou).then((p) => p.items).catchError((_) => <VideoCard>[]);
    }
    return list.where((v) => v.id != widget.videoId).take(5).toList();
  }

  @override
  Widget build(BuildContext context) {
    final (title, body) = unavailableCopy(widget.reason);
    final top = MediaQuery.paddingOf(context).top;
    final p = context.pal;
    return ColoredBox(
      color: p.bg,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The player's place: black in both themes.
          Theme(
            data: buildTheme(Brightness.dark),
            child: Container(
              color: StColors.black,
              padding: EdgeInsets.only(top: top),
              height: top + 220,
              child: Stack(
                children: [
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 30),
                      child: Semantics(
                        liveRegion: true,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.block_rounded, color: StColors.muted, size: 32),
                            const SizedBox(height: 10),
                            Text(
                              title,
                              textAlign: TextAlign.center,
                              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Colors.white),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              body,
                              textAlign: TextAlign.center,
                              style: const TextStyle(fontSize: 13, height: 1.45, color: StColors.muted),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    left: 8,
                    top: 8,
                    child: IconButton(
                      onPressed: widget.onBack ?? () => context.canPop() ? context.pop() : context.go('/home'),
                      icon: const Icon(Icons.arrow_back_ios_new_rounded, color: Colors.white, size: 20),
                      tooltip: 'Back',
                    ),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: FutureBuilder<List<VideoCard>>(
              future: _alternatives,
              builder: (context, snap) {
                final list = snap.data ?? const <VideoCard>[];
                return ListView(
                  padding: EdgeInsets.fromLTRB(16, 16, 16, 24 + MediaQuery.paddingOf(context).bottom),
                  children: [
                    Text('Words you saved from it stay in your list, with their sentences.', style: TextStyle(fontSize: 14, height: 1.5, color: p.muted)),
                    if (snap.connectionState != ConnectionState.done)
                      const Padding(
                        padding: EdgeInsets.all(24),
                        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                      )
                    else if (list.isNotEmpty) ...[
                      const SizedBox(height: 18),
                      Semantics(
                        header: true,
                        child: const Text('Watch something similar', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
                      ),
                      const SizedBox(height: 12),
                      for (final v in list) _AlternativeRow(video: v),
                    ],
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _AlternativeRow extends StatelessWidget {
  const _AlternativeRow({required this.video});
  final VideoCard video;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final meta = [if (video.channel.title.isNotEmpty) video.channel.title, video.cefr, formatDuration(video.durationSec)].join(' · ');
    return Semantics(
      button: true,
      label: '${video.title}, $meta',
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        // Replace this page: back returns to where the learner came from.
        onTap: () => context.pushReplacement('/watch/${video.id}'),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: 138, child: VideoThumb(video: video, radius: 10, small: true)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      video.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, height: 1.35),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: p.muted),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
