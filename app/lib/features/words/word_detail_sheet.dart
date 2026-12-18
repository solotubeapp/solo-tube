import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/words.dart';
import '../../models/models.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../translate/pronouncer.dart';

/// A saved word: meaning, IPA, the sentence it was saved from and the way back to
/// that moment in the video.
Future<void> showWordDetailSheet(BuildContext context, SavedWord word) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  backgroundColor: Colors.transparent,
  builder: (_) => WordDetailSheet(word: word),
);

class WordDetailSheet extends ConsumerWidget {
  const WordDetailSheet({super.key, required this.word});
  final SavedWord word;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final dark = p.bg == StColors.bg;
    final e = word.entry;
    final lemma = e.lemma.isNotEmpty ? e.lemma : word.word;
    final sub = [if (e.ipaUs.isNotEmpty) e.ipaUs, if (e.pos.isNotEmpty) e.pos].join(' · ');
    final now = ref.watch(minuteClockProvider);
    final mq = MediaQuery.of(context);
    return Container(
      constraints: BoxConstraints(maxHeight: mq.size.height * 0.8),
      decoration: BoxDecoration(
        color: dark ? StColors.sheet : p.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: p.border)),
      ),
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 10, 20, 24 + mq.padding.bottom),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 5,
                decoration: BoxDecoration(color: const Color(0xFF5A5A5A), borderRadius: BorderRadius.circular(3)),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        lemma,
                        style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800, letterSpacing: -0.5),
                      ),
                      if (sub.isNotEmpty) ...[const SizedBox(height: 4), Text(sub, style: TextStyle(fontSize: 15, color: p.muted))],
                    ],
                  ),
                ),
                Material(
                  color: p.raised,
                  shape: const CircleBorder(),
                  child: IconButton(
                    onPressed: () => ref.read(pronouncerProvider).speak(lemma, Voice.us),
                    icon: Icon(Icons.volume_up_outlined, color: p.text),
                    tooltip: 'Play pronunciation',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              decoration: BoxDecoration(color: dark ? StColors.surface : p.raised, borderRadius: BorderRadius.circular(16)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'TIẾNG VIỆT',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: p.muted, letterSpacing: 0.4),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    e.meaning,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      height: 1.35,
                      color: dark ? StColors.gold : const Color(0xFF8A6A00),
                    ),
                  ),
                  if (e.definition.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(e.definition, style: TextStyle(fontSize: 14, height: 1.5, color: p.text2)),
                  ],
                ],
              ),
            ),
            if (word.sentence.isNotEmpty) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: p.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      word.videoId.isEmpty ? 'SAVED FROM' : 'IN THE VIDEO · ${formatDuration(word.at)}',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: p.muted),
                    ),
                    const SizedBox(height: 4),
                    HighlightedSentence(sentence: word.sentence, word: word.word, lemma: lemma),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),
            Text(
              dueLabel(word, now) == 'Mastered' ? 'Mastered: you’ll see it again in a while.' : 'Next review: ${dueLabel(word, now).toLowerCase()}',
              style: TextStyle(fontSize: 13, color: p.muted),
            ),
            if (word.videoId.isNotEmpty) ...[
              const SizedBox(height: 16),
              PrimaryButton(
                label: 'Watch this moment',
                height: 52,
                icon: const Icon(Icons.play_arrow_rounded, size: 22),
                onPressed: () {
                  Navigator.of(context).pop();
                  context.push('/watch/${word.videoId}?t=${word.at}');
                },
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The saved sentence with the saved word (the tapped form, else the lemma) in green.
class HighlightedSentence extends StatelessWidget {
  const HighlightedSentence({super.key, required this.sentence, required this.word, required this.lemma, this.style, this.quoted = false});
  final String sentence, word, lemma;
  final TextStyle? style;
  final bool quoted;

  @override
  Widget build(BuildContext context) {
    final base = style ?? TextStyle(fontSize: 14, height: 1.45, color: context.pal.text);
    final s = quoted ? '“$sentence”' : sentence;
    final lower = s.toLowerCase();
    var target = word.toLowerCase();
    var i = target.isEmpty ? -1 : lower.indexOf(target);
    if (i < 0 && lemma.isNotEmpty) {
      target = lemma.toLowerCase();
      i = lower.indexOf(target);
    }
    if (i < 0) return Text(s, style: base);
    return Text.rich(
      TextSpan(
        style: base,
        children: [
          TextSpan(text: s.substring(0, i)),
          TextSpan(
            text: s.substring(i, i + target.length),
            style: const TextStyle(fontWeight: FontWeight.w700, color: StColors.green),
          ),
          TextSpan(text: s.substring(i + target.length)),
        ],
      ),
    );
  }
}
