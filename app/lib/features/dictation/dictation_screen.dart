import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';

import '../../core/app_frame.dart';
import '../../core/entitlements.dart';
import '../../core/events.dart';
import '../../core/platform/back_trap.dart';
import '../../core/platform/browser_history.dart';
import '../../core/pos.dart';
import '../../core/providers.dart';
import '../../core/words.dart';
import '../../models/models.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../auth/guest_prompt.dart';
import 'checker.dart';
import 'dictation_audio.dart';
import 'dictation_controller.dart';
import 'dictation_hooks.dart';
import 'dictation_items.dart';
import 'limit_sheet.dart';
import '../../widgets/sheets.dart';
import '../../widgets/nav.dart';
import '../../widgets/tap_target.dart';
import '../../core/platform/app_platform.dart';

/// Opens dictation (all sentences, or one video's), or the "come back tomorrow"
/// sheet over the current screen when today's Free sentences are used up. Entry
/// points (Words tab button, a video) should call this rather than push the route.
Future<void> openDictation(BuildContext context, WidgetRef ref, {String? videoId}) async {
  await ref.read(dictationQuotaProvider.notifier).refresh();
  if (!context.mounted) return;
  if (ref.read(dictationQuotaProvider).reached) {
    await showDictationLimit(context, ref);
    return;
  }
  await context.push(videoId == null ? '/dictation' : '/dictation?video=$videoId');
}

/// What the learner picked on the dictation limit sheet.
enum DictationLimitChoice { premium, review, tomorrow }

/// "That's 5 dictation sentences today" sheet (LimitDictation design).
Future<DictationLimitChoice?> showDictationLimit(BuildContext context, WidgetRef ref) {
  final q = ref.read(dictationQuotaProvider);
  final saved = ref.read(savedWordsProvider).length;
  final due = ref.read(dueWordsCountProvider);
  ref.read(eventsProvider).log('limit_shown', props: {'feature': 'dictation'});
  return showAppSheet<DictationLimitChoice>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.6),
    builder: (ctx) => FreeLimitSheet(
      icon: Icons.headphones_rounded,
      title: 'That’s ${q.limit} dictation sentences today. Nice work!',
      body: 'Come back tomorrow for ${q.limit} more, or keep going now with Premium.',
      used: q.used,
      limit: q.limit,
      options: [
        LimitOption(
          icon: Icons.workspace_premium_outlined,
          title: 'Try Premium free for 7 days',
          subtitle: 'Unlimited dictation and detailed stats',
          primary: true,
          onTap: () {
            Navigator.of(ctx).pop(DictationLimitChoice.premium);
            showPremium(context, feature: 'Unlimited dictation');
          },
        ),
        LimitOption(
          icon: Icons.style_outlined,
          iconColor: context.pal.accent,
          title: 'Review your words instead',
          subtitle: saved == 0
              ? 'Save words from videos to review them'
              : due == 0
              ? '$saved saved word${saved == 1 ? '' : 's'}'
              : '$due word${due == 1 ? '' : 's'} ready to review',
          onTap: () {
            Navigator.of(ctx).pop(DictationLimitChoice.review);
            context.go('/words');
          },
        ),
        LimitOption(
          icon: Icons.schedule_rounded,
          title: 'Come back tomorrow',
          subtitle: '${q.limit} new sentences at 00:00',
          onTap: () => Navigator.of(ctx).pop(DictationLimitChoice.tomorrow),
        ),
      ],
    ),
  );
}

/// Dictation: listen to a sentence from a video, type it, see what was right.
class DictationScreen extends ConsumerStatefulWidget {
  const DictationScreen({super.key, this.videoId, this.history});

  /// Only sentences from this video (opened from a video); null = saved words and
  /// recently watched videos.
  final String? videoId;

  /// The browser's history (tests pass a fake); the platform's by default.
  final BrowserHistory? history;

  @override
  ConsumerState<DictationScreen> createState() => _DictationScreenState();
}

class _DictationScreenState extends ConsumerState<DictationScreen> {
  late final SegmentAudio _audio;
  final _input = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  final _cardKey = GlobalKey(debugLabel: 'dictation-card');

