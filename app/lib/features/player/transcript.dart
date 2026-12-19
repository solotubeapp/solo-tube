import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/providers.dart';
import '../../models/models.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import 'subtitle_band.dart' show tokenize;

/// What the transcript needs from the player: the lines, the one playing, and a
/// way to jump to a line ([PlayerSession] in the app).
abstract interface class TranscriptSource implements Listenable {
  List<Cue> get cues;

  /// Index into [cues] of the line playing (-1 before the first).
  int get index;

  Future<void> replaySentence(int i);
}

/// Full bilingual transcript; the current line is highlighted and kept in view.
/// Tap a line to jump there, or a word of it to look the word up.
class TranscriptPanel extends StatefulWidget {
  const TranscriptPanel({super.key, required this.session, required this.prefs, required this.onClose, required this.onWord});
  final TranscriptSource session;
  final PlayerPrefs prefs;
  final VoidCallback onClose;

  /// A word tapped in line [cue] (an index into the session's cues): the word sheet
  /// and AI explain then use that line, not the one playing.
  final void Function(String word, String line, int cue) onWord;

  @override
  State<TranscriptPanel> createState() => _TranscriptPanelState();
}

class _TranscriptPanelState extends State<TranscriptPanel> {
  final _keys = <int, GlobalKey>{};
  final _scroll = ScrollController();
  int _shown = -2;
  bool _userScrolling = false;
  Timer? _resumeFollowing;

  /// How long after the learner's own scroll the transcript waits before following
  /// the playing line again.
  static const followPause = Duration(seconds: 3);

  TranscriptSource get s => widget.session;

  @override
  void initState() {
    super.initState();
    s.addListener(_follow);
    WidgetsBinding.instance.addPostFrameCallback((_) => _follow(jump: true));
  }

