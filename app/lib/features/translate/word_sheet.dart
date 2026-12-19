import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/entitlements.dart' show showPremium;
import '../../core/events.dart';
import '../../core/providers.dart';
import '../../data/channel_vocab.dart' show displayLemma;
import '../../data/repository.dart';
import '../../models/models.dart';
import '../../models/premium.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../../widgets/sheet_or_panel.dart' show PanelSide, SheetForm;
import '../../widgets/sheets.dart';
import '../../widgets/tap_target.dart';
import '../auth/guest_prompt.dart';
import '../explain/explain_button.dart';
import '../player/subtitle_band.dart' show tokenize;
import '../share/share_card.dart';
import '../share/share_screen.dart';
import '../words/word_limit_sheet.dart';
import 'pronouncer.dart';
import 'translate_limit.dart';

// Wave 3: a tapped word is a translation (Free: 20 a day, see translate_limit.dart).
final _lookupProvider = translateProvider;

/// Bottom sheet for a tapped word: IPA, pronunciation tip, US/UK/slow audio,
/// meaning in the native language, the sentence from the video, Save word.
/// Below this height the word sheet shows the meaning right under the word.
const shortSheetHeight = 480.0;

class WordSheet extends ConsumerStatefulWidget {
  const WordSheet({
    super.key,
    required this.word,
    required this.sentence,
    required this.videoId,
    required this.at,
    this.wordIndex,
    this.onReplay,
    this.cue,
    this.video,
    this.resumesVideo = true,
  });
  final String word, sentence, videoId;
  final double at;

  /// Whether closing the sheet resumes the video: the close button says so only
  /// then (QA round 7 iPhone L7: a paused video stays paused).
  final bool resumesVideo;

  /// The line [sentence] comes from and its video, for the share cards (wave 3):
  /// without them the sentence card is not offered.
  final Cue? cue;
  final VideoCard? video;

  /// Which token of [sentence] (as [tokenize] splits it) was tapped, so "In this
  /// video" highlights that occurrence. Without it, the first whole-word match.
  final int? wordIndex;
  final VoidCallback? onReplay;

  @override
  ConsumerState<WordSheet> createState() => _WordSheetState();
}

class _WordSheetState extends ConsumerState<WordSheet> {
  Voice _voice = Voice.us;
  late final Pronouncer _pronouncer;
  DictEntry? _preloaded;

  @override
  void initState() {
    super.initState();
    _pronouncer = ref.read(pronouncerProvider);
    ref.read(eventsProvider).log('word_lookup', videoId: widget.videoId, positionSec: widget.at, props: {'word': widget.word.toLowerCase()});
  }

