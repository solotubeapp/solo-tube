import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/providers.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import 'player_session.dart';

/// Full bilingual transcript; the current line is highlighted and kept in view.
/// Tap a line to jump there.
class TranscriptPanel extends StatefulWidget {
  const TranscriptPanel({
    super.key,
    required this.session,
    required this.prefs,
    required this.onClose,
    required this.onWord,
  });
  final PlayerSession session;
  final PlayerPrefs prefs;
  final VoidCallback onClose;
  final void Function(String word, String line) onWord;

  @override
  State<TranscriptPanel> createState() => _TranscriptPanelState();
}

class _TranscriptPanelState extends State<TranscriptPanel> {
  final _keys = <int, GlobalKey>{};
  int _shown = -2;
  bool _userScrolling = false;

  PlayerSession get s => widget.session;

  @override
  void initState() {
    super.initState();
    s.addListener(_follow);
    WidgetsBinding.instance.addPostFrameCallback((_) => _follow(jump: true));
  }

  @override
  void dispose() {
    s.removeListener(_follow);
    super.dispose();
  }

  void _follow({bool jump = false}) {
    if (!mounted || s.index == _shown || _userScrolling) return;
    _shown = s.index;
    setState(() {});
    final ctx = _keys[s.index]?.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.3,
        duration: jump ? Duration.zero : const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final cues = s.cues;
    return Container(
      decoration: BoxDecoration(
        color: p.bg == StColors.bg ? StColors.bg : p.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 12, 6),
            child: Row(
              children: [
                const Expanded(
                  child: Text('Transcript', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                ),
                Text('Tap a line to jump', style: TextStyle(fontSize: 12, color: p.muted)),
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
                if (n is UserScrollNotification) {
                  _userScrolling = n.direction != ScrollDirection.idle;
                  if (!_userScrolling) Future.delayed(const Duration(seconds: 3), () => _userScrolling = false);
                }
                return false;
              },
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 48),
                child: Column(children: [for (var i = 0; i < cues.length; i++) _line(i, p)]),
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
    final key = _keys.putIfAbsent(i, GlobalKey.new);
    return InkWell(
      key: key,
      borderRadius: BorderRadius.circular(12),
      onTap: () => s.replaySentence(i),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: on ? (p.bg == StColors.bg ? StColors.raised2 : p.raised) : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
        ),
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
                  if (widget.prefs.showEn)
                    Text(
                      c.en,
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.4,
                        fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                        color: on ? p.text : p.text2,
                      ),
                    ),
                  if (widget.prefs.showNative && c.tr.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      c.tr,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.4,
                        color: on
                            ? (p.bg == StColors.bg ? StColors.gold : const Color(0xFF8A6A00))
                            : (p.bg == StColors.bg ? StColors.goldDim : const Color(0xFF8C7A50)),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
