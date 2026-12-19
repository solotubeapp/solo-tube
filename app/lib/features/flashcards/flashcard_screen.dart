import 'dart:math' as math;

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_frame.dart';
import '../../core/entitlements.dart';
import '../../core/streak.dart';
import '../../core/words.dart';
import '../../models/fsrs.dart';
import '../../models/models.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../translate/pronouncer.dart';
import '../words/word_detail_sheet.dart';
import 'flashcard_session.dart';
import '../../widgets/nav.dart';

/// Flashcards (route /flashcards): swipe right "Got it", left "Study again", tap to
/// flip. Answers are scheduled on the device with FSRS and synced when the session ends.
class FlashcardScreen extends ConsumerStatefulWidget {
  const FlashcardScreen({super.key});

  @override
  ConsumerState<FlashcardScreen> createState() => _FlashcardScreenState();
}

class _FlashcardScreenState extends ConsumerState<FlashcardScreen> {
  late FlashcardSession _session;
  late final SavedWordsNotifier _words;
  final _focus = FocusNode();
  final _card = GlobalKey<_SwipeCardState>();
  int _shown = 0; // bumps for every card shown, so a re-queued card starts face up
  DateTime _shownAt = DateTime.now();

  @override
  void initState() {
    super.initState();
    _words = ref.read(savedWordsProvider.notifier);
    _session = FlashcardSession.forWords(ref.read(savedWordsProvider), ref.read(clockProvider)());
    _words.beginSession();
  }

  // A phone held sideways: the whole screen, the card beside its buttons.
  final _window = AppFrame.fullWindow.request(FullWindow.phoneLandscape);

  @override
  void dispose() {
    _window.release();
    _words.endSession();
    _focus.dispose();
    super.dispose();
  }

  void _answer(Rating rating) {
    final key = _session.current;
    if (key == null) return;
    rating == Rating.good ? HapticFeedback.lightImpact() : HapticFeedback.mediumImpact();
    final record = _words.review(key, rating, took: DateTime.now().difference(_shownAt));
    setState(() {
      _session.answer(rating, record);
      _next();
    });
  }

  void _next() {
    _shown++;
    _shownAt = DateTime.now();
    // Skip words deleted while the session is open.
    while (!_session.finished && _words.find(_session.current!) == null) {
      _session.skip();
    }
  }

  /// Another round with the words that are due now, in place: replacing the route
  /// with itself kept this screen (and its finished session) when /flashcards was the
  /// first page, as after a reload or a link.
  void _again() {
    _words.endSession();
    setState(() {
      _session = FlashcardSession.forWords(ref.read(savedWordsProvider), ref.read(clockProvider)());
      _shown++;
      _shownAt = DateTime.now();
    });
    _words.beginSession();
  }

