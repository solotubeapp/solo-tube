import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/connectivity.dart';
import '../../models/community_models.dart';
import '../../models/models.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../../widgets/nav.dart';
import '../auth/guest_prompt.dart';
import 'channel_vote_controller.dart';

/// "1,240"
String groupThousands(int n) => n.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');

/// "Ends in 3 days" / "Ends in 5 hours" / "Ends soon".
String endsIn(DateTime end, DateTime now) {
  final d = end.difference(now);
  if (d.inDays >= 1) return 'Ends in ${d.inDays} ${d.inDays == 1 ? 'day' : 'days'}';
  if (d.inHours >= 1) return 'Ends in ${d.inHours} ${d.inHours == 1 ? 'hour' : 'hours'}';
  return 'Ends soon';
}

/// The line under a channel's name: topic and level when known, else its handle.
String suggestionMeta(ChannelSuggestion c) {
  final topic = c.topicId == null ? '' : Topic.nameOf(c.topicId!);
  final parts = [if (topic.isNotEmpty) topic.split(' ').first, if (c.levelLabel.isNotEmpty) c.levelLabel];
  return parts.isNotEmpty ? parts.join(' · ') : c.handle;
}

/// Profile > Channel vote (design SuggestChannel).
class ChannelVoteScreen extends ConsumerStatefulWidget {
  const ChannelVoteScreen({super.key, this.now});

  /// Fixed clock (tests).
  final DateTime Function()? now;

  @override
  ConsumerState<ChannelVoteScreen> createState() => _ChannelVoteScreenState();
}

class _ChannelVoteScreenState extends ConsumerState<ChannelVoteScreen> {
  final _input = TextEditingController();
  bool _sending = false;
  SuggestOutcome? _outcome;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _toast(String msg) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(msg)));

  Future<bool> _needsAccount(ChannelVoteBoard b) async {
    if (b.readOnly) {
      _toast('Voting works in the Solo Tube app. This preview shows a sample.');
      return true;
    }
    if (b.canVote) return false;
    final ok = await showSignInSheet(
      context,
      ref,
      icon: Icons.how_to_vote_rounded,
      title: 'Sign in to vote',
      body: 'Suggest channels and vote for the next one we add. Your history, words and streak move to your account too.',
    );
    if (ok) await ref.read(channelVoteProvider.notifier).load();
    return true;
  }

  Future<void> _toggle(ChannelVoteBoard b, ChannelSuggestion c) async {
    if (await _needsAccount(b)) return;
    HapticFeedback.selectionClick();
    final msg = await ref.read(channelVoteProvider.notifier).toggle(c);
    if (msg != null && mounted) _toast(msg);
  }

  Future<void> _suggest(ChannelVoteBoard b) async {
    if (await _needsAccount(b) || !mounted) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _sending = true;
      _outcome = null;
    });
    final r = await ref.read(channelVoteProvider.notifier).suggest(_input.text);
    if (!mounted) return;
    setState(() {
      _sending = false;
      _outcome = r;
      if (r.ok) _input.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(channelVoteProvider);
    final b = s.board;
    Widget body;
    if (b == null && s.loading) {
      body = const Center(child: CircularProgressIndicator(strokeWidth: 2));
    } else if (b == null) {
      final offline = isNetworkError(s.error);
      body = MessageView(
        icon: offline ? Icons.wifi_off_rounded : Icons.how_to_vote_outlined,
        title: offline ? 'You’re offline' : 'Can’t load the vote',
        body: 'Check your connection and try again.',
        action: 'Try again',
        onAction: ref.read(channelVoteProvider.notifier).load,
      );
    } else {
      body = RefreshIndicator(onRefresh: ref.read(channelVoteProvider.notifier).load, child: _content(b, s));
    }
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 10, 8, 0),
              child: Row(
                children: [
                  IconButton(onPressed: () => popOrGo(context, '/profile'), icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20), tooltip: 'Back'),
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: const Text('Channel vote', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(child: body),
          ],
        ),
      ),
    );
  }

  Widget _content(ChannelVoteBoard b, ChannelVoteState s) {
    final p = context.pal;
    final now = (widget.now ?? DateTime.now)();
    final total = b.totalVotes;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(16, 10, 16, 30 + MediaQuery.paddingOf(context).bottom),
      children: [
        if (b.readOnly) ...[
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: p.border),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline_rounded, size: 20, color: p.muted),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'This preview shows a sample vote. Suggesting channels and voting work in the Solo Tube app.',
                    style: TextStyle(fontSize: 13, height: 1.45, color: p.text2),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
        ],
        Text(
          'Every week the channel with the most votes gets added, with full English + Vietnamese subtitles.',
          style: TextStyle(fontSize: 14, height: 1.5, color: p.muted),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Semantics(
              header: true,
              child: const Text('This week’s vote', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${endsIn(b.endsAt, now)} · ${groupThousands(total)} ${total == 1 ? 'vote' : 'votes'}',
                textAlign: TextAlign.end,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: p.muted),
              ),
            ),
          ],
        ),
        if (b.canVote) ...[
          const SizedBox(height: 4),
          Text(
            b.votesLeft == 0
                ? 'You’ve used your ${b.weeklyLimit} votes. Tap a channel you voted for to take a vote back.'
                : '${b.votesLeft} of ${b.weeklyLimit} votes left this week. Tap a channel to vote.',
            style: TextStyle(fontSize: 12, color: p.muted),
          ),
        ],
        const SizedBox(height: 12),
        if (b.candidates.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 18),
            child: Text(
              'No channels in the vote yet. Suggest one below.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: p.muted),
            ),
          ),
        for (final c in b.candidates) ...[
          _CandidateCard(c: c, total: total, busy: s.inFlight.contains(c.id), onTap: () => _toggle(b, c)),
          const SizedBox(height: 14),
        ],
        const SizedBox(height: 6),
        _SuggestBox(controller: _input, sending: _sending, outcome: _outcome, autoCheck: b.autoCheck, onSend: () => _suggest(b)),
        if (b.mySuggestions.isNotEmpty) ...[
          const SizedBox(height: 22),
          Text(
            'Your suggestions',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: p.text),
          ),
          const SizedBox(height: 8),
          for (final m in b.mySuggestions) _MySuggestionRow(c: m),
        ],
        if (b.winners.isNotEmpty) ...[
          const SizedBox(height: 24),
          Semantics(
            header: true,
            child: const Text('Added to Solo Tube', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
          ),
          const SizedBox(height: 10),
          for (final w in b.winners) _WinnerRow(c: w),
        ],
      ],
    );
  }
}

