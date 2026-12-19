import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/providers.dart';
import '../../data/channel_vocab.dart' show displayLemma;
import '../../data/repository.dart';
import '../../models/clip.dart';
import '../../models/discover_models.dart';
import '../../models/models.dart';
import '../../models/profile_models.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../../widgets/tap_target.dart';
import '../words/words_screen.dart' show meaningColor;
import 'channel_widgets.dart';
import 'follow_controller.dart';
import '../../widgets/nav.dart';

/// One channel. Not retried behind a spinner: a missing channel says so at once and
/// a network error offers Try again (QA round 4 #5).
final channelProvider = FutureProvider.autoDispose.family<ChannelSummary, String>((ref, id) => ref.read(repositoryProvider).channel(id), retry: (_, _) => null);

class ChannelVideosState {
  const ChannelVideosState({this.items = const [], this.cursor, this.loading = false, this.loadedOnce = false, this.error});
  final List<VideoCard> items;
  final String? cursor;
  final bool loading, loadedOnce;
  final Object? error;
}

/// A channel's videos in one order, paged.
class ChannelVideosNotifier extends Notifier<ChannelVideosState> {
  ChannelVideosNotifier(this.arg);
  final (String, ChannelSort) arg;

  @override
  ChannelVideosState build() {
    Future.microtask(_load);
    return const ChannelVideosState(loading: true);
  }

  Future<void> _load({bool more = false}) async {
    if (more && (state.loading || state.cursor == null)) return;
    state = ChannelVideosState(items: state.items, cursor: state.cursor, loading: true, loadedOnce: state.loadedOnce);
    try {
      final page = await ref.read(repositoryProvider).channelVideos(arg.$1, sort: arg.$2, cursor: more ? state.cursor : null);
      final seen = more ? {for (final v in state.items) v.id} : <String>{};
      state = ChannelVideosState(
        items: [if (more) ...state.items, ...page.items.where((v) => !seen.contains(v.id))],
        cursor: page.nextCursor,
        loadedOnce: true,
      );
    } catch (e) {
      state = ChannelVideosState(items: state.items, cursor: state.cursor, loadedOnce: true, error: e);
    }
  }

  Future<void> loadMore() => _load(more: true);
  Future<void> refresh() => _load();
}

final channelVideosProvider = NotifierProvider.autoDispose.family<ChannelVideosNotifier, ChannelVideosState, (String, ChannelSort)>(ChannelVideosNotifier.new);

/// "Words you'll hear often here" (wave 2): refetched when the learner's level changes.
final channelWordsProvider = FutureProvider.autoDispose.family<List<ChannelWord>, String>((ref, id) {
  ref.watch(profileProvider.select((p) => p.level.round()));
  return ref.read(repositoryProvider).channelWords(id);
});

class ChannelClipsState {
  const ChannelClipsState({this.items = const [], this.cursor, this.loading = false, this.loadedOnce = false, this.error});
  final List<Clip> items;
  final String? cursor;
  final bool loading, loadedOnce;
  final Object? error;
}

/// A channel's clips (Clips tab), paged.
class ChannelClipsNotifier extends Notifier<ChannelClipsState> {
  ChannelClipsNotifier(this.channelId);
  final String channelId;

  @override
  ChannelClipsState build() {
    Future.microtask(() => _load(more: false));
    return const ChannelClipsState(loading: true);
  }

  Future<void> _load({required bool more}) async {
    if (more && (state.loading || state.cursor == null)) return;
    state = ChannelClipsState(items: state.items, cursor: state.cursor, loading: true, loadedOnce: state.loadedOnce);
    try {
      final page = await ref.read(repositoryProvider).channelClips(channelId, cursor: more ? state.cursor : null);
      if (!ref.mounted) return;
      final seen = more ? {for (final c in state.items) c.id} : <String>{};
      state = ChannelClipsState(items: [if (more) ...state.items, ...page.items.where((c) => !seen.contains(c.id))], cursor: page.nextCursor, loadedOnce: true);
    } catch (e) {
      if (!ref.mounted) return;
      state = ChannelClipsState(items: state.items, cursor: state.cursor, loadedOnce: true, error: e);
    }
  }

  Future<void> loadMore() => _load(more: true);
  Future<void> refresh() => _load(more: false);
}

final channelClipsProvider = NotifierProvider.autoDispose.family<ChannelClipsNotifier, ChannelClipsState, String>(ChannelClipsNotifier.new);

/// Tabs under the channel header (design: Latest, Easiest first, Clips).
enum ChannelTab { latest, easiest, clips }

/// A one-line "about" for a channel without a description: its main topic and the
/// level of English its videos use.
String channelAbout(ChannelSummary c) {
  if (c.description.trim().isNotEmpty) return c.description.trim();
  if (c.videoCount == 0) return '';
  final topic = c.topicName.isEmpty ? 'Videos' : '${c.topicName} videos';
  return '$topic in ${c.levelRange} English, with English and Vietnamese subtitles.';
}

/// A channel page (design: Channel): who it is, follow + alerts, its videos newest or
/// easiest first.
class ChannelScreen extends ConsumerStatefulWidget {
  const ChannelScreen({super.key, required this.channelId});
  final String channelId;

