import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/entitlements.dart';
import '../../theme/colors.dart';
import 'explain_sheet.dart';

/// "AI explain" button (tap-word sheet, sentence views). Free learners see how
/// many free uses are left ("5 FREE"), then the Premium crown once they are used
/// up; Premium learners see neither.
class AiExplainButton extends ConsumerWidget {
  const AiExplainButton({
    super.key,
    required this.videoId,
    required this.sentence,
    this.at,
    this.cue,
    this.focus = '',
    this.translation = '',
    this.compact = false,
  });
  final String videoId, sentence, focus, translation;

  /// Tighter padding and gaps, for a narrow row (a 320 pt phone).
  final bool compact;
  final double? at;
  final int? cue;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final q = ref.watch(explainQuotaProvider).value;
    final premium = q?.premium ?? ref.watch(entitlementProvider).isPremium;
    final left = q == null ? 0 : q.freeLeft;
    // Free learners have a few uses: say how many while any are left (review #16),
    // the Premium crown only once they are used up.
    final counter = q != null && left > 0;
    return SizedBox(
      height: 52,
      child: OutlinedButton(
        key: const ValueKey('ai-explain-button'),
        onPressed: () => showAiExplain(context, ref, videoId: videoId, at: at, cue: cue, sentence: sentence, focus: focus, translation: translation),
        style: OutlinedButton.styleFrom(
          backgroundColor: p.surface,
          foregroundColor: p.text,
          side: BorderSide(color: p.border),
          padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 10),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, fontFamily: 'Inter'),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.auto_awesome_rounded, size: 18),
            SizedBox(width: compact ? 6 : 8),
            const Flexible(child: Text('AI explain', maxLines: 1, overflow: TextOverflow.ellipsis)),
            if (!premium) ...[
              SizedBox(width: compact ? 6 : 8),
              if (counter)
                Semantics(
                  label: '$left free use${left == 1 ? '' : 's'} left',
                  excludeSemantics: true,
                  child: Container(
                    key: const ValueKey('ai-explain-free'),
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(color: context.pal.accent.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(6)),
                    child: Text(
                      '$left FREE',
                      style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, letterSpacing: 0.3, color: context.pal.accent),
                    ),
                  ),
                )
              else if (q != null)
                Semantics(
                  label: 'Premium feature',
                  child: Icon(Icons.workspace_premium_outlined, size: 15, color: p.text),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
