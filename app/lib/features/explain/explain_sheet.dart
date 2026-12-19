import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';
import 'package:uuid/uuid.dart';

import '../../core/config.dart';
import '../../core/entitlements.dart';
import '../../core/events.dart';
import '../../core/providers.dart';
import '../../models/explain_dictation.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../../widgets/sheets.dart';
import '../dictation/dictation_controller.dart' show showFreeCounter;
import '../dictation/limit_sheet.dart';

/// The learner's AI explain uses (refreshed after every explanation, and whenever
/// the signed-in identity changes, so another account never sees these numbers).
final explainQuotaProvider = FutureProvider<ExplainQuota>((ref) async {
  ref.watch(authStateProvider.select((s) => (s.value?.uid, s.value?.kind)));
  final ent = ref.watch(entitlementProvider);
  try {
    final q = await ref.read(repositoryProvider).explainQuota();
    return ent.isPremium ? ExplainQuota(premium: true, freeLimit: q.freeLimit, freeUsed: q.freeUsed) : q;
  } catch (_) {
    return ExplainQuota(premium: ent.isPremium, freeLimit: FreeLimits.aiExplainLifetime, freeUsed: 0);
  }
});

/// Whether AI explain needs the learner to sign in first (guests can't use it; the
/// static preview has no accounts and keeps its counter on the device).
bool explainNeedsSignIn(WidgetRef ref) => !AppConfig.isStatic && !ref.read(authServiceProvider).current.signedIn;

/// Opens AI explain for one subtitle line ([cue], or the line starting at [at]
/// seconds) of a video. [focus] is the word the learner tapped, if any. Guests get
/// the sign-in prompt; a learner without Free uses gets the Premium sheet.
Future<void> showAiExplain(
  BuildContext context,
  WidgetRef ref, {
  required String videoId,
  int? cue,
  double? at,
  required String sentence,
  String translation = '',
  String focus = '',
}) async {
  HapticFeedback.selectionClick();
  if (explainNeedsSignIn(ref)) {
    await showExplainSignIn(context);
    return;
  }
  final failure = await showAppSheet<ExplainFailure>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.6),
    builder: (_) => ExplainSheet(videoId: videoId, cue: cue, at: at, sentence: sentence, translation: translation, focus: focus),
  );
  if (!context.mounted) return;
  switch (failure) {
    case ExplainFailure.limit:
      await showExplainLimit(context, ref);
    case ExplainFailure.signInRequired:
      await showExplainSignIn(context);
    default:
      break;
  }
}

/// "Sign in to use AI explain".
Future<void> showExplainSignIn(BuildContext context) {
  return showAppSheet<void>(
    context: context,
    builder: (ctx) {
      final p = ctx.pal;
      return PointerInterceptor(
        child: Container(
          constraints: BoxConstraints(maxHeight: SheetRoom.limit(ctx, MediaQuery.sizeOf(ctx).height * 0.9)),
          decoration: BoxDecoration(
            color: p.sheet,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: p.border)),
          ),
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(20, 14, 20, 20 + MediaQuery.paddingOf(ctx).bottom),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(16)),
                  child: Icon(Icons.auto_awesome_rounded, color: context.pal.accent),
                ),
                const SizedBox(height: 12),
                const Text('Sign in to use AI explain', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, height: 1.25)),
                const SizedBox(height: 8),
                Text(
                  'Every account gets ${FreeLimits.aiExplainLifetime} free AI explanations, each with 2 follow-up questions. Sign in and everything you’ve done as a guest moves to your account.',
                  style: TextStyle(fontSize: 14, height: 1.5, color: p.muted),
                ),
                const SizedBox(height: 16),
                PrimaryButton(
                  label: 'Sign in',
                  height: 52,
                  onPressed: () {
                    Navigator.of(ctx).pop();
                    context.push('/signin');
                  },
                ),
                Center(
                  child: TextButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    style: TextButton.styleFrom(foregroundColor: p.muted),
                    child: const Text('Not now', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// "You've used your 5 free AI explanations" (LimitAiExplain design).
Future<void> showExplainLimit(BuildContext context, WidgetRef ref) {
  ref.read(eventsProvider).log('limit_shown', props: {'feature': 'ai_explain'});
  const n = FreeLimits.aiExplainLifetime;
  return showAppSheet<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.6),
    builder: (ctx) => FreeLimitSheet(
      icon: Icons.auto_awesome_rounded,
      iconColor: ctx.pal.text,
      title: 'You’ve used your $n free AI explanations',
      body: 'Each one covered a sentence and 2 follow-up questions. Premium explains any sentence, anytime, in your language.',
      used: n,
      limit: n,
      options: [
        LimitOption(
          icon: Icons.workspace_premium_outlined,
          title: 'Try Premium free for 7 days',
          subtitle: 'Then 599.000đ / 12 months or 399.000đ / 6 months',
          primary: true,
          onTap: () {
            Navigator.of(ctx).pop();
            showPremium(context, feature: 'AI explain');
          },
        ),
        LimitOption(
          icon: Icons.language_rounded,
          title: 'Keep using translations',
          subtitle: 'Word and sentence translation still work',
          onTap: () => Navigator.of(ctx).pop(),
        ),
      ],
    ),
  );
}