class _CandidateCard extends StatelessWidget {
  const _CandidateCard({required this.c, required this.total, required this.busy, required this.onTap});
  final ChannelSuggestion c;
  final int total;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final share = total <= 0 ? 0.0 : (c.votes / total).clamp(0.0, 1.0);
    final meta = suggestionMeta(c);
    final radius = BorderRadius.circular(14);
    return Semantics(
      button: true,
      selected: c.voted,
      label: '${c.label}${meta.isNotEmpty ? ', $meta' : ''}, ${c.votes} ${c.votes == 1 ? 'vote' : 'votes'}${c.voted ? ', you voted' : ''}',
      hint: c.voted ? 'Double tap to take your vote back' : 'Double tap to vote',
      excludeSemantics: true,
      child: Material(
        color: p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: c.voted ? (p.isDark ? StColors.green : p.accent) : p.surface),
        ),
        child: InkWell(
          borderRadius: radius,
          onTap: busy ? null : onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    ChannelAvatar(
                      channel: ChannelRef(id: c.channelId ?? '', title: c.label.replaceFirst('@', ''), thumbnailUrl: c.thumbnailUrl),
                      size: 36,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            c.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                          ),
                          if (meta.isNotEmpty)
                            Text(
                              meta,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12, color: p.muted),
                            ),
                        ],
                      ),
                    ),
                    if (c.voted) ...[Icon(Icons.check_rounded, size: 20, color: p.accent), const SizedBox(width: 8)],
                    Text(groupThousands(c.votes), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                  ],
                ),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: SizedBox(
                    height: 6,
                    child: Stack(
                      children: [
                        Positioned.fill(child: ColoredBox(color: p.raised)),
                        // heightFactor: 1 — a non-positioned child of a Stack gets loose
                        // constraints, so without it the fill would be 0 px tall.
                        FractionallySizedBox(
                          key: ValueKey('vote-bar-${c.id}'),
                          widthFactor: share,
                          heightFactor: 1,
                          alignment: Alignment.centerLeft,
                          child: ColoredBox(color: c.voted ? StColors.green : (p.isDark ? p.track : p.faint)),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SuggestBox extends StatelessWidget {
  const _SuggestBox({required this.controller, required this.sending, required this.outcome, required this.autoCheck, required this.onSend});
  final TextEditingController controller;
  final bool sending, autoCheck;
  final SuggestOutcome? outcome;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return CustomPaint(
      painter: _DashedBorder(color: p.border, radius: 16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Suggest a channel', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
            const SizedBox(height: 10),
            Text(
              'Paste a YouTube channel link. Channels with clear speech and human-made subtitles have the best chance.',
              style: TextStyle(fontSize: 13, height: 1.45, color: p.muted),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: controller,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => onSend(),
                    style: const TextStyle(fontSize: 15),
                    decoration: InputDecoration(
                      hintText: 'youtube.com/@channel',
                      hintStyle: TextStyle(color: p.muted),
                      filled: true,
                      fillColor: p.surface,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: p.border),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: p.text),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  height: 46,
                  child: FilledButton(
                    onPressed: sending ? null : onSend,
                    style: FilledButton.styleFrom(
                      backgroundColor: p.primaryFill,
                      foregroundColor: p.primaryInk,
                      disabledBackgroundColor: p.raised,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, fontFamily: 'Inter'),
                    ),
                    child: sending ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: p.muted)) : const Text('Send'),
                  ),
                ),
              ],
            ),
            if (outcome != null) ...[
              const SizedBox(height: 10),
              Semantics(
                liveRegion: true,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(outcome!.ok ? Icons.check_circle_rounded : Icons.error_outline_rounded, size: 18, color: outcome!.ok ? p.accent : p.danger),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(outcome!.message, style: TextStyle(fontSize: 13, height: 1.4, color: outcome!.ok ? p.text2 : p.danger)),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MySuggestionRow extends StatelessWidget {
  const _MySuggestionRow({required this.c});
  final ChannelSuggestion c;

  /// Automatic checks' reasons (an admin's reason is shown as written).
  static const _reasons = {
    'not_english': 'not an English-language channel',
    'shorts_only': 'it posts mostly Shorts',
    'made_for_kids': 'made for kids',
    'no_videos': 'no public videos yet',
  };

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final (label, color) = c.isRejected ? ('Not added', p.danger) : ('Waiting for review', p.muted);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(c.isRejected ? Icons.do_not_disturb_on_outlined : Icons.schedule_rounded, size: 18, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  c.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                ),
                Text(
                  c.isRejected && c.statusReason.isNotEmpty ? '$label · ${_reasons[c.statusReason] ?? c.statusReason}' : label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: color),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _WinnerRow extends StatelessWidget {
  const _WinnerRow({required this.c});
  final ChannelSuggestion c;

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final w = c.wonWeek;
    final when = w == null ? 'Added' : 'Won the week of ${_months[w.month - 1]} ${w.day}';
    final id = c.channelId;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: id == null ? null : () => context.push('/channel/$id'),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            ChannelAvatar(
              channel: ChannelRef(id: id ?? '', title: c.label, thumbnailUrl: c.thumbnailUrl),
              size: 36,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    c.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                  ),
                  Text(when, style: TextStyle(fontSize: 12, color: p.muted)),
                ],
              ),
            ),
            if (id != null) Icon(Icons.chevron_right_rounded, color: p.muted),
          ],
        ),
      ),
    );
  }
}

/// A dashed rounded-rectangle outline (the suggest box).
class _DashedBorder extends CustomPainter {
  const _DashedBorder({required this.color, required this.radius});
  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final path = Path()..addRRect(RRect.fromRectAndRadius((Offset.zero & size).deflate(0.5), Radius.circular(radius)));
    for (final m in path.computeMetrics()) {
      for (var d = 0.0; d < m.length; d += 7) {
        canvas.drawPath(m.extractPath(d, d + 4), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorder old) => old.color != color || old.radius != radius;
}