  void _undo() {
    final record = _session.undo();
    if (record == null) return;
    HapticFeedback.selectionClick();
    _words.undoReview(record);
    setState(() {
      _shown++;
      _shownAt = DateTime.now();
    });
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent || _session.finished) return KeyEventResult.ignored;
    switch (e.logicalKey) {
      case LogicalKeyboardKey.arrowRight:
        _card.currentState?.flyOut(Rating.good);
      case LogicalKeyboardKey.arrowLeft:
        _card.currentState?.flyOut(Rating.again);
      case LogicalKeyboardKey.space || LogicalKeyboardKey.enter:
        _card.currentState?.flip();
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final words = {for (final w in ref.watch(savedWordsProvider)) w.key: w};
    final front = ref.watch(flashcardFrontProvider);
    final current = _session.current == null ? null : words[_session.current];
    final upNext = _session.upNext == null ? null : words[_session.upNext];
    final finished = _session.finished || current == null;

    return Scaffold(
      body: SafeArea(
        child: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: _onKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 10), // same inset as every page header
              // 44 px, taller when large text needs it (QA round 5: 130% text).
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Positioned(
                      left: 6,
                      top: 0,
                      bottom: 0,
                      child: IconButton(
                        onPressed: () => _leave(context),
                        icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
                        tooltip: 'Back to My words',
                      ),
                    ),
                    Center(
                      heightFactor: 1,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('Flashcards', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                          if (_session.total > 0 && !finished)
                            Text(
                              '${math.min(_session.position, _session.steps)} of ${_session.steps}${_session.practice ? ' · practice' : ''}',
                              style: TextStyle(fontSize: 12, color: p.muted),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              if (_session.total == 0)
                Expanded(
                  child: MessageView(
                    icon: Icons.library_books_outlined,
                    title: 'No words to review',
                    body: 'Save words while you watch. They show up here as flashcards with the sentence you heard.',
                    action: 'Find a video',
                    onAction: () => context.go('/home'),
                  ),
                )
              else if (finished)
                Expanded(child: _Summary(session: _session, onUndo: _session.canUndo ? _undo : null, onAgain: _again))
              else
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, c) {
                      final card = Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Center(
                          child: ConstrainedBox(
                            // A readable card on a tablet, not a page-wide one.
                            constraints: const BoxConstraints(maxHeight: FlashcardLayout.cardMaxHeight, maxWidth: FlashcardLayout.cardMaxWidth),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                if (upNext != null)
                                  Transform.translate(
                                    offset: const Offset(0, 8),
                                    child: Transform.scale(
                                      scale: 0.95,
                                      child: _CardFace(word: upNext, showBack: false, front: front, hint: false, dim: true),
                                    ),
                                  ),
                                _SwipeCard(
                                  key: _card,
                                  cardKey: ValueKey('${current.key}#$_shown'),
                                  word: current,
                                  front: front,
                                  // The swipe hint teaches the gesture on the first card only
                                  // (review #28); the buttons below stay.
                                  hint: _shown == 0,
                                  onSwiped: _answer,
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                      final side = FlashcardLayout.sideBySide(c.biggest);
                      final counters = _EdgeCounters(
                        again: _session.studyAgain,
                        gotIt: _session.gotIt,
                        onAgain: () => _card.currentState?.flyOut(Rating.again),
                        onGotIt: () => _card.currentState?.flyOut(Rating.good),
                        stacked: side,
                      );
                      final roundButtons = Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _RoundButton(icon: Icons.undo_rounded, tooltip: 'Undo last card', onPressed: _session.canUndo ? _undo : null),
                          const SizedBox(width: 20),
                          _RoundButton(
                            icon: Icons.volume_up_outlined,
                            tooltip: 'Play pronunciation',
                            onPressed: () => ref.read(pronouncerProvider).speak(_lemma(current), Voice.us),
                          ),
                        ],
                      );
                      if (side) {
                        // A phone held sideways: the card beside its buttons, so it
                        // keeps the height to show the word (QA round 5 Android M2).
                        return Row(
                          children: [
                            Expanded(
                              child: Padding(padding: const EdgeInsets.fromLTRB(0, 8, 0, 16), child: card),
                            ),
                            SizedBox(
                              width: FlashcardLayout.sidePanelWidth,
                              child: Center(
                                child: SingleChildScrollView(
                                  padding: const EdgeInsets.fromLTRB(0, 8, 16, 16),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      counters,
                                      if (current.videoId.isNotEmpty) ...[const SizedBox(height: 12), _WatchMomentButton(word: current)],
                                      const SizedBox(height: 12),
                                      roundButtons,
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        );
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const SizedBox(height: 16),
                          Expanded(child: card),
                          const SizedBox(height: 18),
                          // Under the card on a tablet, not at the page's edges.
                          Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: FlashcardLayout.cardMaxWidth + 32),
                              child: counters,
                            ),
                          ),
                          const SizedBox(height: 18),
                          if (current.videoId.isNotEmpty)
                            Padding(
                              padding: EdgeInsets.symmetric(horizontal: c.maxWidth < 360 ? 16 : 40),
                              child: Center(
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(maxWidth: FlashcardLayout.cardMaxWidth),
                                  child: _WatchMomentButton(word: current),
                                ),
                              ),
                            ),
                          const SizedBox(height: 18),
                          roundButtons,
                          const SizedBox(height: 24),
                        ],
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// How the flashcard screen shares its room.
abstract final class FlashcardLayout {
  static const cardMaxHeight = 520.0;
  static const cardMaxWidth = 560.0;
  static const sidePanelWidth = 232.0;

  /// Below this height the card goes beside its buttons (when the room is wider
  /// than tall): under them it would shrink to a strip (QA round 5 Android M2).
  static const sideBySideBelow = 440.0;

  static bool sideBySide(Size room) => room.height < sideBySideBelow && room.width > room.height;
}

/// Back to My words (also when the screen was opened directly by URL).
void _leave(BuildContext context) => popOrGo(context, '/words');

String _lemma(SavedWord w) => w.entry.lemma.isNotEmpty ? w.entry.lemma : w.word;

// ---------------------------------------------------------------- swipe card

/// The top card: follows the finger with a tilt, flies off past a threshold (or on a
/// fling), springs back otherwise; a tap flips it in 3D.
class _SwipeCard extends StatefulWidget {
  const _SwipeCard({super.key, required this.cardKey, required this.word, required this.front, required this.onSwiped, this.hint = true});
  final bool hint;
  final Key cardKey;
  final SavedWord word;
  final FlashcardFront front;
  final ValueChanged<Rating> onSwiped;

  @override
  State<_SwipeCard> createState() => _SwipeCardState();
}

class _SwipeCardState extends State<_SwipeCard> with TickerProviderStateMixin {
  late final AnimationController _flip = AnimationController(vsync: this, duration: const Duration(milliseconds: 420));
  late final AnimationController _move = AnimationController(vsync: this);
  Offset _drag = Offset.zero;
  Animation<Offset>? _moveAnim;
  bool _flying = false;
  double _width = 360;

  @override
  void initState() {
    super.initState();
    _move.addListener(() => setState(() => _drag = _moveAnim!.value));
  }

  @override
  void didUpdateWidget(_SwipeCard old) {
    super.didUpdateWidget(old);
    if (old.cardKey != widget.cardKey) {
      // A new card (or the same word re-queued / undone): face up, centred.
      _move.stop();
      _flip.value = 0;
      _drag = Offset.zero;
      _flying = false;
    }
  }

  @override
  void dispose() {
    _flip.dispose();
    _move.dispose();
    super.dispose();
  }

  void flip() {
    if (_flying) return;
    HapticFeedback.selectionClick();
    _flip.value < 0.5 ? _flip.forward() : _flip.reverse();
  }

  void _animateTo(Offset target, Duration d, Curve curve) {
    _moveAnim = Tween(begin: _drag, end: target).animate(CurvedAnimation(parent: _move, curve: curve));
    _move
      ..duration = d
      ..forward(from: 0);
  }

  Future<void> flyOut(Rating r) async {
    if (_flying) return;
    _flying = true;
    final dir = r == Rating.good ? 1.0 : -1.0;
    _animateTo(Offset(dir * _width * 1.5, _drag.dy + 40), const Duration(milliseconds: 260), Curves.easeIn);
    await _move.forward();
    if (mounted) widget.onSwiped(r);
  }

  void _onEnd(DragEndDetails d) {
    final vx = d.velocity.pixelsPerSecond.dx;
    if (_drag.dx > _width * 0.28 || vx > 800) {
      flyOut(Rating.good);
    } else if (_drag.dx < -_width * 0.28 || vx < -800) {
      flyOut(Rating.again);
    } else {
      _animateTo(Offset.zero, const Duration(milliseconds: 380), Curves.easeOutBack);
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        _width = c.maxWidth;
        final progress = (_drag.dx / (_width * 0.28)).clamp(-1.0, 1.0);
        return Semantics(
          // Its own node in every layout: beside the buttons (a phone held sideways)
          // it would otherwise merge into the page's.
          container: true,
          label: 'Flashcard, tap to flip',
          customSemanticsActions: {
            const CustomSemanticsAction(label: 'Got it'): () => flyOut(Rating.good),
            const CustomSemanticsAction(label: 'Study again'): () => flyOut(Rating.again),
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: flip,
            onPanStart: (_) => _move.stop(),
            onPanUpdate: _flying ? null : (d) => setState(() => _drag += d.delta),
            onPanEnd: _flying ? null : _onEnd,
            child: Transform.translate(
              offset: _drag,
              child: Transform.rotate(
                angle: _drag.dx / _width * 0.35,
                alignment: const Alignment(0, 1.6),
                child: AnimatedBuilder(
                  animation: _flip,
                  builder: (context, _) {
                    final t = Curves.easeInOut.transform(_flip.value);
                    final back = t > 0.5;
                    return Transform(
                      alignment: Alignment.center,
                      transform: Matrix4.identity()
                        ..setEntry(3, 2, 0.0012)
                        ..rotateY(math.pi * t + (back ? math.pi : 0)),
                      child: _CardFace(key: widget.cardKey, word: widget.word, showBack: back, front: widget.front, hint: widget.hint && !back, swipe: progress),
                    );
                  },
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// One side of a card. [swipe] -1..1 shows the "Study again" / "Got it" banner.
class _CardFace extends StatelessWidget {
  const _CardFace({super.key, required this.word, required this.showBack, required this.front, this.hint = true, this.swipe = 0, this.dim = false});
  final SavedWord word;
  final bool showBack, hint, dim;
  final FlashcardFront front;
  final double swipe;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final dark = p.isDark;
    final englishSide = (front == FlashcardFront.english) != showBack;
    return Container(
      decoration: BoxDecoration(
        color: dim ? Color.alphaBlend(Colors.black.withValues(alpha: 0.18), p.surface) : p.surface,
        borderRadius: BorderRadius.circular(22),
        boxShadow: dim
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: dark ? 0.35 : 0.12),
                  blurRadius: 24,
                  offset: const Offset(0, 8),
                ),
              ],
      ),
      clipBehavior: Clip.antiAlias,
      child: dim
          ? null
          : Column(
              children: [
                if (swipe.abs() > 0.08)
                  Opacity(
                    opacity: swipe.abs(),
                    child: Container(
                      height: 44,
                      color: swipe > 0 ? StColors.green : StColors.muted,
                      alignment: Alignment.center,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(swipe > 0 ? Icons.check_rounded : Icons.replay_rounded, size: 18, color: StColors.bg),
                          const SizedBox(width: 8),
                          Text(
                            swipe > 0 ? 'Got it' : 'Study again',
                            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: StColors.bg),
                          ),
                        ],
                      ),
                    ),
                  )
                else if (hint)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(999)),
                      child: Text(
                        '← Swipe left: study again · Swipe right: got it →',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.text2),
                      ),
                    ),
                  )
                else
                  const SizedBox(height: 16),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
                    child: Center(child: SingleChildScrollView(child: showBack ? _back(context, englishSide) : _front(context, englishSide))),
                  ),
                ),
                Container(
                  height: 48,
                  color: p.raised,
                  alignment: Alignment.center,
                  child: Text(
                    'Tap to flip',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.muted),
                  ),
                ),
              ],
            ),
    );
  }

  Color _gold(BuildContext context) => context.pal.native;

  Widget _front(BuildContext context, bool english) {
    final p = context.pal;
    final e = word.entry;
    if (!english) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            e.meaning,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 28, height: 1.3, fontWeight: FontWeight.w800, color: _gold(context)),
          ),
          if (e.pos.isNotEmpty) ...[const SizedBox(height: 12), _PosChip(e.pos)],
        ],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(_lemma(word), style: const TextStyle(fontSize: 40, fontWeight: FontWeight.w800, letterSpacing: -0.5)),
        ),
        if (e.ipaUs.isNotEmpty) ...[const SizedBox(height: 10), Text(e.ipaUs, style: TextStyle(fontSize: 17, color: p.text2))],
        if (e.pos.isNotEmpty) ...[const SizedBox(height: 10), _PosChip(e.pos)],
      ],
    );
  }

  /// Back: the other language + the English sentence the word was saved from.
  Widget _back(BuildContext context, bool english) {
    final p = context.pal;
    final e = word.entry;
    final sentence = word.sentence.isEmpty
        ? null
        : Container(
            width: double.infinity,
            margin: const EdgeInsets.only(top: 6),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(14)),
            child: HighlightedSentence(
              sentence: word.sentence,
              word: word.word,
              lemma: _lemma(word),
              quoted: true,
              style: TextStyle(fontSize: 15, height: 1.45, fontWeight: FontWeight.w600, color: p.text),
            ),
          );
    final header = [_lemma(word), if (e.pos.isNotEmpty) e.pos].join(' · ');
    if (english) {
      // Native front: the English word on the back.
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(_lemma(word), style: const TextStyle(fontSize: 36, fontWeight: FontWeight.w800, letterSpacing: -0.5)),
          ),
          if (e.ipaUs.isNotEmpty) ...[const SizedBox(height: 8), Text(e.ipaUs, style: TextStyle(fontSize: 16, color: p.text2))],
          const SizedBox(height: 14),
          ?sentence,
        ],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          header,
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.muted),
        ),
        const SizedBox(height: 14),
        Text(
          e.meaning,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 26, height: 1.3, fontWeight: FontWeight.w800, color: _gold(context)),
        ),
        if (e.definition.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            e.definition,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 15, height: 1.4, color: p.text2),
          ),
        ],
        const SizedBox(height: 14),
        ?sentence,
      ],
    );
  }
}