/// Section labels in the learner's language ("Ý chính", "Mẹo").
const _labels = {'vi': ('Ý chính', 'Mẹo')};

/// The AI explain bottom sheet (AiExplain design): the sentence, its explanation in
/// the learner's language, suggested and typed follow-up questions. Pops with an
/// [ExplainFailure] when another sheet (sign-in, limit) must take over.
class ExplainSheet extends ConsumerStatefulWidget {
  const ExplainSheet({super.key, required this.videoId, this.cue, this.at, required this.sentence, this.translation = '', this.focus = ''});
  final String videoId, sentence, translation, focus;
  final int? cue;
  final double? at;

  /// Below this height the sheet gives the explanation the room: the Free uses
  /// row and the "full app" note scroll with it instead of staying pinned, and a
  /// sheet kept under the player's subtitle line leaves out the quoted sentence,
  /// which is in view right above it (QA round 7 iPad M2: two lines of the
  /// answer were left in landscape).
  static const shortHeight = 480.0;

  @override
  ConsumerState<ExplainSheet> createState() => _ExplainSheetState();
}

class _ExplainSheetState extends ConsumerState<ExplainSheet> {
  // One key per opening: a retry of the same request is never counted twice.
  final _key = const Uuid().v4();
  final _ask = TextEditingController();
  final _scroll = ScrollController();
  ExplainResult? _r;
  ExplainFailure? _error;
  String? _pending; // follow-up question being answered
  String? _pendingKey;
  ExplainFailure? _followError;
  String? _note; // short inline note (static preview, no follow-ups left)
  int? _usedBefore; // Free uses spent before this opening, when known

  @override
  void initState() {
    super.initState();
    _usedBefore = ref.read(explainQuotaProvider).value?.freeUsed;
    _load();
  }

