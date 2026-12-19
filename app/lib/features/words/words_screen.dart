import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/entitlements.dart';
import '../../core/pos.dart';
import '../../core/words.dart';
import '../../models/models.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../../widgets/snack_bars.dart';
import '../../widgets/tap_target.dart';
import '../dictation/dictation_screen.dart';
import '../translate/pronouncer.dart';
import 'word_detail_sheet.dart';
import 'words_pdf.dart';

/// My words: what is due, the saved list by learning stage, and the way into
/// flashcards and dictation.
class WordsScreen extends ConsumerStatefulWidget {
  const WordsScreen({super.key});

  @override
  ConsumerState<WordsScreen> createState() => _WordsScreenState();
}

class _WordsScreenState extends ConsumerState<WordsScreen> {
  bool _exporting = false;
  WordBucket? _filter; // null = All

  @override
  void initState() {
    super.initState();
    // Pick up words saved or reviewed on other devices.
    Future.microtask(() => mounted ? ref.read(savedWordsProvider.notifier).sync() : null);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final now = ref.watch(minuteClockProvider);
    final words = ref.watch(savedWordsProvider);
    final overLimit = ref.watch(wordsOverLimitProvider);
    final buckets = {for (final w in words) w.key: bucketOf(w, now)};
    int count(WordBucket b) => buckets.values.where((x) => x == b).length;
    final sorted = [...words]
      ..sort((a, b) {
        final c = buckets[a.key]!.index.compareTo(buckets[b.key]!.index);
        return c != 0 ? c : a.flashcard.due.compareTo(b.flashcard.due);
      });
    final shown = _filter == null ? sorted : sorted.where((w) => buckets[w.key] == _filter).toList();

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 8, 0),
              child: Row(
                children: [
                  const Expanded(
                    child: Text('My words', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, letterSpacing: -0.5)),
                  ),
                  if (words.isNotEmpty)
                    IconButton(
                      key: const ValueKey('words-export'),
                      onPressed: _exporting ? null : () => _export(context),
                      icon: _exporting
                          ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                          : ref.watch(entitlementProvider).isPremium
                          ? const Icon(Icons.file_download_outlined)
                          // Free: the Premium mark on the icon itself, not only in the tooltip.
                          : Stack(
                              clipBehavior: Clip.none,
                              children: [
                                const Icon(Icons.file_download_outlined),
                                Positioned(
                                  right: -7,
                                  bottom: -5,
                                  child: Container(
                                    key: const ValueKey('words-export-premium'),
                                    padding: const EdgeInsets.all(1.5),
                                    decoration: BoxDecoration(color: p.bg, shape: BoxShape.circle),
                                    child: Icon(Icons.workspace_premium_rounded, size: 13, color: p.isDark ? StColors.gold : const Color(0xFFB7791F)),
                                  ),
                                ),
                              ],
                            ),
                      tooltip: ref.watch(entitlementProvider).isPremium ? 'Export to PDF' : 'Export to PDF (Premium)',
                    ),
                ],
              ),
            ),
            if (words.isEmpty)
              Expanded(
                child: MessageView(
                  icon: Icons.library_books_outlined,
                  title: 'No saved words yet',
                  body: 'While watching, tap any word in the subtitles, then tap Save. It shows up here for review with the sentence you heard.',
                  action: 'Find a video',
                  onAction: () => context.go('/home'),
                ),
              )
            else
              // Wave 3 (QA): the summary scrolls away with the list, so on a phone the
              // list gets the screen; the filter chips stay pinned on top.
              Expanded(
                child: CustomScrollView(
                  key: const ValueKey('words-scroll'),
                  slivers: [
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                        child: _SummaryCard(due: count(WordBucket.review), saved: words.length),
                      ),
                    ),
                    if (overLimit.isNotEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                          child: _OverLimitNote(count: overLimit.length),
                        ),
                      ),
                    SliverPersistentHeader(
                      pinned: true,
                      delegate: _ChipsHeader(
                        color: p.bg,
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          // The chips' touch targets reach 7.5 px above and below them.
                          padding: const EdgeInsets.fromLTRB(16, 8.5, 16, 0),
                          child: Row(
                            children: [
                              _Chip(label: 'All ${words.length}', selected: _filter == null, onTap: () => setState(() => _filter = null)),
                              for (final (b, label) in [(WordBucket.review, 'Review'), (WordBucket.learning, 'Learning'), (WordBucket.mastered, 'Mastered')])
                                _Chip(label: '$label ${count(b)}', selected: _filter == b, onTap: () => setState(() => _filter = b)),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (shown.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(32),
                            child: Text(
                              switch (_filter) {
                                WordBucket.review => 'Nothing to review right now. Nice work!',
                                WordBucket.mastered => 'Words you know well for weeks show up here.',
                                _ => 'No words here yet.',
                              },
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 14, height: 1.5, color: p.muted),
                            ),
                          ),
                        ),
                      )
                    else
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(2, 0, 2, 24),
                        sliver: SliverList.builder(
                          itemCount: shown.length,
                          itemBuilder: (context, i) => _WordRow(word: shown[i], now: now, deviceOnly: overLimit.contains(shown[i].key)),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _export(BuildContext context) async {
    if (!ref.read(entitlementProvider).isPremium) return showPremium(context, feature: 'Export to PDF');
    final messenger = ScaffoldMessenger.of(context);
    final words = ref.read(savedWordsProvider);
    if (words.isEmpty) {
      messenger.showSnackBar(const SnackBar(content: Text('Save some words first, then export them.')));
      return;
    }
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      await ref.read(wordsPdfExporterProvider)(words);
    } catch (_) {
      messenger.showSnackBar(const SnackBar(content: Text('Couldn’t create the PDF. Try again.')));
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }
}

/// The filter chips, pinned at the top of the scrolling list.
class _ChipsHeader extends SliverPersistentHeaderDelegate {
  _ChipsHeader({required this.color, required this.child});
  final Color color;
  final Widget child;

  static const height = 56.0;

  @override
  double get minExtent => height;
  @override
  double get maxExtent => height;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) => SizedBox.expand(
    child: ColoredBox(
      color: color,
      child: Align(alignment: Alignment.topLeft, child: child),
    ),
  );

  @override
  bool shouldRebuild(_ChipsHeader old) => old.child != child || old.color != color;
}

