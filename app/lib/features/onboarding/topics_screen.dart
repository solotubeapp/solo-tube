import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/onboarding_gate.dart';
import '../../core/platform/back_trap.dart';
import '../../core/platform/browser_history.dart';
import '../../core/providers.dart';
import '../../l10n/onboarding_strings.dart';
import '../../models/models.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../../widgets/nav.dart';
import '../../widgets/sheets.dart';

const topicIcons = <int, IconData>{
  1: Icons.work_outline_rounded,
  2: Icons.memory_rounded,
  3: Icons.science_outlined,
  4: Icons.wb_sunny_outlined,
  5: Icons.flight_takeoff_rounded,
  6: Icons.restaurant_rounded,
  8: Icons.movie_outlined,
  9: Icons.account_balance_outlined,
  10: Icons.celebration_outlined,
};

/// Topic picker, used in onboarding and in Settings (editing: true).
class TopicsScreen extends ConsumerStatefulWidget {
  const TopicsScreen({super.key, this.editing = false, this.history});
  final bool editing;

  /// The browser's history (tests pass a fake; null: the platform's).
  final BrowserHistory? history;

  @override
  ConsumerState<TopicsScreen> createState() => _TopicsScreenState();
}

class _TopicsScreenState extends ConsumerState<TopicsScreen> {
  late final Set<int> _saved = {...ref.read(profileProvider).topics};
  late final Set<int> _picked = {..._saved};
  bool _busy = false;
  bool _leaving = false;

  /// Settings: picks that can be saved (3 or more) and differ from the saved
  /// ones. Back asks before dropping them (QA round 7 Android M2: the picks were
  /// lost on Back, and with them the learner's way out of an empty topic list).
  bool get _unsaved => widget.editing && !_leaving && _picked.length >= Topic.minPicked && !setEquals(_picked, _saved);

  /// Web: the browser's Back asks too (go_router doesn't consult PopScope for it).
  late final BackTrap _backTrap = BackTrap(widget.history);

  void _syncBackTrap() {
    if (_unsaved && !_backTrap.armed) {
      _backTrap.arm(() => unawaited(_leave()));
    } else if (!_unsaved && _backTrap.armed) {
      _backTrap.release();
    }
  }

  @override
  void dispose() {
    _backTrap.dispose();
    super.dispose();
  }

  void _close() {
    setState(() => _leaving = true);
    _backTrap.release(); // its extra entry goes first, then the page
    popOrGo(context, '/profile', history: widget.history);
  }

  /// Back or the back button: offers to save picks that would be lost.
  Future<void> _leave() async {
    if (_unsaved) {
      final save = await showAppSheet<bool>(
        context: context,
        builder: (_) => ConfirmSheet(
          title: 'Save your topics?',
          body: 'You picked ${_picked.length} topics. Save them so For You matches what you like.',
          confirmLabel: 'Save',
          cancelLabel: 'Discard',
          confirmKey: const ValueKey('topics-save-on-leave'),
        ),
      );
      if (!mounted) return;
      if (save == null) {
        _syncBackTrap(); // a browser Back used up the trap: the next one asks again
        return;
      }
      if (save) return _continue();
    }
    _close();
  }