  @override
  void dispose() {
    _ask.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final r = await ref
          .read(repositoryProvider)
          .explain(
            videoId: widget.videoId,
            cue: widget.cue,
            at: widget.at,
            focus: widget.focus,
            lang: ref.read(profileProvider).nativeLang,
            idempotencyKey: _key,
          );
      if (!mounted) return;
      ref.invalidate(explainQuotaProvider);
      ref
          .read(eventsProvider)
          .log('ai_explain', videoId: widget.videoId, positionSec: widget.at, props: {'cue': r.cue, if (widget.focus.isNotEmpty) 'focus': widget.focus});
      setState(() => _r = r);
    } on ExplainException catch (e) {
      if (!mounted) return;
      if (e.failure == ExplainFailure.limit || e.failure == ExplainFailure.signInRequired) {
        Navigator.of(context).pop(e.failure);
        return;
      }
      setState(() => _error = e.failure);
    } catch (_) {
      if (mounted) setState(() => _error = ExplainFailure.network);
    }
  }

  Future<void> _send(String question) async {
    final q = question.trim();
    final r = _r;
    if (q.isEmpty || r == null || _pending != null) return;
    if (!r.followupsSupported) {
      setState(() => _note = 'Follow-up questions work in the full app.');
      return;
    }
    if (r.followupsLeft <= 0) {
      setState(() => _note = 'No follow-up questions left for this sentence.');
      return;
    }
    HapticFeedback.lightImpact();
    FocusScope.of(context).unfocus();
    // Resending the same question after an error reuses its key.
    final key = (_followError != null && _pending == null && _lastQuestion == q) ? _pendingKey! : const Uuid().v4();
    setState(() {
      _pending = q;
      _pendingKey = key;
      _lastQuestion = q;
      _followError = null;
      _note = null;
      _ask.clear();
    });
    _scrollToEnd();
    try {
      final next = await ref.read(repositoryProvider).explainFollowup(r.id, q, key, focus: r.focus);
      if (!mounted) return;
      ref.read(eventsProvider).log('ai_explain_followup', videoId: widget.videoId, props: {'cue': r.cue});
      setState(() {
        _r = next;
        _pending = null;
      });
      _scrollToEnd();
    } on ExplainException catch (e) {
      if (!mounted) return;
      setState(() {
        _pending = null;
        _followError = e.failure;
        if (e.failure == ExplainFailure.followupLimit) {
          _r = ExplainResult(
            id: r.id,
            videoId: r.videoId,
            cue: r.cue,
            sentence: r.sentence,
            translation: r.translation,
            answer: r.answer,
            followups: r.followups,
            followupsLeft: 0,
            quota: r.quota,
            followupsSupported: r.followupsSupported,
            focus: r.focus,
          );
        }
      });
    }
  }

  String? _lastQuestion;

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.animateTo(_scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final mq = MediaQuery.of(context);
    final r = _r;
    final quota = r?.quota ?? ref.watch(explainQuotaProvider).value;
    final free = quota != null && !quota.premium;
    // Sized to its content (a one-line answer is a short sheet, review #16), up to
    // 84% of the screen; longer answers scroll.
    final maxHeight = SheetRoom.limit(context, mq.size.height * 0.84 - mq.viewInsets.bottom * 0.5);
    final short = maxHeight < ExplainSheet.shortHeight;
    final lineInView = short && SheetRoom.maybeOf(context) != null;
    final quotaRow = free && r != null ? _quotaRow(quota) : null;
    final fullAppOnly = r != null && !r.followupsSupported;
    return PointerInterceptor(
      child: Padding(
        padding: EdgeInsets.only(bottom: mq.viewInsets.bottom),
        child: Container(
          key: const ValueKey('explain-sheet'),
          constraints: BoxConstraints(maxHeight: maxHeight),
          decoration: BoxDecoration(
            color: p.sheet,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: p.border)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  margin: const EdgeInsets.only(top: 10),
                  width: 40,
                  height: 5,
                  decoration: BoxDecoration(color: p.handle, borderRadius: BorderRadius.circular(3)),
                ),
              ),
              _header(quota),
              Flexible(
                child: ListView(
                  controller: _scroll,
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                  children: [
                    if (!lineInView) ...[
                      Container(
                        key: const ValueKey('explain-quote'),
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(14)),
                        child: Text(
                          '“${r?.sentence.isNotEmpty == true ? r!.sentence : widget.sentence}”',
                          style: TextStyle(fontSize: 15, height: 1.45, fontWeight: FontWeight.w600, color: p.text),
                        ),
                      ),
                      const SizedBox(height: 14),
                    ],
                    if (r != null) ..._answer(r) else if (_error != null) _errorView(_error!) else const _Thinking(lines: 4),
                    // A short sheet: the rest scrolls after the explanation.
                    if (short && quotaRow != null) Padding(padding: const EdgeInsets.only(top: 4), child: quotaRow),
                    if (short && fullAppOnly) Padding(padding: const EdgeInsets.only(top: 12), child: _fullAppNote()),
                  ],
                ),
              ),
              if (!short && quotaRow != null) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 10), child: quotaRow),
              if (short && fullAppOnly) SizedBox(height: 12 + mq.padding.bottom) else _inputBar(r, short: short),
            ],
          ),
        ),
      ),
    );
  }

  /// "3 of 5 free left …", which opens Premium.
  Widget _quotaRow(ExplainQuota quota) {
    final p = context.pal;
    return Material(
      key: const ValueKey('explain-quota'),
      color: p.surface,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => showPremium(context, feature: 'AI explain'),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Icon(Icons.workspace_premium_outlined, size: 18, color: p.text),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  // How many are left, not only the allowance (QA round 4 #18).
                  '${quota.freeLeft} of ${quota.freeLimit} free left (1 sentence + 2 follow-ups each). Premium: unlimited.',
                  style: TextStyle(fontSize: 13, height: 1.4, color: p.text2),
                ),
              ),
              Icon(Icons.chevron_right_rounded, size: 18, color: p.muted),
            ],
          ),
        ),
      ),
    );
  }

  Widget _fullAppNote() => Text(
    'Follow-up questions work in the full app.',
    key: const ValueKey('explain-full-app'),
    textAlign: TextAlign.center,
    style: TextStyle(fontSize: 13, color: context.pal.muted),
  );

  Widget _header(ExplainQuota? q) {
    final p = context.pal;
    String? badge;
    if (q != null && !q.premium && _r != null && showFreeCounter(q.freeLeft, q.freeLimit)) {
      // "Last free use" only when this opening spent it; re-opening a sentence
      // explained before is free and must not claim otherwise.
      final before = _usedBefore;
      final spentNow = before != null && q.freeUsed > before;
      badge = q.freeLeft > 0
          ? '${q.freeLeft} free use${q.freeLeft == 1 ? '' : 's'} left'
          : spentNow
          ? 'Last free use'
          : 'No free uses left';
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 12, 0),
      child: Row(
        children: [
          Icon(Icons.auto_awesome_rounded, size: 22, color: context.pal.accent),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'AI explain',
              style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: p.text),
            ),
          ),
          if (badge != null)
            GestureDetector(
              onTap: () => showPremium(context, feature: 'AI explain'),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(6)),
                child: Text(
                  badge,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: p.text),
                ),
              ),
            ),
          IconButton(
            onPressed: () => Navigator.of(context).pop(),
            icon: Icon(Icons.close_rounded, color: p.muted),
            tooltip: 'Close',
          ),
        ],
      ),
    );
  }

  List<Widget> _answer(ExplainResult r) {
    final p = context.pal;
    final lang = ref.watch(profileProvider.select((x) => x.nativeLang));
    final (mainLabel, tipLabel) = _labels[lang] ?? ('Main idea', 'Tip');
    final base = TextStyle(fontSize: 15, height: 1.6, color: p.text2);
    final bold = TextStyle(fontWeight: FontWeight.w700, color: p.text);
    final a = r.answer;
    final asked = {for (final f in r.followups) f.question.trim().toLowerCase()};
    final suggestions = (r.followups.isNotEmpty && r.followups.last.suggestions.isNotEmpty ? r.followups.last.suggestions : a.suggestions)
        .where((s) => !asked.contains(s.trim().toLowerCase()))
        .toList();
    final canAsk = r.followupsSupported && r.followupsLeft > 0 && _pending == null;
    return [
      if (a.meaning.isNotEmpty) _para(_rich('**$mainLabel:** ${a.meaning}', base, bold)),
      for (final pt in a.points)
        _para(
          Text.rich(
            TextSpan(
              style: base,
              children: [
                TextSpan(text: pt.term, style: bold),
                const TextSpan(text: ': '),
                ..._spans(pt.explain, bold),
                if (pt.example != null) ...[
                  const TextSpan(text: ' '),
                  TextSpan(
                    text: pt.example!.en,
                    style: TextStyle(color: context.pal.native),
                  ),
                  if (pt.example!.tr.isNotEmpty) TextSpan(text: ' (${pt.example!.tr})'),
                ],
              ],
            ),
          ),
        ),
      if (a.tip.isNotEmpty) _para(_rich('**$tipLabel:** ${a.tip}', base, bold)),
      for (final f in r.followups) ..._followup(f, base, bold),
      if (_pending != null) ...[_question(_pending!), const _Thinking(lines: 2)],
      if (_followError != null)
        _inlineNote(
          _followupErrorText(_followError!),
          retry: _followError == ExplainFailure.unavailable || _followError == ExplainFailure.network ? () => _send(_lastQuestion ?? '') : null,
        ),
      if (_note != null) _inlineNote(_note!),
      if (canAsk && suggestions.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final s in suggestions)
                Semantics(
                  button: true,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: () => _send(s),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: p.border),
                      ),
                      child: Text(s, style: TextStyle(fontSize: 13, color: p.text2)),
                    ),
                  ),
                ),
            ],
          ),
        ),
    ];
  }

  List<Widget> _followup(ExplainFollowup f, TextStyle base, TextStyle bold) => [
    _question(f.question),
    _para(_rich(f.answer, base, bold)),
    for (final x in f.examples)
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text.rich(
          TextSpan(
            style: base,
            children: [
              TextSpan(
                text: x.en,
                style: TextStyle(color: context.pal.native),
              ),
              if (x.tr.isNotEmpty) TextSpan(text: ' (${x.tr})'),
            ],
          ),
        ),
      ),
  ];

  Widget _question(String q) {
    final p = context.pal;
    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        margin: const EdgeInsets.only(top: 4, bottom: 12, left: 40),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(16)),
        child: Text(q, style: TextStyle(fontSize: 14, height: 1.4, color: p.text)),
      ),
    );
  }

  Widget _para(Widget child) => Padding(padding: const EdgeInsets.only(bottom: 12), child: child);

  Widget _inlineNote(String text, {VoidCallback? retry}) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Icon(Icons.info_outline_rounded, size: 16, color: p.muted),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text, style: TextStyle(fontSize: 13, height: 1.4, color: p.muted)),
          ),
          if (retry != null) TextButton(onPressed: retry, child: const Text('Try again')),
        ],
      ),
    );
  }

  Widget _errorView(ExplainFailure f) {
    final p = context.pal;
    final (text, retry) = switch (f) {
      ExplainFailure.fullAppOnly => ('AI explain for this sentence works in the full app.', false),
      ExplainFailure.notFound => ('This sentence can’t be explained right now.', false),
      ExplainFailure.dailyCap => ('You’ve explained a lot of sentences today. Come back tomorrow.', false),
      ExplainFailure.network => ('Couldn’t reach AI explain. Check your connection.', true),
      _ => ('AI explain is busy right now. Try again in a moment.', true),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          text,
          key: const ValueKey('explain-error'),
          style: TextStyle(fontSize: 15, height: 1.5, color: p.text2),
        ),
        if (widget.translation.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(widget.translation, style: TextStyle(fontSize: 15, height: 1.5, color: context.pal.native)),
        ],
        if (retry) ...[
          const SizedBox(height: 14),
          SizedBox(
            width: 160,
            child: SecondaryButton(label: 'Try again', height: 44, onPressed: _load),
          ),
        ],
      ],
    );
  }

  static String _followupErrorText(ExplainFailure f) => switch (f) {
    ExplainFailure.followupLimit => 'No follow-up questions left for this sentence.',
    ExplainFailure.fullAppOnly => 'Follow-up questions work in the full app.',
    ExplainFailure.network => 'Couldn’t send your question. Check your connection.',
    _ => 'AI explain is busy right now. Try again in a moment.',
  };

  Widget _inputBar(ExplainResult? r, {bool short = false}) {
    final p = context.pal;
    final mq = MediaQuery.of(context);
    final bottom = (mq.viewInsets.bottom > 0 || short ? 12 : 30 + mq.padding.bottom * 0.3).toDouble();
    // Nothing to ask about when the sentence couldn't be explained.
    if (r == null && _error != null) return SizedBox(height: bottom);
    if (r != null && !r.followupsSupported) {
      return Container(
        padding: EdgeInsets.fromLTRB(20, 14, 20, bottom),
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: p.border)),
        ),
        child: _fullAppNote(),
      );
    }
    final enabled = r != null && r.followupsLeft > 0 && _pending == null;
    final field = Container(
      padding: EdgeInsets.fromLTRB(16, 12, 16, bottom),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: p.border)),
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              key: const ValueKey('explain-ask'),
              controller: _ask,
              enabled: enabled,
              maxLength: 300,
              textInputAction: TextInputAction.send,
              onSubmitted: _send,
              style: TextStyle(fontSize: 15, color: p.text),
              cursorColor: context.pal.accent,
              decoration: InputDecoration(
                counterText: '',
                hintText: r != null && r.followupsLeft <= 0 ? 'No follow-up questions left' : 'Ask anything about this sentence',
                hintStyle: TextStyle(fontSize: 15, color: p.muted),
                filled: true,
                fillColor: p.surface,
                contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: BorderSide(color: p.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: BorderSide(color: p.border),
                ),
                disabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: BorderSide(color: p.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: BorderSide(color: p.text),
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Semantics(
            button: true,
            label: 'Send',
            child: Material(
              color: enabled ? p.primaryFill : p.raised,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: enabled ? () => _send(_ask.text) : null,
                child: SizedBox(width: 48, height: 48, child: Icon(Icons.send_rounded, size: 20, color: enabled ? p.primaryInk : p.muted)),
              ),
            ),
          ),
        ],
      ),
    );
    // A field that can't be typed in (loading, no follow-ups left) looks disabled.
    return enabled ? field : Opacity(opacity: 0.5, child: field);
  }

  /// Text with **bold** runs.
  Widget _rich(String text, TextStyle base, TextStyle bold) => Text.rich(TextSpan(style: base, children: _spans(text, bold)));

  static List<InlineSpan> _spans(String text, TextStyle bold) {
    final parts = text.split('**');
    return [
      for (var i = 0; i < parts.length; i++)
        if (parts[i].isNotEmpty) TextSpan(text: parts[i], style: i.isOdd && i < parts.length - 1 ? bold : null),
    ];
  }
}

/// Placeholder lines while the model thinks.
class _Thinking extends StatefulWidget {
  const _Thinking({required this.lines});
  final int lines;

  @override
  State<_Thinking> createState() => _ThinkingState();
}

class _ThinkingState extends State<_Thinking> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Semantics(
      label: 'Explaining',
      child: FadeTransition(
        opacity: Tween(begin: 0.45, end: 1.0).animate(_c),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < widget.lines; i++)
              Container(
                margin: const EdgeInsets.only(bottom: 10),
                height: 14,
                width: i == widget.lines - 1 ? 180 : double.infinity,
                decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(7)),
              ),
          ],
        ),
      ),
    );
  }
}