  @override
  void dispose() {
    s.removeListener(_follow);
    _resumeFollowing?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _follow({bool jump = false}) {
    if (!mounted || s.index == _shown || _userScrolling) return;
    _shown = s.index;
    setState(() {});
    _bringIntoView(s.index, jump: jump);
  }

  /// Keeps line [i] in view. The list only builds the lines near the viewport, so a
  /// line far away has no render object yet: jump to where it should be (from the
  /// average line height so far), then place it exactly once it has been laid out.
  void _bringIntoView(int i, {required bool jump, int tries = 4}) {
    if (!mounted || i < 0 || i != s.index || !_scroll.hasClients) return;
    final line = _keys[i]?.currentContext?.findRenderObject();
    if (line != null && line.attached) {
      _reveal(line, jump: jump);
      return;
    }
    if (tries == 0) return;
    final pos = _scroll.position;
    final count = s.cues.length;
    if (count == 0) return;
    final perLine = (pos.maxScrollExtent + pos.viewportDimension) / count;
    _scroll.jumpTo((perLine * i - pos.viewportDimension * 0.3).clamp(pos.minScrollExtent, pos.maxScrollExtent));
    WidgetsBinding.instance.addPostFrameCallback((_) => _bringIntoView(i, jump: jump, tries: tries - 1));
  }

  /// Scrolls the transcript (only the transcript: not the player page around it,
  /// which would slide the title and controls under the video) so [line] sits
  /// 30% down the list.
  void _reveal(RenderObject line, {required bool jump}) {
    final viewport = RenderAbstractViewport.maybeOf(line);
    if (viewport == null || !_scroll.hasClients || !line.attached) return;
    final pos = _scroll.position;
    final target = viewport.getOffsetToReveal(line, 0.3).offset.clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if (jump) {
      _scroll.jumpTo(target);
    } else {
      _scroll.animateTo(target, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final cues = s.cues;
    return Container(
      decoration: BoxDecoration(
        color: p.isDark ? p.bg : p.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 12, 6),
            child: Row(
              children: [
                // The title never breaks mid-word; the hint gives way at large text sizes
                // (round 4 #11: "Transcri / pt" at 130% on 360 dp).
                const Text('Transcript', maxLines: 1, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Tap a word or a line',
                    textAlign: TextAlign.end,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, height: 1.25, color: p.muted),
                  ),
                ),
                const SizedBox(width: 12),
                OutlinedButton.icon(
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.expand_less_rounded, size: 16),
                  label: const Text('Hide'),
                  iconAlignment: IconAlignment.end,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: p.text,
                    backgroundColor: p.surface,
                    side: BorderSide(color: p.border),
                    minimumSize: const Size(0, 30),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, fontFamily: 'Inter'),
                    shape: const StadiumBorder(),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: NotificationListener<ScrollNotification>(
              onNotification: (n) {
                // The learner scrolls: stop following the playing line, until 3 s
                // after they let go (it used to follow again at once).
                if (n is UserScrollNotification) {
                  _resumeFollowing?.cancel();
                  if (n.direction != ScrollDirection.idle) {
                    _userScrolling = true;
                  } else {
                    _resumeFollowing = Timer(followPause, () => _userScrolling = false);
                  }
                }
                return false;
              },
              // Lazy: a one-hour video has ~2,000 lines; only those near the viewport
              // are built and laid out (review #5).
              child: ListView.builder(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 48),
                itemCount: cues.length,
                itemBuilder: (context, i) => _line(i, p),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _line(int i, StPalette p) {
    final c = s.cues[i];
    final on = i == s.index;
    final tr = widget.prefs.showNative && c.tr.isNotEmpty;
    // The transcript is for reading: with both subtitle lines off (or no Vietnamese
    // for this line) it shows the English rather than a bare timestamp (QA round 5
    // Android L3).
    final en = widget.prefs.showEn || !tr;
    final key = _keys.putIfAbsent(i, GlobalKey.new); // to find the line when following
    return InkWell(
      key: key,
      borderRadius: BorderRadius.circular(12),
      onTap: () => s.replaySentence(i),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: on ? (p.isDark ? p.raised2 : p.raised) : Colors.transparent, borderRadius: BorderRadius.circular(12)),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 40,
              child: Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  formatDuration(c.start),
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.muted),
                ),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (en)
                    _TappableLine(
                      text: c.en,
                      style: TextStyle(fontSize: 14, height: 1.4, fontWeight: on ? FontWeight.w700 : FontWeight.w500, color: on ? p.text : p.text2),
                      onWord: (word) => widget.onWord(word, c.en, i),
                    ),
                  if (tr) ...[if (en) const SizedBox(height: 2), Text(c.tr, style: TextStyle(fontSize: 13, height: 1.4, color: on ? p.native : p.nativeDim))],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A transcript line whose words can be tapped (the word sheet opens for that
/// word and line); a tap between words falls through to the line (jump there).
class _TappableLine extends StatefulWidget {
  const _TappableLine({required this.text, required this.style, required this.onWord});
  final String text;
  final TextStyle style;
  final ValueChanged<String> onWord;

  @override
  State<_TappableLine> createState() => _TappableLineState();
}

class _TappableLineState extends State<_TappableLine> {
  final _recognizers = <TapGestureRecognizer>[];

  void _clear() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  TapGestureRecognizer _tap(String word) {
    final r = TapGestureRecognizer()..onTap = () => widget.onWord(word);
    _recognizers.add(r);
    return r;
  }

  @override
  Widget build(BuildContext context) {
    _clear();
    return Text.rich(
      TextSpan(
        children: [
          for (final t in tokenize(widget.text)) ...[
            if (t.start > 0) const TextSpan(text: ' '),
            if (t.word.isEmpty)
              TextSpan(text: t.text)
            else ...[
              if (t.text.indexOf(t.word) > 0) TextSpan(text: t.text.substring(0, t.text.indexOf(t.word))),
              TextSpan(text: t.word, recognizer: _tap(t.word), mouseCursor: SystemMouseCursors.click),
              if (t.text.indexOf(t.word) + t.word.length < t.text.length) TextSpan(text: t.text.substring(t.text.indexOf(t.word) + t.word.length)),
            ],
          ],
        ],
      ),
      style: widget.style,
    );
  }
}