  @override
  void dispose() {
    _pronouncer.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(profileProvider.select((p) => p.nativeLang));
    final entry = ref.watch(_lookupProvider((widget.word, lang)));
    ref.listen(_lookupProvider((widget.word, lang)), (_, next) {
      if (next.error is TranslateLimitException) ref.read(eventsProvider).log('limit_shown', props: {'feature': 'translate'});
    });
    final mq = MediaQuery.of(context);
    final e = entry.value;
    final limitErr = entry.error;
    if (limitErr is TranslateLimitException) return TranslateLimitSheet(quota: limitErr.quota);
    // The sheet sizes to its content. On a tall phone that is at most 62% (the
    // subtitles stay visible above it); on a short one (iPhone SE, a phone browser)
    // it may grow over the paused video, so the whole entry, the sentence from the
    // video included, is in view without scrolling. It always leaves the player's
    // back button row uncovered.
    // On a tablet the player keeps the tapped line in view instead ([SheetRoom]).
    //
    // As a side panel (landscape) it takes the whole height, with no drag handle
    // (QA round 7 Android L6: it ended halfway down a 360 px screen).
    final form = SheetForm.maybeOf(context);
    final panel = form?.panel ?? false;
    final maxHeight = panel ? mq.size.height : SheetRoom.limit(context, math.max(mq.size.height * 0.62, mq.size.height - mq.padding.top - 56));
    // A short sheet (landscape: under a tablet's subtitle line, a sideways phone's
    // panel) puts the meaning right under the word, so the reason for the tap is in
    // view without scrolling (QA round 6 iPad M2).
    final meaningFirst = maxHeight < shortSheetHeight;
    final rightPanel = form?.side != PanelSide.left;
    final edge = BorderSide(color: context.pal.border);
    final details = SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(20, 4, 20, e == null ? 24 + mq.padding.bottom : 14),
              child: entry.when(
                data: (e) => _content(e, meaningFirst: meaningFirst),
                loading: () => _header(null, loading: true),
                error: (err, _) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _header(null),
                    const SizedBox(height: 16),
                    Text(_errorText(err), style: TextStyle(fontSize: 14, color: context.pal.muted)),
                    if (_retryable(err))
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: SecondaryButton(label: 'Try again', onPressed: () => ref.invalidate(_lookupProvider((widget.word, lang)))),
                      ),
                  ],
                ),
              ),
            );
    return Container(
      key: const ValueKey('word-sheet-body'),
      constraints: panel ? BoxConstraints.tightFor(height: maxHeight) : BoxConstraints(maxHeight: maxHeight),
      decoration: BoxDecoration(
        color: context.pal.sheet,
        borderRadius: panel ? null : const BorderRadius.vertical(top: Radius.circular(24)),
        border: panel ? Border(left: rightPanel ? edge : BorderSide.none, right: rightPanel ? BorderSide.none : edge) : Border(top: edge),
      ),
      child: SafeArea(
        top: false,
        bottom: false,
        // A notched phone held sideways: the panel's content clears the notch.
        left: panel && !rightPanel,
        right: panel && rightPanel,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (panel)
              SizedBox(height: 12 + mq.padding.top)
            else
              Padding(
                // 4 px of the gap below sit inside the scrolling details: Share and Close
                // rise 4 px above the word, and the list would cut their touch targets
                // there (QA round 5: 48x44).
                padding: EdgeInsets.only(top: 10, bottom: mq.size.height < 700 ? 6 : 10),
                child: Center(
                  child: Container(
                    width: 40,
                    height: 5,
                    decoration: BoxDecoration(color: context.pal.handle, borderRadius: BorderRadius.circular(3)),
                  ),
                ),
              ),
            // The details scroll; Save word and AI explain stay pinned below them, so
            // they are on screen without scrolling even on a short phone browser.
            // A panel keeps them at its bottom.
            Flexible(fit: panel ? FlexFit.tight : FlexFit.loose, child: _watchOverflow(details)),
            if (e != null)
              Container(
                key: const ValueKey('word-actions'),
                padding: EdgeInsets.fromLTRB(20, _moreBelow ? 12 : 0, 20, 16 + mq.padding.bottom),
                // More details under the pinned buttons: a hairline says the list
                // goes on (QA round 7 iPhone L4: the chips looked cut in half).
                decoration: BoxDecoration(
                  color: context.pal.sheet,
                  border: _moreBelow ? Border(top: edge) : null,
                ),
                child: _actions(e),
              ),
          ],
        ),
      ),
    );
  }

  /// Whether the details go on below the pinned buttons (they are scrolled).
  bool _moreBelow = false;

  Widget _watchOverflow(Widget details) => NotificationListener<Notification>(
    onNotification: (n) {
      final metrics = switch (n) {
        ScrollMetricsNotification(:final metrics) => metrics,
        ScrollUpdateNotification(:final metrics) when n.depth == 0 => metrics,
        _ => null,
      };
      if (metrics != null) {
        final more = metrics.extentAfter > 0.5;
        if (more != _moreBelow) setState(() => _moreBelow = more);
      }
      return false;
    },
    child: details,
  );

  static int? _status(Object err) => err is DioException ? err.response?.statusCode : null;

  static String _errorText(Object err) {
    if (err is NotFoundException) return 'No dictionary entry for this word yet.';
    return switch (_status(err)) {
      400 => 'This isn\'t a dictionary word.',
      429 => 'Too many new words looked up today. Try again later.',
      _ => "Couldn't load the meaning. Check your connection.",
    };
  }

  static bool _retryable(Object err) => err is! NotFoundException && _status(err) != 400 && _status(err) != 429;

  Widget _header(DictEntry? e, {bool loading = false}) {
    final ipa = e == null ? '' : (_pronouncer.accent == Voice.uk && e.ipaUk.isNotEmpty ? e.ipaUk : e.ipaUs);
    final sub = [if (ipa.isNotEmpty) ipa, if (e != null && e.pos.isNotEmpty) e.pos].join(' · ');
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                displayLemma(e?.lemma.isNotEmpty == true ? e!.lemma : widget.word),
                style: TextStyle(fontSize: 30, fontWeight: FontWeight.w800, letterSpacing: -0.5, color: context.pal.text),
              ),
              if (sub.isNotEmpty) ...[const SizedBox(height: 4), Text(sub, style: TextStyle(fontSize: 15, color: context.pal.muted))],
              if (loading) ...[
                const SizedBox(height: 12),
                SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: context.pal.muted)),
              ],
            ],
          ),
        ),
        if (e != null)
          Transform.translate(
            offset: const Offset(10, -4),
            child: IconButton(
              key: const ValueKey('share-word'),
              onPressed: () => _shareWord(e),
              icon: Icon(Icons.ios_share_rounded, color: context.pal.muted, size: 22),
              tooltip: 'Share word card',
            ),
          ),
        Transform.translate(
          offset: const Offset(10, -4),
          child: IconButton(
            onPressed: () => Navigator.of(context).pop(),
            icon: Icon(Icons.close_rounded, color: context.pal.muted),
            tooltip: widget.resumesVideo ? 'Close and resume video' : 'Close',
          ),
        ),
      ],
    );
  }

  Widget _content(DictEntry e, {required bool meaningFirst}) {
    if (!identical(_preloaded, e)) {
      _preloaded = e;
      _pronouncer.preload(e);
    }
    final meaning = Container(
      key: const ValueKey('word-meaning'),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(color: context.pal.surface, borderRadius: BorderRadius.circular(16)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'TIẾNG VIỆT',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: context.pal.muted, letterSpacing: 0.4),
          ),
          const SizedBox(height: 8),
          Text(
            e.meaning,
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: context.pal.native, height: 1.35),
          ),
          if (e.definition.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(e.definition, style: TextStyle(fontSize: 14, color: context.pal.text2, height: 1.5)),
          ],
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(e),
        if (meaningFirst) ...[const SizedBox(height: 10), meaning],
        if (translationsLeft(ref.watch(translationQuotaProvider)) case final left? when left >= 0 && left <= translationsWarnBelow) ...[
          const SizedBox(height: 8),
          _TranslationsLeft(left: left),
        ],
        if (e.tip.isNotEmpty) ...[const SizedBox(height: 8), PronunciationTip(e.tip)],
        // The voice chips are 36 px to look at and [minTapTarget] tall to touch: the
        // gaps around them give up what the touch area adds (QA round 4 #21).
        SizedBox(height: 12 - voiceChipOverhang(context)),
        Row(
          children: [
            for (final v in Voice.values) ...[
              _VoiceChip(
                label: switch (v) {
                  Voice.us => 'US',
                  Voice.uk => 'UK',
                  Voice.slow => 'Slow',
                },
                selected: _voice == v,
                onTap: () {
                  setState(() => _voice = v);
                  _pronouncer.play(e.lemma.isNotEmpty ? e : _withLemma(e), v);
                },
              ),
              const SizedBox(width: 6),
            ],
          ],
        ),
        SizedBox(height: 14 - voiceChipOverhang(context)),
        if (!meaningFirst) ...[meaning, const SizedBox(height: 12)],
        Container(
          padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: context.pal.border),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'IN THIS VIDEO · ${formatDuration(widget.at)}',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: context.pal.muted),
                    ),
                    const SizedBox(height: 4),
                    _sentence(),
                  ],
                ),
              ),
              if (widget.cue != null && widget.video != null) ...[
                const SizedBox(width: 8),
                Material(
                  color: context.pal.raised,
                  shape: const CircleBorder(),
                  child: IconButton(
                    key: const ValueKey('share-sentence'),
                    onPressed: _shareSentence,
                    icon: Icon(Icons.ios_share_rounded, color: context.pal.text, size: 20),
                    tooltip: 'Share this sentence',
                  ),
                ),
              ],
              if (widget.onReplay != null) ...[
                const SizedBox(width: 8),
                Material(
                  color: context.pal.raised,
                  shape: const CircleBorder(),
                  child: IconButton(
                    onPressed: () {
                      Navigator.of(context).pop();
                      widget.onReplay!();
                    },
                    icon: Icon(Icons.replay_rounded, color: context.pal.text),
                    tooltip: 'Replay this sentence',
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  /// Save word + AI explain (wave 2) side by side. Save word sizes to its label;
  /// AI explain takes the rest. Below 300 pt of room (a 320 pt iPhone SE) Save word
  /// says "Save" and both buttons tighten, so neither label is cut.
  Widget _actions(DictEntry e) => LayoutBuilder(builder: (context, c) => _actionsRow(e, compact: c.maxWidth < 300));

  Widget _actionsRow(DictEntry e, {required bool compact}) {
    final saved = ref.watch(savedWordsProvider.select((l) => l.any((w) => w.entry.lemma.toLowerCase() == e.lemma.toLowerCase())));
    return Row(
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(minWidth: compact ? 0 : 128),
          child: SizedBox(
            height: 52,
            child: FilledButton.icon(
              key: const ValueKey('save-word-button'),
              onPressed: () async {
                HapticFeedback.mediumImpact();
                final wasSaved = saved;
                final result = await ref
                    .read(savedWordsProvider.notifier)
                    .toggle(SavedWord(word: widget.word, entry: e, sentence: widget.sentence, videoId: widget.videoId, at: widget.at, savedAt: DateTime.now()));
                if (result == SaveResult.limitReached) {
                  if (mounted) await showWordLimitSheet(context); // wave 2: Free list is full
                  return;
                }
                ref.read(eventsProvider).log(wasSaved ? 'word_unsave' : 'word_save', videoId: widget.videoId, props: {'word': e.lemma});
                if (!wasSaved && mounted) await showGuestPrompt(context, ref);
              },
              icon: Icon(saved ? Icons.bookmark_rounded : Icons.bookmark_border_rounded, size: 20),
              label: Text(saved ? 'Saved' : (compact ? 'Save' : 'Save word')),
              style: FilledButton.styleFrom(
                backgroundColor: saved ? context.pal.raised2 : context.pal.primaryFill,
                foregroundColor: saved ? context.pal.accent : context.pal.primaryInk,
                side: BorderSide(color: context.pal.text),
                padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 16),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, fontFamily: 'Inter'),
              ),
            ),
          ),
        ),
        SizedBox(width: compact ? 8 : 10),
        Expanded(
          child: AiExplainButton(videoId: widget.videoId, at: widget.at, sentence: widget.sentence, focus: widget.word, compact: compact),
        ),
      ],
    );
  }

  /// The word's story card (wave 3).
  void _shareWord(DictEntry e) {
    final ipa = _pronouncer.accent == Voice.uk && e.ipaUk.isNotEmpty ? e.ipaUk : e.ipaUs;
    showShareCard(
      context,
      WordCardData(
        word: e.lemma.isNotEmpty ? e.lemma : widget.word,
        meaning: e.meaning,
        ipa: ipa,
        pos: e.pos,
        example: widget.sentence,
        videoId: widget.videoId,
        at: widget.at,
        videoTitle: widget.video?.title ?? '',
      ),
    );
  }

  /// The sentence's story card (wave 3): the line, its translation and the video.
  void _shareSentence() {
    final cue = widget.cue!, v = widget.video!;
    showShareCard(
      context,
      SentenceCardData(
        en: cue.en,
        native: cue.tr,
        videoId: v.id,
        cue: cue.index,
        startSec: cue.start,
        videoTitle: v.title,
        channelTitle: v.channel.title,
        thumbnailUrl: v.thumbnailUrl,
        highlight: widget.word,
      ),
    );
  }

  DictEntry _withLemma(DictEntry e) => DictEntry(
    lemma: widget.word,
    ipaUs: e.ipaUs,
    ipaUk: e.ipaUk,
    pos: e.pos,
    meaning: e.meaning,
    definition: e.definition,
    tip: e.tip,
    audioUs: e.audioUs,
    audioUk: e.audioUk,
    audioUsSlow: e.audioUsSlow,
    audioUkSlow: e.audioUkSlow,
  );

  Widget _sentence() {
    final s = widget.sentence;
    final r = tappedWordRange(s, widget.word, widget.wordIndex);
    final base = TextStyle(fontSize: 14, height: 1.45, color: context.pal.text);
    if (r == null) return Text(s, style: base);
    return Text.rich(
      TextSpan(
        style: base,
        children: [
          TextSpan(text: s.substring(0, r.start)),
          TextSpan(
            text: s.substring(r.start, r.end),
            style: TextStyle(fontWeight: FontWeight.w700, color: context.pal.accent),
          ),
          TextSpan(text: s.substring(r.end)),
        ],
      ),
    );
  }
}

