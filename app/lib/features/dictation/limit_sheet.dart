import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';

import '../../theme/colors.dart';

/// One choice on a Free-limit sheet.
class LimitOption {
  const LimitOption({required this.icon, required this.title, required this.subtitle, required this.onTap, this.primary = false, this.iconColor});
  final IconData icon;
  final String title, subtitle;
  final VoidCallback onTap;

  /// The white "Try Premium" card.
  final bool primary;
  final Color? iconColor;
}

/// "You've used your Free ..." bottom sheet (LimitDictation / LimitAiExplain designs):
/// icon, title, body, a full progress bar with "used / limit", and choices.
class FreeLimitSheet extends StatelessWidget {
  const FreeLimitSheet({
    super.key,
    required this.icon,
    required this.title,
    required this.body,
    required this.used,
    required this.limit,
    required this.options,
    this.iconColor,
  });

  final IconData icon;
  final Color? iconColor;
  final String title, body;
  final int used, limit;
  final List<LimitOption> options;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final mq = MediaQuery.of(context);
    return PointerInterceptor(
      child: Container(
        constraints: BoxConstraints(maxHeight: mq.size.height * 0.85),
        decoration: BoxDecoration(
          color: dark ? StColors.sheet : p.bg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border(top: BorderSide(color: p.border)),
        ),
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(20, 10, 20, 34 + mq.padding.bottom),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 5,
                  decoration: BoxDecoration(color: dark ? const Color(0xFF5A5A5A) : p.border, borderRadius: BorderRadius.circular(3)),
                ),
              ),
              const SizedBox(height: 14),
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(16)),
                child: Icon(icon, size: 26, color: iconColor ?? p.muted),
              ),
              const SizedBox(height: 14),
              Text(
                title,
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, height: 1.25, letterSpacing: -0.3, color: p.text),
              ),
              const SizedBox(height: 10),
              Text(body, style: TextStyle(fontSize: 14, height: 1.5, color: p.muted)),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: LinearProgressIndicator(
                        value: limit == 0 ? 1 : (used / limit).clamp(0.0, 1.0),
                        minHeight: 6,
                        backgroundColor: p.raised,
                        color: p.text,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    '${used.clamp(0, limit)} / $limit',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: p.text),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              for (final o in options) ...[_OptionCard(o), const SizedBox(height: 8)],
            ],
          ),
        ),
      ),
    );
  }
}

class _OptionCard extends StatelessWidget {
  const _OptionCard(this.o);
  final LimitOption o;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bg = o.primary ? p.primaryFill : (dark ? StColors.raised : p.surface);
    final fg = o.primary ? p.primaryInk : p.text;
    final sub = o.primary ? (dark ? const Color(0xFF4A4A4A) : const Color(0xFFD0D0D0)) : p.muted;
    final iconBg = o.primary ? (dark ? const Color(0xFFE6E6E6) : const Color(0xFF424242)) : (dark ? StColors.surface : p.raised);
    return Semantics(
      button: true,
      child: Material(
        color: bg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: dark || o.primary ? BorderSide.none : BorderSide(color: p.border),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () {
            HapticFeedback.lightImpact();
            o.onTap();
          },
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(color: iconBg, borderRadius: BorderRadius.circular(12)),
                  child: Icon(o.icon, size: 20, color: o.iconColor ?? (o.primary ? fg : p.muted)),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        o.title,
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: fg),
                      ),
                      const SizedBox(height: 2),
                      Text(o.subtitle, style: TextStyle(fontSize: 12, height: 1.4, color: sub)),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, size: 20, color: sub),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