class _PosChip extends StatelessWidget {
  const _PosChip(this.pos);
  final String pos;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    // A small pill that hugs its label (no alignment: it would fill the card width).
    return Container(
      key: const ValueKey('pos-chip'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: p.border),
      ),
      child: Text(pos, style: TextStyle(fontSize: 13, height: 1.2, color: p.text2)),
    );
  }
}

// ---------------------------------------------------------------- controls

/// The two answers at the screen edges: the running counts, and (review #12) real
/// buttons for "Study again" and "Got it", for screen readers and for anyone who
/// doesn't swipe.
class _EdgeCounters extends StatelessWidget {
  const _EdgeCounters({required this.again, required this.gotIt, required this.onAgain, required this.onGotIt, this.stacked = false});
  final int again, gotIt;
  final VoidCallback onAgain, onGotIt;

  /// One above the other (beside the card on a sideways phone).
  final bool stacked;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget count(int n, Color bg, Color fg, BorderRadius r, String label) => AnimatedContainer(
      key: ValueKey('count-$label'),
      duration: const Duration(milliseconds: 200),
      width: 46,
      height: 32,
      decoration: BoxDecoration(color: bg, borderRadius: r),
      alignment: Alignment.center,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 180),
        transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
        child: Text(
          '$n',
          key: ValueKey(n),
          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: fg),
        ),
      ),
    );
    Widget answer({required String label, required int n, required IconData icon, required VoidCallback onTap, required bool left, required Widget counter}) {
      final text = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!left) ...[Icon(icon, size: 16, color: p.text2), const SizedBox(width: 4)],
          Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.text2)),
          if (left) ...[const SizedBox(width: 4), Icon(icon, size: 16, color: p.text2)],
        ],
      );
      return Semantics(
        container: true,
        button: true,
        label: label,
        value: '$n so far',
        child: InkWell(
          key: ValueKey('answer-$label'),
          onTap: onTap,
          borderRadius: BorderRadius.circular(22),
          child: ExcludeSemantics(
            child: SizedBox(
              height: 44,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: left
                    ? [counter, const SizedBox(width: 8), text, const SizedBox(width: 12)]
                    : [const SizedBox(width: 12), text, const SizedBox(width: 8), counter],
              ),
            ),
          ),
        ),
      );
    }

    final studyAgain = answer(
      label: 'Study again',
      n: again,
      icon: Icons.replay_rounded,
      onTap: onAgain,
      left: true,
      counter: count(again, StColors.muted, StColors.bg, BorderRadius.circular(16), 'Study again'),
    );
    final gotItButton = answer(
      label: 'Got it',
      n: gotIt,
      icon: Icons.check_rounded,
      onTap: onGotIt,
      left: false,
      counter: count(gotIt, StColors.green, StColors.greenInk, BorderRadius.circular(16), 'Got it'),
    );
    if (stacked) {
      return Column(mainAxisSize: MainAxisSize.min, children: [studyAgain, const SizedBox(height: 8), gotItButton]);
    }
    // Inset from the screen edges as whole pills (QA round 4 #14: half-pills cut by
    // the edges read as content running off the screen). When large text makes the
    // two wider than the screen, the row shrinks to fit rather than cut "Got it"
    // (QA round 5 Android L2: 130% text on a 320 dp phone).
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: LayoutBuilder(
        builder: (context, box) => FittedBox(
          fit: BoxFit.scaleDown,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: box.maxWidth),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [studyAgain, const SizedBox(width: 8), gotItButton],
            ),
          ),
        ),
      ),
    );
  }
}