  @override
  ConsumerState<ChannelScreen> createState() => _ChannelScreenState();
}

class _ChannelScreenState extends ConsumerState<ChannelScreen> {
  ChannelTab _tab = ChannelTab.latest;

  @override
  Widget build(BuildContext context) {
    final ch = ref.watch(channelProvider(widget.channelId));
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ch.when(
          loading: () => const Column(
            children: [
              _BackRow(),
              Expanded(child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
            ],
          ),
          error: (e, _) => Column(
            children: [
              const _BackRow(),
              Expanded(
                child: e is NotFoundException
                    ? MessageView(
                        icon: Icons.search_off_rounded,
                        title: 'Channel not found',
                        body: 'It may have been removed from Solo Tube, or the link is mistyped.',
                        action: 'Go to Home',
                        onAction: () => context.go('/home'),
                      )
                    : MessageView(
                        icon: Icons.wifi_off_rounded,
                        title: "Can't load this channel",
                        body: 'Check your connection and try again.',
                        action: 'Try again',
                        onAction: () => ref.invalidate(channelProvider(widget.channelId)),
                      ),
              ),
            ],
          ),
          data: (c) => _content(c),
        ),
      ),
    );
  }

  Widget _content(ChannelSummary c) {
    final p = context.pal;
    final sort = _tab == ChannelTab.easiest ? ChannelSort.easiest : ChannelSort.latest;
    final key = (c.id, sort);
    final following = ref.watch(followControllerProvider.select((s) => s.isFollowing(c.id, fallback: c.following)));
    final meta = [
      if (c.levelRange.isNotEmpty) c.levelRange,
      '${c.videoCount} video${c.videoCount == 1 ? '' : 's'}',
      if (c.learnerCount > 0)
        '${compactCount(c.learnerCount)} learner${c.learnerCount == 1 ? '' : 's'}'
      else if (c.subscriberCount > 0)
        '${compactCount(c.subscriberCount)} subscribers',
    ].join(' · ');
    final about = channelAbout(c);
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n.metrics.extentAfter < 600) {
          _tab == ChannelTab.clips ? ref.read(channelClipsProvider(c.id).notifier).loadMore() : ref.read(channelVideosProvider(key).notifier).loadMore();
        }
        return false;
      },
      // Pull to load the tab's list again ("Can't load videos. Pull to try again.").
      child: RefreshIndicator(
        onRefresh: () => _tab == ChannelTab.clips ? ref.read(channelClipsProvider(c.id).notifier).refresh() : ref.read(channelVideosProvider(key).notifier).refresh(),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.only(bottom: 32),
          children: [
            const _BackRow(),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: Row(
                children: [
                  ChannelAvatar(channel: c.ref, size: 56),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          c.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, letterSpacing: -0.3),
                        ),
                        const SizedBox(height: 2),
                        Text(meta, style: TextStyle(fontSize: 13, color: p.muted)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (about.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                child: _About(text: about),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
              child: Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: minTapTarget(context), // 44 px to look at (QA round 5: 44 dp on Android)
                      child: FilledButton(
                        onPressed: () => toggleFollow(context, ref, c.id, !following, title: c.title),
                        style: FilledButton.styleFrom(
                          backgroundColor: following ? p.surface : p.primaryFill,
                          foregroundColor: following ? p.text : p.primaryInk,
                          fixedSize: const Size.fromHeight(44),
                          tapTargetSize: MaterialTapTargetSize.padded,
                          shape: const StadiumBorder(),
                          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, fontFamily: 'Inter'),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (following) ...[const Icon(Icons.check_rounded, size: 18), const SizedBox(width: 6)],
                            Text(following ? 'Following' : 'Follow'),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (following) ...[const SizedBox(width: 8), MuteBellButton(channel: c.ref, muted: c.muted, size: 44)], // the bell's touch target adds 2 px
                ],
              ),
            ),
            ChannelWordsCard(channelId: c.id),
            const SizedBox(height: 16),
            _Tabs(value: _tab, onChanged: (t) => setState(() => _tab = t)),
            Divider(height: 1, color: p.raised),
            if (_tab == ChannelTab.clips) ..._clips(c) else ..._videos(key),
          ],
        ),
      ),
    );
  }

  List<Widget> _videos((String, ChannelSort) key) {
    final p = context.pal;
    final vids = ref.watch(channelVideosProvider(key));
    if (!vids.loadedOnce) {
      return const [
        Padding(
          padding: EdgeInsets.all(40),
          child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
        ),
      ];
    }
    if (vids.items.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            vids.error != null ? "Can't load videos. Pull to try again." : 'No videos with subtitles yet. Follow to hear when one is ready.',
            textAlign: TextAlign.center,
            style: TextStyle(color: p.muted),
          ),
        ),
      ];
    }
    return [
      for (final v in vids.items)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          child: VideoRow(video: v, menuShowsChannel: false, meta: '${v.channel.title} · ${formatDuration(v.durationSec)}'),
        ),
      if (vids.cursor != null) LoadMoreRow(onShown: ref.read(channelVideosProvider(key).notifier).loadMore),
    ];
  }

  List<Widget> _clips(ChannelSummary c) {
    final p = context.pal;
    final s = ref.watch(channelClipsProvider(c.id));
    if (!s.loadedOnce) {
      return const [
        Padding(
          padding: EdgeInsets.all(40),
          child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
        ),
      ];
    }
    if (s.items.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            s.error != null ? "Can't load clips. Try again in a moment." : 'No clips from this channel yet.',
            textAlign: TextAlign.center,
            style: TextStyle(color: p.muted),
          ),
        ),
      ];
    }
    return [
      for (final k in s.items)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          child: ClipRow(clip: k),
        ),
      if (s.cursor != null) LoadMoreRow(onShown: ref.read(channelClipsProvider(c.id).notifier).loadMore),
    ];
  }
}