/// How far a voice chip's touch area reaches past its 36 px look, above and below.
double voiceChipOverhang(BuildContext context) => (minTapTarget(context) - 36) / 2;

class _VoiceChip extends StatelessWidget {
  const _VoiceChip({required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => TapTarget(
    label: 'Play $label pronunciation',
    width: false,
    onTap: onTap,
    child: Material(
      color: selected ? context.pal.raised2 : context.pal.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: selected ? context.pal.text : context.pal.border),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.volume_down_rounded, size: 16, color: selected ? context.pal.accent : context.pal.text2),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: selected ? context.pal.accent : context.pal.text2),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// The pronunciation tip under the IPA (Translate.png): a small bulb and the
/// tip, with the stressed syllable written in capitals shown bold
/// ("Nhấn âm 2: com-MUTE").
class PronunciationTip extends StatelessWidget {
  const PronunciationTip(this.tip, {super.key});
  final String tip;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: EdgeInsets.only(top: 2),
        child: Icon(Icons.lightbulb_outline_rounded, size: 14, color: context.pal.muted),
      ),
      const SizedBox(width: 6),
      Expanded(
        child: Text.rich(
          TextSpan(
            children: [
              for (final (text, stressed) in splitStress(tip))
                TextSpan(
                  text: text,
                  style: stressed ? TextStyle(fontWeight: FontWeight.w700, color: context.pal.text2) : null,
                ),
            ],
          ),
          style: TextStyle(fontSize: 13, height: 1.4, color: context.pal.muted),
        ),
      ),
    ],
  );
}

