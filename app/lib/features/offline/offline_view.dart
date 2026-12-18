import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/connectivity.dart';
import '../../core/words.dart';
import '../../theme/colors.dart';

/// "You're offline" (design Offline): shown in place of a list that has nothing
/// cached. Saved words and flashcards live on the device, so they stay one tap away.
class OfflineView extends ConsumerWidget {
  const OfflineView({super.key, required this.onRetry, this.showReview = true});

  /// Reloads the screen's content once the server answers again.
  final Future<void> Function() onRetry;
  final bool showReview;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final checking = ref.watch(networkStatusProvider.select((s) => s.checking));
    final hasWords = ref.watch(savedWordsProvider).isNotEmpty;
    return LayoutBuilder(
      builder: (context, c) => SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: c.maxHeight),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
            child: Column(
              children: [
                const SizedBox(height: 24),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Column(
                    children: [
                      Container(
                        width: 72,
                        height: 72,
                        decoration: BoxDecoration(color: p.surface, shape: BoxShape.circle),
                        child: Icon(Icons.wifi_off_rounded, color: p.muted, size: 30),
                      ),
                      const SizedBox(height: 16),
                      Semantics(
                        header: true,
                        liveRegion: true,
                        child: const Text('You’re offline', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        hasWords ? 'Check your connection and try again. Your saved words still work offline.' : 'Check your connection and try again.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 14, height: 1.5, color: p.muted),
                      ),
                      const SizedBox(height: 18),
                      SizedBox(
                        height: 46,
                        child: FilledButton(
                          onPressed: checking
                              ? null
                              : () async {
                                  if (await ref.read(networkStatusProvider.notifier).retry()) await onRetry();
                                },
                          style: FilledButton.styleFrom(
                            backgroundColor: p.primaryFill,
                            foregroundColor: p.primaryInk,
                            disabledBackgroundColor: p.raised,
                            padding: const EdgeInsets.symmetric(horizontal: 20),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                            textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, fontFamily: 'Inter'),
                          ),
                          child: checking
                              ? SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2, color: p.muted))
                              : const Text('Try again'),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                if (showReview && hasWords)
                  SizedBox(
                    height: 48,
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: () => context.go('/words'),
                      icon: const Icon(Icons.filter_none_rounded, size: 18),
                      label: const Text('Review saved words'),
                      style: OutlinedButton.styleFrom(
                        backgroundColor: p.surface,
                        foregroundColor: p.text,
                        side: BorderSide(color: p.border),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, fontFamily: 'Inter'),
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

/// A slim banner over content that is still shown while offline ("Showing saved
/// content"), with a retry. Collapses when the connection is back.
class OfflineBanner extends ConsumerWidget {
  const OfflineBanner({super.key, required this.onRetry});
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final s = ref.watch(networkStatusProvider);
    return AnimatedSize(
      duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: s.online
          ? const SizedBox(width: double.infinity)
          : Semantics(
              liveRegion: true,
              child: Container(
                margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
                decoration: BoxDecoration(
                  color: p.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: p.border),
                ),
                child: Row(
                  children: [
                    Icon(Icons.wifi_off_rounded, size: 18, color: p.muted),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text('You’re offline. Showing what’s already loaded.', style: TextStyle(fontSize: 13, color: p.text2)),
                    ),
                    TextButton(
                      onPressed: s.checking
                          ? null
                          : () async {
                              if (await ref.read(networkStatusProvider.notifier).retry()) await onRetry();
                            },
                      style: TextButton.styleFrom(foregroundColor: p.text, minimumSize: const Size(64, 40)),
                      child: s.checking
                          ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: p.muted))
                          : const Text('Retry', style: TextStyle(fontWeight: FontWeight.w700)),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}