  /// The answer field moves between the layouts too: built again, it lost focus and
  /// the keyboard closed on each turn of the phone (QA round 7 Android L1).
  final _fieldKey = GlobalKey(debugLabel: 'dictation-field');
  int _index = 0;
  String? _preparedKey;
  DictationResult? _result;
  bool _hint = false;
  Future<(String, DictEntry)?>? _missed;

  @override
  void initState() {
    super.initState();
    _audio = ref.read(segmentAudioFactoryProvider)();
    _input.addListener(_onInput);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await ref.read(dictationQuotaProvider.notifier).refresh();
      if (mounted && ref.read(dictationQuotaProvider).reached) await _limitThenMaybeLeave();
    });
  }

  bool _hasText = false;
  void _onInput() {
    final has = _input.text.trim().isNotEmpty;
    if (has == _hasText) return;
    setState(() => _hasText = has);
    _syncBackTrap();
  }

  /// Web: the browser's Back asks before dropping a typed answer, like the close
  /// button and the system Back (PopScope, which go_router doesn't consult for the
  /// browser's history) do (QA round 5 Android M4, round 4 #13).
  late final BackTrap _backTrap = BackTrap(widget.history);

  void _syncBackTrap() {
    if (_unchecked && !_backTrap.armed) {
      _backTrap.arm(() => unawaited(_leave()));
    } else if (!_unchecked && _backTrap.armed) {
      _backTrap.release();
    }
  }

  Orientation? _orientation;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Turning the phone moves the answer field to the other layout. On the web the
    // browser's text field is made again there and the keyboard closes (QA round 8
    // Android M2): if it was being typed in, it is focused again once the new
    // layout is on screen.
    final o = MediaQuery.orientationOf(context);
    final was = _orientation;
    _orientation = o;
    if (was == null || was == o || !_focus.hasFocus) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => refocusAfterTurn());
  }

  /// See [didChangeDependencies].
  @visibleForTesting
  void refocusAfterTurn() {
    if (!mounted || _result != null || _fieldKey.currentContext == null) return;
    if (_focus.hasFocus) {
      if (!AppPlatform.isWeb) return; // natively the moved field keeps its focus and keyboard
      // Flutter still has the focus; the browser's field may not: hand it over again.
      _focus.unfocus();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _fieldKey.currentContext != null) _focus.requestFocus();
      });
    } else {
      _focus.requestFocus();
    }
  }

  @override
  void dispose() {
    _backTrap.dispose();
    _input.dispose();
    _focus.dispose();
    _scroll.dispose();
    _audio.dispose();
    super.dispose();
  }

  void _close() {
    _backTrap.release(); // its extra entry goes first, then the page
    popOrGo(context, '/words', history: widget.history);
  }

  /// A typed answer that hasn't been checked yet would be lost by leaving.
  bool get _unchecked => _hasText && _result == null;

  /// Back or the close button: asks first when an answer is typed but not checked.
  Future<void> _leave() async {
    if (_unchecked) {
      _focus.unfocus();
      final ok = await showConfirmSheet(
        context: context,
        title: 'Leave dictation?',
        body: 'Your answer for this sentence hasn’t been checked yet and will be lost.',
        confirmLabel: 'Leave',
        confirmKey: const ValueKey('dictation-leave'),
      );
      if (!mounted) return;
      if (!ok) {
        _syncBackTrap(); // a browser Back used up the trap: the next one asks again
        return;
      }
    }
    _close();
  }

  Future<void> _limitThenMaybeLeave() async {
    _focus.unfocus();
    final choice = await showDictationLimit(context, ref);
    if (!mounted) return;
    // "Come back tomorrow" leaves dictation. Dismissing the sheet leaves too, unless
    // a checked sentence is still on screen to read.
    if (choice == DictationLimitChoice.tomorrow || (choice == null && _result == null)) _close();
  }

  void _prepare(DictationItem item) {
    if (_preparedKey == item.key) return;
    _preparedKey = item.key;
    scheduleMicrotask(() => _audio.prepare(item));
  }

  Future<void> _check(DictationItem item) async {
    if (_input.text.trim().isEmpty || _result != null) return;
    final r = checkDictation(item.en, _input.text);
    _focus.unfocus();
    unawaited(_audio.stop());
    r.score >= 0.8 ? HapticFeedback.mediumImpact() : HapticFeedback.lightImpact();
    final missed = _lookupMissed(r);
    setState(() {
      _result = r;
      _missed = missed;
    });
    _syncBackTrap();
    // Bring the feedback into view, and the missed-word card once it has loaded,
    // so nothing stays hidden under the pinned Next button.
    _revealResult();
    unawaited(missed.then((_) => _revealResult()));
    final counted = await ref.read(dictationQuotaProvider.notifier).complete(item, r);
    if (counted && mounted) onDictationSentenceDone(ref, item, r);
  }

  void _revealResult() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients || _result == null) return;
      final end = _scroll.position.maxScrollExtent;
      if (end > _scroll.offset) _scroll.animateTo(end, duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
    });
  }

  static const _skipWords = {
    'the',
    'a',
    'an',
    'to',
    'of',
    'and',
    'or',
    'in',
    'on',
    'at',
    'is',
    'it',
    'i',
    'you',
    'we',
    'they',
    'he',
    'she',
    'be',
    'so',
    'do',
    'not',
    'but',
    'for',
    'with',
    'that',
    'this',
    'my',
    'your',
    'are',
    'was',
    'as',
    'by',
    'up',
  };

  /// The first meaningful word the learner missed, with its dictionary entry.
  Future<(String, DictEntry)?> _lookupMissed(DictationResult r) async {
    final lang = ref.read(profileProvider).nativeLang;
    final repo = ref.read(repositoryProvider);
    final words = r.missedWords.map((w) => w.toLowerCase()).where((w) => w.length > 2 && !_skipWords.contains(w) && !RegExp(r'\d').hasMatch(w)).toSet();
    for (final w in words.take(3)) {
      try {
        final e = await repo.lookup(w, lang);
        if (e.meaning.isNotEmpty) return (w, e);
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  Future<void> _next(List<DictationItem> items) async {
    if (ref.read(dictationQuotaProvider).reached) {
      await _limitThenMaybeLeave();
      return;
    }
    setState(() {
      _index++;
      _result = null;
      _missed = null;
      _hint = false;
      _input.clear();
    });
    if (_index < items.length) {
      final item = items[_index];
      _preparedKey = item.key;
      await _audio.prepare(item);
      // Play the new sentence straight away: the tap on Next is the user gesture.
      if (mounted) unawaited(_audio.play());
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<Object?>(
    canPop: !_unchecked,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) unawaited(_leave());
    },
    child: _page(context),
  );

  Widget _page(BuildContext context) {
    final p = context.pal;
    final quota = ref.watch(dictationQuotaProvider);
    final items = ref.watch(dictationItemsProvider(widget.videoId));
    return Scaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 10, 16, 0),
              child: Row(
                children: [
                  IconButton(
                    onPressed: _leave,
                    icon: Icon(Icons.close_rounded, color: p.text, size: 24),
                    tooltip: 'End dictation',
                  ),
                  const SizedBox(width: 4),
                  Text(
                    'Dictation',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: p.text),
                  ),
                  const SizedBox(width: 12),
                  // The counter takes the rest of the row and wraps rather than cut off.
                  Expanded(
                    child: quota.counterText == null
                        ? const SizedBox.shrink()
                        // The whole height of the row answers the tap (QA round 5: 16 px).
                        : TapTarget(
                            onTap: () => showDictationLimit(context, ref),
                            label: quota.counterText,
                            width: false,
                            alignment: Alignment.centerRight,
                            child: Text(
                              quota.counterText!,
                              key: const ValueKey('dictation-counter'),
                              textAlign: TextAlign.end,
                              maxLines: 2,
                              style: TextStyle(fontSize: 12, height: 1.3, fontWeight: FontWeight.w600, color: p.text),
                            ),
                          ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: items.when(
                loading: () => Center(child: CircularProgressIndicator(strokeWidth: 2.4, color: p.muted)),
                error: (_, _) => MessageView(
                  icon: Icons.wifi_off_rounded,
                  title: 'Couldn’t load sentences',
                  body: 'Check your connection and try again.',
                  action: 'Try again',
                  onAction: () => ref.invalidate(dictationItemsProvider(widget.videoId)),
                ),
                data: (list) {
                  if (list.isEmpty) {
                    return MessageView(
                      icon: Icons.headphones_rounded,
                      title: 'No sentences yet',
                      body: 'Watch a video or save a few words, then come back to practise them by ear.',
                      action: 'Find a video',
                      onAction: () => context.go('/home'),
                    );
                  }
                  if (_index >= list.length) {
                    return MessageView(
                      icon: Icons.check_circle_outline_rounded,
                      title: 'That’s every sentence for now',
                      body: 'Watch more videos or save more words to get new dictation sentences.',
                      action: 'Done',
                      onAction: _close,
                    );
                  }
                  final item = list[_index];
                  _prepare(item);
                  return _session(list, item);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _session(List<DictationItem> items, DictationItem item) {
    final p = context.pal;
    final r = _result;
    // A tablet: the exercise in the middle of the page, Check right under it (QA
    // round 5 iPad L2: pinned to the bottom it was 600 px away from the answer).
    final tablet = FrameInfo.of(context).tablet;
    final size = MediaQuery.sizeOf(context);
    // The card keeps its place in the tree's eyes when the layout changes (a
    // rotation): the hidden player in it is moved, not loaded again.
    final card = _AudioCard(key: _cardKey, audio: _audio, item: item, hint: _hint && r == null, onHint: () => setState(() => _hint = !_hint));
    final intro = Text('Listen to the sentence and type what you hear.', style: TextStyle(fontSize: 15, height: 1.5, color: p.muted));
    final answer = <Widget>[
      Text(
        'Your answer',
        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.text2),
      ),
      const SizedBox(height: 8),
      r == null ? _answerField(item, short: size.height < 480) : _ResultView(result: r),
      if (r != null) ...[
        const SizedBox(height: 16),
        _Feedback(result: r, translation: item.tr, missed: _missed),
        _MissedWordCard(missed: _missed, item: item),
      ],
    ];
    final button = r == null
        ? PrimaryButton(label: 'Check', height: 54, onPressed: _hasText ? () => _check(item) : null)
        : PrimaryButton(label: 'Next sentence', height: 54, onPressed: () => _next(items));
    if (!tablet && size.width > size.height) {
      // A phone held sideways (QA round 6 Android N3): the sentence card on the left,
      // the answer and its button on the right, the button right under the answer
      // (not pinned under a keyboard that leaves ~160 px), so the field is in view
      // when typing.
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [intro, const SizedBox(height: 12), card]),
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              key: const ValueKey('dictation-answer-side'),
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(8, 12, 16, 16),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [...answer, const SizedBox(height: 12), button],
              ),
            ),
          ),
        ],
      );
    }
    final column = Column(
      mainAxisSize: tablet ? MainAxisSize.min : MainAxisSize.max,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          fit: tablet ? FlexFit.loose : FlexFit.tight,
          child: SingleChildScrollView(
            controller: _scroll,
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [intro, const SizedBox(height: 16), card, const SizedBox(height: 16), ...answer],
            ),
          ),
        ),
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 16), child: button),
      ],
    );
    if (!tablet) return column;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: dictationMaxWidth),
        child: column,
      ),
    );
  }

  /// [short]: a short window (a phone held sideways) gets a two-line field.
  Widget _answerField(DictationItem item, {bool short = false}) {
    final p = context.pal;
    // The same field in both layouts (only the box around it changes height): a
    // field whose settings change is made again by the web engine, which drops
    // the focus. A tap anywhere in the box types in it.
    return GestureDetector(
      key: _fieldKey,
      behavior: HitTestBehavior.translucent,
      excludeFromSemantics: true,
      onTap: _focus.requestFocus,
      child: Container(
      constraints: BoxConstraints(minHeight: short ? 64 : 92),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.border, width: 1.5),
      ),
      child: TextField(
        key: const ValueKey('dictation-input'),
        controller: _input,
        focusNode: _focus,
        minLines: 2,
        maxLines: 6,
        autocorrect: false,
        enableSuggestions: false,
        textCapitalization: TextCapitalization.sentences,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _check(item),
        style: TextStyle(fontSize: 17, height: 1.6, color: p.text),
        cursorColor: context.pal.accent,
        decoration: InputDecoration(
          border: InputBorder.none,
          isCollapsed: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 8),
          hintText: 'Type what you hear',
          hintStyle: TextStyle(fontSize: 17, color: p.muted),
        ),
      ),
      ),
    );
  }
}