final _stressRun = RegExp(r"[A-Z]{2,}|(?<![\p{L}'])[A-Z](?=-)", unicode: true);

/// Splits a tip into runs, marking the stressed syllables: runs of two or more
/// capital Latin letters ("MUTE" in "com-MUTE"), or a single capital that is a
/// whole syllable ("A" in "A-li").
List<(String, bool)> splitStress(String tip) {
  final out = <(String, bool)>[];
  var at = 0;
  for (final m in _stressRun.allMatches(tip)) {
    if (m.start > at) out.add((tip.substring(at, m.start), false));
    out.add((m[0]!, true));
    at = m.end;
  }
  if (at < tip.length) out.add((tip.substring(at), false));
  return out;
}

/// Where [word] sits in [sentence]: the token at [wordIndex] (as [tokenize]
/// splits the line) when it is that word, otherwise the first token that is the
/// whole word ("a" never matches inside "Singapore"). Null when the word isn't
/// in the sentence.
@visibleForTesting
TextRange? tappedWordRange(String sentence, String word, int? wordIndex) {
  final w = word.toLowerCase();
  if (w.isEmpty) return null;
  final tokens = tokenize(sentence);
  TextRange? rangeOf(int i) {
    final t = tokens[i];
    if (t.word.toLowerCase() != w) return null;
    final start = t.start + t.text.indexOf(t.word);
    return TextRange(start: start, end: start + t.word.length);
  }

  if (wordIndex != null && wordIndex >= 0 && wordIndex < tokens.length) {
    final r = rangeOf(wordIndex);
    if (r != null) return r;
  }
  for (var i = 0; i < tokens.length; i++) {
    final r = rangeOf(i);
    if (r != null) return r;
  }
  return null;
}

/// "3 free translations left today" (review #26); opens Premium. After the last
/// one it says so, so the next tap's limit sheet isn't a surprise (QA round 4 #17).
class _TranslationsLeft extends StatelessWidget {
  const _TranslationsLeft({required this.left});
  final int left;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Align(
      alignment: Alignment.centerLeft,
      child: Semantics(
        button: true,
        child: Material(
          color: p.raised,
          borderRadius: BorderRadius.circular(999),
          child: InkWell(
            key: const ValueKey('translations-left'),
            borderRadius: BorderRadius.circular(999),
            onTap: () => showPremium(context, feature: 'Unlimited translations'),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.translate_rounded, size: 14, color: p.text2),
                  const SizedBox(width: 6),
                  Text(
                    left == 0 ? 'That was your last free translation today' : '$left free translation${left == 1 ? '' : 's'} left today',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.text2),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