  Future<void> _continue() async {
    setState(() => _busy = true);
    final n = ref.read(profileProvider.notifier);
    await n.setTopics(_picked.toList()..sort());
    if (widget.editing) {
      await n.syncToServer();
      if (mounted) _close();
      return;
    }
    await n.completeOnboarding();
    // Home, or the link that was opened before onboarding.
    if (mounted) context.go(ref.read(onboardingGateProvider).takePending());
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final ready = _picked.length >= Topic.minPicked;
    return PopScope<Object?>(
      canPop: !_unsaved,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_leave());
      },
      child: _page(context, p, ready),
    );
  }

  Widget _page(BuildContext context, StPalette p, bool ready) {
    // Onboarding speaks the learner's language; Settings is the app's English.
    final s = widget.editing ? const EnOnboardingStrings() : ref.watch(onboardingStringsProvider);
    final names = {for (final t in Topic.all) t.id: (s.topicName(t), s.topicTileName(t))};
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.editing)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Transform.translate(
                    offset: const Offset(-10, 0),
                    child: IconButton(
                      onPressed: _leave,
                      icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
                      tooltip: 'Back',
                    ),
                  ),
                )
              else
                StepHeader(step: 2, total: 2, label: s.stepOf(2, 2), backTooltip: s.back),
              Expanded(
                child: CustomScrollView(
                  slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.only(top: 24, bottom: 20),
                      sliver: SliverToBoxAdapter(child: ScreenTitle(s.topicsTitle, subtitle: s.topicsSubtitle)),
                    ),
                    // Two columns while a topic name fits a tile at the text size in
                    // use; one with large text on a narrow phone, so names wrap
                    // between words and are never cut (QA round 6 Android N4).
                    SliverLayoutBuilder(
                      builder: (context, c) {
                        final layout = TopicGridLayout.of(c.crossAxisExtent, MediaQuery.textScalerOf(context), names: names.values.map((n) => n.$2));
                        return SliverGrid(
                          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: layout.columns,
                            mainAxisSpacing: 10,
                            crossAxisSpacing: 10,
                            mainAxisExtent: layout.tileHeight,
                          ),
                          delegate: SliverChildListDelegate([for (final t in Topic.all) _topicTile(t, names[t.id]!, p)]),
                        );
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Text(
                widget.editing ? '${_picked.length} selected' : s.topicsCount(_picked.length),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: p.muted),
              ),
              const SizedBox(height: 10),
              PrimaryButton(
                label: ready ? (widget.editing ? 'Save' : s.continueLabel) : s.pickAtLeast(Topic.minPicked),
                onPressed: ready ? _continue : null,
                loading: _busy,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _topicTile(Topic t, (String, String) name, StPalette p) {
    final on = _picked.contains(t.id);
    return ChoiceSemantics(
      selected: on,
      multiple: true,
      child: Material(
        color: on ? p.raised : p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: on ? p.text : p.border, width: 1.5),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () {
            HapticFeedback.selectionClick();
            setState(() => on ? _picked.remove(t.id) : _picked.add(t.id));
            _syncBackTrap();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Icon(topicIcons[t.id], size: 22, color: on ? p.accent : p.muted),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(name.$2, semanticsLabel: name.$2 == name.$1 ? null : name.$1, style: TopicGridLayout.nameStyle),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// How the topic tiles are laid out in a [width] wide list at a text size.
@immutable
class TopicGridLayout {
  const TopicGridLayout(this.columns, this.tileHeight);

  final int columns;
  final double tileHeight;

  /// A topic name in its tile.
  static const nameStyle = TextStyle(fontSize: 14, fontWeight: FontWeight.w600, height: 1.25, fontFamily: 'Inter');

  /// Below this width per unit of text scale, a tile of a two-column grid can't
  /// hold the longest English names ("Business & Startup") in two lines.
  static const twoColumnsFrom = 260.0;

  /// Room in a tile beside its name: the padding, the icon and the gap after it.
  static const _besideName = 12 + 22 + 10 + 12.0;

  /// The layout for a [width] wide list at a text size. With the [names] shown
  /// (the learner's language: Vietnamese names run longer), two columns only while
  /// every one fits a tile in two lines without a word broken in two.
  static TopicGridLayout of(double width, TextScaler scaler, {Iterable<String>? names}) {
    final scale = scaler.scale(14) / 14;
    var columns = width / scale >= twoColumnsFrom ? 2 : 1;
    if (columns == 2 && names != null && !names.every((n) => fits(n, (width - 10) / 2 - _besideName, scaler))) columns = 1;
    // Two lines of the name (14 px, line height 1.25) and the padding, at least the
    // designed 56 px (a 48 px touch target with room around the icon).
    final height = math.max(56.0, scaler.scale(14) * 1.25 * 2 + 18);
    return TopicGridLayout(columns, height);
  }

  /// Whether [name] fits [width] in two lines with no word split.
  static bool fits(String name, double width, TextScaler scaler) {
    TextPainter painter(String text, double max) =>
        TextPainter(text: TextSpan(text: text, style: nameStyle), textDirection: TextDirection.ltr, textScaler: scaler)..layout(maxWidth: max);
    final whole = painter(name, width);
    final lines = whole.computeLineMetrics().length;
    whole.dispose();
    if (lines > 2) return false;
    for (final word in name.split(' ')) {
      final w = painter(word, double.infinity);
      final wide = w.width > width;
      w.dispose();
      if (wide) return false;
    }
    return true;
  }
}