/// The widest the exercise gets on a tablet.
const dictationMaxWidth = 640.0;

class _AudioCard extends StatelessWidget {
  const _AudioCard({super.key, required this.audio, required this.item, required this.hint, required this.onHint});
  final SegmentAudio audio;
  final DictationItem item;
  final bool hint;
  final VoidCallback onHint;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return ClipRRect(
      borderRadius: BorderRadius.circular(22),
      child: Stack(
        children: [
          // The video plays (hidden) behind the card: its sound is the sentence. Inset
          // from the rounded edge, so its dark picture can't bleed through the
          // anti-aliased corners (review #23: hairlines in light mode).
          Positioned.fill(
            left: 24,
            top: 24,
            right: 24,
            bottom: 24,
            child: IgnorePointer(
              child: ExcludeSemantics(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: AspectRatio(aspectRatio: 16 / 9, child: audio.view()),
                ),
              ),
            ),
          ),
          PointerInterceptor(
            child: Container(
              width: double.infinity,
              color: p.surface,
              padding: const EdgeInsets.all(22),
              child: ListenableBuilder(
                listenable: audio,
                builder: (context, _) => Column(
                  children: [
                    Semantics(
                      button: true,
                      label: audio.playing ? 'Stop' : 'Play sentence',
                      child: Material(
                        color: p.primaryFill,
                        shape: const CircleBorder(),
                        child: InkWell(
                          key: const ValueKey('dictation-play'),
                          customBorder: const CircleBorder(),
                          onTap: () {
                            HapticFeedback.selectionClick();
                            audio.playing ? audio.stop() : audio.play();
                          },
                          child: SizedBox(
                            width: 84,
                            height: 84,
                            child: Icon(audio.playing ? Icons.graphic_eq_rounded : Icons.volume_up_outlined, size: 34, color: p.primaryInk),
                          ),
                        ),
                      ),
                    ),
                    // The chips' touch targets reach 7 px above and below them (the gaps
                    // around them make up for it).
                    const SizedBox(height: 9),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      runSpacing: 0,
                      children: [
                        _Chip(label: '0.75x', bold: true, selected: audio.slow, semantics: 'Slow speed', onTap: () => audio.setSlow(!audio.slow)),
                        _Chip(
                          label: 'Replay',
                          icon: Icons.replay_rounded,
                          semantics: 'Replay the sentence',
                          onTap: () {
                            HapticFeedback.selectionClick();
                            audio.play();
                          },
                        ),
                        _Chip(label: hint ? 'Hide hint' : 'Show hint', selected: hint, onTap: onHint),
                      ],
                    ),
                    if (hint) ...[
                      const SizedBox(height: 7),
                      Text(
                        dictationHint(item.en),
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 16, height: 1.5, letterSpacing: 1.2, color: p.text2, fontWeight: FontWeight.w600),
                      ),
                    ],
                    const SizedBox(height: 9),
                    Text(
                      audio.failed ? 'This video can’t be played here. Try the next sentence.' : (item.videoTitle.isEmpty ? '' : 'From “${item.videoTitle}”'),
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, height: 1.4, color: p.muted),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.onTap, this.icon, this.selected = false, this.bold = false, this.semantics});
  final String label;
  final IconData? icon;
  final bool selected, bold;
  final String? semantics;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final fg = selected ? context.pal.accent : p.text;
    // 34 px to look at, a full-size touch target (QA round 5).
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      label: semantics,
      child: TapTarget(
        onTap: onTap,
        width: false,
        child: Material(
          color: p.raised,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: selected ? p.text : Colors.transparent),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: onTap,
            child: Container(
              height: 34,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[Icon(icon, size: 14, color: fg), const SizedBox(width: 6)],
                  Text(
                    label,
                    style: TextStyle(fontSize: 13, fontWeight: bold ? FontWeight.w700 : FontWeight.w600, color: fg),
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

/// Mistakes are red: struck through in the answer, bold in the sentence. Green means
/// right everywhere else in the app ("Got it", "Saved"), so it never marks a miss
/// (QA round 5: missed words were green).
Color _red(BuildContext context) => context.pal.danger;

/// The checked answer as two lines (review #28: one interleaved line was hard to
/// read): what the learner wrote, wrong and extra words struck through in red; then
/// the sentence, the words they missed or got wrong in bold red (missing ones
/// underlined). A perfect answer is just the sentence.
///
/// A small spelling slip counts as right, so it isn't red like a miss: it gets a
/// wavy gold underline on both lines, and a key under the result says which is
/// which (QA round 4 #19: "option" for "options" and a left-out "the" looked the
/// same next to "6 of 7 right").
class _ResultView extends StatelessWidget {
  const _ResultView({required this.result});
  final DictationResult result;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final red = TextStyle(color: _red(context), decoration: TextDecoration.lineThrough, decorationColor: _red(context));
    final miss = TextStyle(color: _red(context), fontWeight: FontWeight.w700);
    const slip = TextStyle(decoration: TextDecoration.underline, decorationStyle: TextDecorationStyle.wavy, decorationColor: StColors.gold);
    final hasSlip = result.tokens.any((t) => t.mark == WordMark.typo);
    final hasMiss = result.tokens.any((t) => t.mark == WordMark.wrong || t.mark == WordMark.missing);
    List<InlineSpan> join(Iterable<(String, TextStyle?)> words) => [
      for (final (i, (text, style)) in words.indexed) ...[if (i > 0) const TextSpan(text: ' '), TextSpan(text: text, style: style)],
    ];

    final wrote = join([
      for (final t in result.tokens)
        switch (t.mark) {
          WordMark.correct => (t.text, null),
          WordMark.typo => (t.typed.isEmpty ? t.text : t.typed, slip),
          WordMark.wrong || WordMark.extra => (t.typed, red),
          WordMark.missing => ('…', TextStyle(color: p.muted)),
        },
    ]);
    final sentence = join([
      for (final t in result.tokens)
        if (t.mark != WordMark.extra)
          switch (t.mark) {
            WordMark.correct => (t.text, null),
            WordMark.missing => (
              t.text,
              miss.copyWith(decoration: TextDecoration.underline, decorationColor: _red(context), decorationStyle: TextDecorationStyle.dotted),
            ),
            WordMark.typo => (t.text, slip),
            _ => (t.text, miss),
          },
    ]);
    Widget label(String text) => Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Text(
        text,
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 0.4, color: p.muted),
      ),
    );
    final style = TextStyle(fontSize: 17, height: 1.5, color: p.text);
    return Container(
      key: const ValueKey('dictation-result'),
      constraints: const BoxConstraints(minHeight: 92),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.border, width: 1.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!result.perfect) ...[
            label('YOU WROTE'),
            Text.rich(
              TextSpan(style: style, children: wrote),
              key: const ValueKey('dictation-wrote'),
            ),
            const SizedBox(height: 12),
            label('THE SENTENCE'),
          ],
          Text.rich(
            TextSpan(style: style, children: sentence),
            key: const ValueKey('dictation-sentence'),
          ),
          if (hasSlip) ...[
            const SizedBox(height: 10),
            Text.rich(
              key: const ValueKey('dictation-key'),
              TextSpan(
                style: TextStyle(fontSize: 12, height: 1.4, color: p.muted),
                children: [
                  if (hasMiss) ...[TextSpan(text: 'Red', style: miss), const TextSpan(text: ': missed or wrong. ')],
                  const TextSpan(text: 'Wavy', style: slip),
                  const TextSpan(text: ': small spelling slip, counted right.'),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Feedback extends StatelessWidget {
  const _Feedback({required this.result, required this.translation, required this.missed});
  final DictationResult result;
  final String translation;
  final Future<(String, DictEntry)?>? missed;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final good = result.score >= 0.8;
    final bg = good ? p.accentSoft : p.surface;
    return Container(
      key: const ValueKey('dictation-feedback'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
        border: good ? null : Border.all(color: p.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(good ? Icons.check_rounded : Icons.hearing_rounded, size: 18, color: good ? p.accent : p.muted),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: FutureBuilder<(String, DictEntry)?>(
              future: missed,
              builder: (context, snap) {
                final hit = snap.data;
                final head = result.perfect ? 'Perfect, every word right.' : '${result.right} of ${result.total} word${result.total == 1 ? '' : 's'} right.';
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text.rich(
                      TextSpan(
                        style: TextStyle(fontSize: 14, height: 1.5, color: p.text2),
                        children: [
                          TextSpan(
                            text: head,
                            style: TextStyle(fontWeight: FontWeight.w700, color: p.text),
                          ),
                          if (!good && !result.perfect) const TextSpan(text: ' Listen again and compare.'),
                          if (hit != null) ...[
                            TextSpan(text: ' “${hit.$1}” here means '),
                            TextSpan(
                              text: _short(hit.$2.meaning),
                              style: TextStyle(color: context.pal.native),
                            ),
                            const TextSpan(text: '.'),
                          ],
                        ],
                      ),
                    ),
                    if (translation.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(translation, style: TextStyle(fontSize: 14, height: 1.45, color: context.pal.native)),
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

  static String _short(String meaning) => meaning.split(RegExp(r'[;,]')).first.trim();
}

class _MissedWordCard extends ConsumerWidget {
  const _MissedWordCard({required this.missed, required this.item});
  final Future<(String, DictEntry)?>? missed;
  final DictationItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    return FutureBuilder<(String, DictEntry)?>(
      future: missed,
      builder: (context, snap) {
        final e = snap.data?.$2;
        if (e == null) return const SizedBox.shrink();
        final saved = ref.watch(savedWordsProvider.select((l) => l.any((w) => w.entry.lemma.toLowerCase() == e.lemma.toLowerCase())));
        return Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: p.border),
            ),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(10)),
                  child: Icon(saved ? Icons.bookmark_rounded : Icons.bookmark_border_rounded, size: 18, color: saved ? context.pal.accent : p.text),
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
                              text: e.lemma,
                              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: p.text),
                            ),
                            if (e.pos.isNotEmpty)
                              TextSpan(
                                text: '  ${shortPos(e.pos)}',
                                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: p.muted),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        e.meaning,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13, color: context.pal.native),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                // A 32 px pill to look at, 48 px to touch (QA round 7 Android L4: 90x32).
                FilledButton(
                  key: const ValueKey('dictation-save-word'),
                  onPressed: () async {
                    HapticFeedback.mediumImpact();
                    await ref
                        .read(savedWordsProvider.notifier)
                        .toggle(SavedWord(word: e.lemma, entry: e, sentence: item.en, videoId: item.videoId, at: item.start, savedAt: DateTime.now()));
                    ref.read(eventsProvider).log(saved ? 'word_unsave' : 'word_save', videoId: item.videoId, surface: 'dictation', props: {'word': e.lemma});
                    if (!saved && context.mounted) await showGuestPrompt(context, ref);
                  },
                  style: FilledButton.styleFrom(
                    backgroundColor: saved ? p.raised : p.primaryFill,
                    foregroundColor: saved ? context.pal.accent : p.primaryInk,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.padded,
                    shape: const StadiumBorder(),
                    textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, fontFamily: 'Inter'),
                  ),
                  child: Text(saved ? 'Saved' : 'Save word'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