/// Premium: jump to the moment the word was saved from. Free: the upgrade sheet.
class _WatchMomentButton extends ConsumerWidget {
  const _WatchMomentButton({required this.word});
  final SavedWord word;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final premium = ref.watch(entitlementProvider).isPremium;
    return Material(
      color: p.surface,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () {
          if (premium) {
            context.push('/watch/${word.videoId}?t=${word.at}');
          } else {
            showPremium(context, feature: 'Watching the moment in the video');
          }
        },
        // Grows to two lines at large text sizes rather than cut the label (round 4 #11).
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 46),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(premium ? Icons.play_circle_outline_rounded : Icons.lock_outline_rounded, size: 18, color: p.text),
                const SizedBox(width: 8),
                const Flexible(
                  child: Text(
                    'Watch this moment',
                    maxLines: 2,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14, height: 1.25, fontWeight: FontWeight.w600),
                  ),
                ),
                // The plan is called Premium everywhere (review #17).
                if (!premium) const SizedBox(width: 8),
                if (!premium)
                  Semantics(
                    label: 'Premium feature',
                    excludeSemantics: true,
                    child: Container(
                      key: const ValueKey('watch-moment-pro'),
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(color: p.primaryFill, borderRadius: BorderRadius.circular(6)),
                      child: Text(
                        'PREMIUM',
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: p.primaryInk),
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

class _RoundButton extends StatelessWidget {
  const _RoundButton({required this.icon, required this.tooltip, required this.onPressed});
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Material(
      color: p.surface,
      shape: const CircleBorder(),
      child: IconButton(
        onPressed: onPressed,
        icon: Icon(icon, color: onPressed == null ? p.muted : p.text),
        tooltip: tooltip,
        constraints: const BoxConstraints.tightFor(width: 52, height: 52),
      ),
    );
  }
}

// ---------------------------------------------------------------- summary

class _Summary extends ConsumerWidget {
  const _Summary({required this.session, required this.onAgain, this.onUndo});
  final FlashcardSession session;

  /// Starts another round with the words due now.
  final VoidCallback onAgain;

  /// Takes back the last answer (QA round 4 #14: a wrong grade on the last card
  /// could not be undone).
  final VoidCallback? onUndo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final now = ref.read(clockProvider)();
    final streak = ref.watch(streakProvider).at(now).current;
    final dueLeft = ref.watch(dueWordsCountProvider);
    Widget tile(String label, int n, Color color) => Expanded(
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(14)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: TextStyle(fontSize: 12, color: p.muted)),
            const SizedBox(height: 4),
            Text(
              '$n',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: color),
            ),
          ],
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Spacer(),
          Center(
            child: Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(color: p.surface, shape: BoxShape.circle),
              child: Icon(Icons.check_rounded, size: 38, color: p.accent),
            ),
          ),
          const SizedBox(height: 16),
          const Text(
            'Session complete',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, letterSpacing: -0.4),
          ),
          const SizedBox(height: 8),
          Text(
            'You reviewed ${session.total} ${session.total == 1 ? 'word' : 'words'}.'
            '${streak > 0 ? ' $streak day streak, keep it going!' : ''}',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 15, height: 1.5, color: p.muted),
          ),
          const SizedBox(height: 20),
          Row(children: [tile('Got it', session.gotIt, p.accent), const SizedBox(width: 10), tile('Study again', session.studyAgain, p.text)]),
          if (onUndo != null) ...[
            const SizedBox(height: 8),
            Center(
              child: TextButton.icon(
                key: const ValueKey('summary-undo'),
                onPressed: onUndo,
                icon: const Icon(Icons.undo_rounded, size: 18),
                label: const Text('Undo last answer'),
                style: TextButton.styleFrom(foregroundColor: p.text2, minimumSize: const Size(48, 48)),
              ),
            ),
          ],
          const Spacer(),
          if (dueLeft > 0) ...[
            SecondaryButton(label: 'Review $dueLeft more', onPressed: onAgain),
            const SizedBox(height: 10),
          ],
          PrimaryButton(label: 'Done', onPressed: () => _leave(context)),
        ],
      ),
    );
  }
}
