import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/providers.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../translate/pronouncer.dart';

/// Saved words. Wave 1: list + pronunciation + jump back to the moment in the
/// video. Flashcards and review arrive in wave 2.
class WordsScreen extends ConsumerWidget {
  const WordsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final words = ref.watch(savedWordsProvider);
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Words',
                      style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, letterSpacing: -0.5),
                    ),
                  ),
                  if (words.isNotEmpty) Text('${words.length} saved', style: TextStyle(fontSize: 13, color: p.muted)),
                ],
              ),
            ),
            Expanded(
              child: words.isEmpty
                  ? const MessageView(
                      icon: Icons.bookmark_border_rounded,
                      title: 'No saved words yet',
                      body: 'Tap any word in the subtitles, then Save word. Flashcards to review them are coming in the next update.',
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                      itemCount: words.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 10),
                      itemBuilder: (context, i) {
                        final w = words[i];
                        return Dismissible(
                          key: ValueKey(w.entry.lemma),
                          direction: DismissDirection.endToStart,
                          background: Container(
                            alignment: Alignment.centerRight,
                            padding: const EdgeInsets.only(right: 20),
                            decoration: BoxDecoration(
                              color: const Color(0xFF5A1F1F),
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: const Icon(Icons.delete_outline_rounded, color: Colors.white),
                          ),
                          onDismissed: (_) => ref.read(savedWordsProvider.notifier).remove(w.entry.lemma),
                          child: Material(
                            color: p.surface,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16),
                              side: BorderSide(color: p.border),
                            ),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(16),
                              onTap: w.videoId.isEmpty ? null : () => context.push('/watch/${w.videoId}?t=${w.at}'),
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text.rich(
                                            TextSpan(
                                              children: [
                                                TextSpan(
                                                  text: w.entry.lemma,
                                                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                                                ),
                                                TextSpan(
                                                  text: '  ${w.entry.ipaUs}',
                                                  style: TextStyle(fontSize: 13, color: p.muted),
                                                ),
                                              ],
                                            ),
                                          ),
                                          const SizedBox(height: 4),
                                          Text(
                                            w.entry.meaning,
                                            style: TextStyle(
                                              fontSize: 14,
                                              color: p.bg == StColors.bg ? StColors.gold : const Color(0xFF8A6A00),
                                            ),
                                          ),
                                          if (w.sentence.isNotEmpty) ...[
                                            const SizedBox(height: 6),
                                            Text(
                                              w.sentence,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(fontSize: 13, color: p.muted, height: 1.4),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                    IconButton(
                                      onPressed: () => ref.read(pronouncerProvider).speak(w.entry.lemma, Voice.us),
                                      icon: Icon(Icons.volume_up_rounded, color: p.text2),
                                      tooltip: 'Play pronunciation',
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class ClipsScreen extends StatelessWidget {
  const ClipsScreen({super.key});

  @override
  Widget build(BuildContext context) => const Scaffold(
    body: SafeArea(
      child: MessageView(
        icon: Icons.smart_display_outlined,
        title: 'Clips are coming',
        body: 'Short moments cut from the videos you watch, with bilingual subtitles. They arrive in the next update.',
      ),
    ),
  );
}