/// How close to the Free word limit "Saved" starts counting against it.
const wordsWarnBelow = 10;

class _SummaryCard extends ConsumerWidget {
  const _SummaryCard({required this.due, required this.saved});
  final int due, saved;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    ref.watch(entitlementProvider);
    final nearLimit = !ref.read(savedWordsProvider.notifier).unlimited && saved >= FreeLimits.savedWords - wordsWarnBelow;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(18)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Ready to review',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.muted),
                    ),
                    const SizedBox(height: 2),
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: '$due ',
                            style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800),
                          ),
                          TextSpan(
                            text: due == 1 ? 'word' : 'words',
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: p.muted),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text('Saved', style: TextStyle(fontSize: 13, color: p.muted)),
                  // Free, near the 50-word limit: "49 of 50 words", so the wall isn't a
                  // surprise (QA round 4 #17).
                  if (nearLimit)
                    Text.rich(
                      key: const ValueKey('saved-of-limit'),
                      TextSpan(
                        children: [
                          TextSpan(text: '$saved'),
                          TextSpan(
                            text: ' of ${FreeLimits.savedWords} words',
                            style: TextStyle(fontWeight: FontWeight.w600, color: p.muted),
                          ),
                        ],
                      ),
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                    )
                  else
                    Text('$saved ${saved == 1 ? 'word' : 'words'}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                ],
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                // "Flashcards" where "Review flashcards" doesn't fit: a 320 pt phone (#25)
                // or large text (round 4 #11).
                child: _PillButton(label: 'Review flashcards', shortLabel: 'Flashcards', primary: true, onTap: () => context.push('/flashcards')),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _PillButton(label: 'Dictation', icon: Icons.headphones_rounded, onTap: () => openDictation(context, ref)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PillButton extends StatelessWidget {
  const _PillButton({required this.label, required this.onTap, this.primary = false, this.icon, this.shortLabel});
  final String label;

  /// Shown instead of [label] when that would be cut off.
  final String? shortLabel;
  final VoidCallback onTap;
  final bool primary;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return SizedBox(
      height: 48,
      child: FilledButton(
        onPressed: () {
          HapticFeedback.lightImpact();
          onTap();
        },
        style: FilledButton.styleFrom(
          backgroundColor: primary ? p.primaryFill : p.raised,
          foregroundColor: primary ? p.primaryInk : p.text,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, fontFamily: 'Inter'),
        ),
        child: LayoutBuilder(
          builder: (context, box) {
            double widthOf(String text) {
              final painter = TextPainter(
                text: TextSpan(text: text, style: DefaultTextStyle.of(context).style),
                textScaler: MediaQuery.textScalerOf(context),
                textDirection: Directionality.of(context),
                maxLines: 1,
              )..layout();
              final w = painter.width;
              painter.dispose();
              return w;
            }

            const iconRoom = 26.0; // the icon and its gap
            var text = label;
            var withIcon = icon != null;
            final short = shortLabel;
            if (short != null && widthOf(label) > box.maxWidth - (withIcon ? iconRoom : 0)) text = short;
            // Large text on a narrow phone: the label goes before the icon does
            // (QA round 5 Android L2: "Dictat…" at 130% on 320 dp).
            if (withIcon && widthOf(text) > box.maxWidth - iconRoom) withIcon = false;
            return Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (withIcon) ...[Icon(icon, size: 18), const SizedBox(width: 8)],
                // Still too wide (larger text yet): smaller, never cut.
                Flexible(
                  child: FittedBox(fit: BoxFit.scaleDown, child: Text(text, maxLines: 1)),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    void tap() {
      HapticFeedback.selectionClick();
      onTap();
    }

    // 33 px to look at; the touch target (and the screen reader's frame) is full
    // size (QA round 5: 33 px tall).
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceSemantics(
        selected: selected,
        child: TapTarget(
          onTap: tap,
          width: false,
          child: Material(
            color: selected ? p.primaryFill : p.surface,
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: tap,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                child: Text(
                  label,
                  style: TextStyle(fontSize: 13, fontWeight: selected ? FontWeight.w700 : FontWeight.w600, color: selected ? p.primaryInk : p.text),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Meaning colour: gold on dark, a darker gold that reads on light backgrounds.
Color meaningColor(BuildContext context) => context.pal.native;

/// Words the server could not take (the account's Free list is full) stay on this
/// device; say so instead of dropping them.
class _OverLimitNote extends StatelessWidget {
  const _OverLimitNote({required this.count});
  final int count;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final words = count == 1 ? '1 word is' : '$count words are';
    return Material(
      color: p.raised,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => showPremium(context, feature: 'Unlimited saved words'),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.cloud_off_outlined, size: 20, color: p.muted),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('$words only on this device', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text(
                      'Your Free list is full, so ${count == 1 ? 'it can’t' : 'they can’t'} sync to your account. Go Premium to keep every word, or remove some words to make room.',
                      style: TextStyle(fontSize: 13, height: 1.4, color: p.muted),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: p.muted),
            ],
          ),
        ),
      ),
    );
  }
}

class _WordRow extends ConsumerWidget {
  const _WordRow({required this.word, required this.now, this.deviceOnly = false});
  final SavedWord word;
  final DateTime now;
  final bool deviceOnly; // kept on this device only (over the Free limit)

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final label = dueLabel(word, now);
    final pos = shortPos(word.entry.pos);
    final lemma = word.entry.lemma.isNotEmpty ? word.entry.lemma : word.word;
    return Dismissible(
      key: ValueKey('word-${word.key}'),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        color: context.pal.isDark ? const Color(0xFF5A1F1F) : StColors.lDanger,
        child: const Icon(Icons.delete_outline_rounded, color: Colors.white),
      ),
      onDismissed: (_) => _delete(context, ref),
      // Review #12: a button for screen readers (opens the word), with Delete as an
      // action since swiping isn't available to them.
      child: Semantics(
        container: true,
        button: true,
        customSemanticsActions: {CustomSemanticsAction(label: 'Delete $lemma'): () => _delete(context, ref)},
        child: InkWell(
          onTap: () => showWordDetailSheet(context, word),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: p.raised)),
            ),
            child: Row(
              children: [
                Material(
                  color: p.raised,
                  shape: const CircleBorder(),
                  child: IconButton(
                    onPressed: () => ref.read(pronouncerProvider).speak(lemma, Voice.us),
                    icon: Icon(Icons.volume_up_outlined, size: 20, color: p.text),
                    tooltip: 'Play pronunciation of $lemma',
                    constraints: const BoxConstraints.tightFor(width: 40, height: 40),
                    padding: EdgeInsets.zero,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: lemma,
                              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                            ),
                            if (pos.isNotEmpty)
                              TextSpan(
                                text: ' $pos',
                                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: p.muted),
                              ),
                          ],
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        word.entry.meaning,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 14, color: meaningColor(context)),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (deviceOnly) ...[
                  Tooltip(
                    message: 'Only on this device',
                    child: Icon(Icons.cloud_off_outlined, size: 16, color: p.muted),
                  ),
                  const SizedBox(width: 6),
                ],
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: switch (label) {
                      'Mastered' => p.accent,
                      'Due today' => p.text,
                      _ => p.muted,
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    HapticFeedback.mediumImpact();
    final messenger = ScaffoldMessenger.of(context);
    final notifier = ref.read(savedWordsProvider.notifier);
    final removed = await notifier.remove(word.key);
    if (removed == null) return;
    // The row is gone by now (swiped away): the messenger's context stays.
    if (!messenger.mounted) return;
    PageSnackBars.instance.show(
      messenger,
      actionSnackBar(
        messenger.context,
        content: Text('Removed “${removed.entry.lemma}”'),
        action: SnackBarAction(label: 'Undo', textColor: StColors.green, onPressed: () => notifier.restore(removed)),
      ),
    );
  }
}