/// The channel description: three lines, tap to read all of it.
class _About extends StatefulWidget {
  const _About({required this.text});
  final String text;

  @override
  State<_About> createState() => _AboutState();
}

class _AboutState extends State<_About> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(fontSize: 14, height: 1.5, color: context.pal.text2);
    return LayoutBuilder(
      builder: (context, box) {
        final tp = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          maxLines: 3,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: box.maxWidth);
        final long = tp.didExceedMaxLines;
        final text = Text(widget.text, maxLines: _open ? null : 3, overflow: _open ? null : TextOverflow.ellipsis, style: style);
        if (!long) return text;
        return Semantics(
          button: true,
          hint: _open ? 'Show less' : 'Show more',
          child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => setState(() => _open = !_open), child: text),
        );
      },
    );
  }
}

/// "Words you'll hear often here": a few words the channel's videos use a lot, with
/// their meaning. Hidden while loading, on error and when there are none.
class ChannelWordsCard extends ConsumerWidget {
  const ChannelWordsCard({super.key, required this.channelId});
  final String channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final words = ref.watch(channelWordsProvider(channelId)).value ?? const [];
    if (words.isEmpty) return const SizedBox.shrink();
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: p.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: const Text("Words you'll hear often here", style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final w in words)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(10)),
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: displayLemma(w.lemma),
                            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: p.text),
                          ),
                          if (w.meaning.isNotEmpty) ...[
                            const TextSpan(text: '  '),
                            TextSpan(
                              text: w.meaning,
                              style: TextStyle(fontSize: 14, color: meaningColor(context)),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// A clip as a row: the video's thumbnail with the clip's start, its title and length.
/// Opens the video at the clip.
class ClipRow extends StatelessWidget {
  const ClipRow({super.key, required this.clip});
  final Clip clip;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final title = clip.title.isNotEmpty ? clip.title : clip.video.title;
    return Semantics(
      button: true,
      label: '$title, clip from ${clip.video.title}, ${formatDuration(clip.duration)}',
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => context.push('/watch/${clip.videoId}?t=${clip.startSec.toStringAsFixed(1)}'),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 150,
              child: Stack(
                children: [
                  VideoThumb(video: clip.video, radius: 10, small: true, showProgress: false),
                  Positioned(
                    right: 6,
                    bottom: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                      decoration: BoxDecoration(color: StColors.black.withValues(alpha: 0.75), borderRadius: BorderRadius.circular(4)),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.play_arrow_rounded, size: 12, color: StColors.text),
                          Text(
                            formatDuration(clip.duration),
                            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: StColors.text),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, height: 1.35),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'From "${clip.video.title}" at ${formatDuration(clip.startSec)}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: p.muted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BackRow extends StatelessWidget {
  const _BackRow();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(6, 10, 6, 6),
    child: Align(
      alignment: Alignment.centerLeft,
      child: IconButton(
        onPressed: () => popOrGo(context, '/home'),
        icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
        tooltip: 'Back',
      ),
    ),
  );
}

class _Tabs extends StatelessWidget {
  const _Tabs({required this.value, required this.onChanged});
  final ChannelTab value;
  final ValueChanged<ChannelTab> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget tab(ChannelTab t, String label) {
      final on = t == value;
      return Semantics(
        selected: on,
        button: true,
        child: InkWell(
          onTap: () => onChanged(t),
          child: Container(
            // A full-size touch target (QA round 5: 41 px): the room goes above the label.
            constraints: BoxConstraints(minHeight: minTapTarget(context)),
            alignment: Alignment.bottomLeft,
            padding: const EdgeInsets.fromLTRB(0, 8, 0, 10),
            margin: const EdgeInsets.only(right: 22),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: on ? p.text : Colors.transparent, width: 2)),
            ),
            child: Text(
              label,
              style: TextStyle(fontSize: 15, fontWeight: on ? FontWeight.w700 : FontWeight.w600, color: on ? p.text : p.muted),
            ),
          ),
        ),
      );
    }

    // Scrolls sideways rather than overflow with large text.
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(children: [tab(ChannelTab.latest, 'Latest'), tab(ChannelTab.easiest, 'Easiest first'), tab(ChannelTab.clips, 'Clips')]),
    );
  }
}
