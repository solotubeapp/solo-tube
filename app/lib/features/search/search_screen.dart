import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/discover_models.dart';
import '../../models/models.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../../widgets/tap_target.dart';
import '../channels/channel_widgets.dart';
import 'search_controller.dart';
import '../../widgets/nav.dart';

/// Search (design: Search, SearchEmpty). Typeahead while typing, results with filters,
/// recent searches and topics to browse.
class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key, this.initialQuery = ''});
  final String initialQuery;

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  late final _text = TextEditingController(text: widget.initialQuery);
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(() => setState(() {}));
    if (widget.initialQuery.isNotEmpty) {
      Future.microtask(() => ref.read(searchControllerProvider.notifier).submit(widget.initialQuery));
    }
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  SearchQueryController get _ctrl => ref.read(searchControllerProvider.notifier);

  void _setText(String v) {
    _text.value = TextEditingValue(
      text: v,
      selection: TextSelection.collapsed(offset: v.length),
    );
  }

  Future<void> _submit(String q) async {
    _setText(q);
    _focus.unfocus();
    _showInAddress(q);
    await _ctrl.submit(q);
  }

  /// Keeps the query in the address (/search?q=...), so a reload or a copied link
  /// shows the same results (QA round 4 #11). Replaces the current history entry:
  /// each search is not a page of its own for Back.
  void _showInAddress(String q) {
    final t = q.trim();
    final location = t.isEmpty ? '/search' : Uri(path: '/search', queryParameters: {'q': t}).toString();
    final router = GoRouter.maybeOf(context);
    if (router == null || router.state.uri.toString() == location) return;
    Router.neglect(context, () => router.replace(location));
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(searchControllerProvider);
    final typing = _focus.hasFocus && s.input.trim().isNotEmpty && s.input != s.query;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _SearchHeader(
              controller: _text,
              focus: _focus,
              autofocus: widget.initialQuery.isEmpty,
              onChanged: (v) {
                setState(() {});
                _ctrl.onInput(v);
              },
              onSubmitted: _submit,
              onClear: () {
                _setText('');
                _showInAddress('');
                _ctrl.clear();
                _focus.requestFocus();
                setState(() {});
              },
            ),
            Expanded(
              child: typing ? _Suggestions(input: s.input, suggestions: s.suggestions, onSearch: _submit) : _Body(state: s, onSearch: _submit),
            ),
          ],
        ),
      ),
    );
  }
}

class _SearchHeader extends StatelessWidget {
  const _SearchHeader({
    required this.controller,
    required this.focus,
    required this.autofocus,
    required this.onChanged,
    required this.onSubmitted,
    required this.onClear,
  });
  final TextEditingController controller;
  final FocusNode focus;
  final bool autofocus;
  final ValueChanged<String> onChanged, onSubmitted;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 10, 16, 0),
      child: Row(
        children: [
          IconButton(onPressed: () => popOrGo(context, '/home'), icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20), tooltip: 'Back'),
          Expanded(
            child: Container(
              height: 44,
              padding: const EdgeInsets.only(left: 14, right: 4),
              decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(22)),
              child: Row(
                children: [
                  Icon(Icons.search_rounded, size: 20, color: p.muted),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: controller,
                      focusNode: focus,
                      autofocus: autofocus,
                      textInputAction: TextInputAction.search,
                      maxLength: 120,
                      style: TextStyle(fontSize: 16, color: p.text),
                      decoration: InputDecoration(
                        isCollapsed: true,
                        // The field takes the pill's whole height: a touch anywhere
                        // on it focuses the field (QA round 5: 24 px tall).
                        contentPadding: const EdgeInsets.symmetric(vertical: 12),
                        border: InputBorder.none,
                        counterText: '',
                        hintText: 'Search videos, channels or words',
                        hintStyle: TextStyle(color: p.muted, fontSize: 16),
                      ),
                      onChanged: onChanged,
                      onSubmitted: onSubmitted,
                    ),
                  ),
                  if (controller.text.isNotEmpty)
                    IconButton(
                      onPressed: onClear,
                      icon: Icon(Icons.close_rounded, size: 18, color: p.muted),
                      tooltip: 'Clear',
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Suggestions extends ConsumerWidget {
  const _Suggestions({required this.input, required this.suggestions, required this.onSearch});
  final String input;
  final List<SearchSuggestion> suggestions;
  final ValueChanged<String> onSearch;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    Widget row(IconData icon, String text, VoidCallback onTap, {bool bold = false}) => InkWell(
      onTap: onTap,
      child: SizedBox(
        height: 48,
        child: Row(
          children: [
            const SizedBox(width: 20),
            Icon(icon, size: 20, color: p.muted),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 15, fontWeight: bold ? FontWeight.w600 : FontWeight.w400, color: p.text2),
              ),
            ),
            const SizedBox(width: 16),
          ],
        ),
      ),
    );
    return ListView(
      padding: const EdgeInsets.only(top: 8),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        row(Icons.search_rounded, 'Search for “${input.trim()}”', () => onSearch(input.trim()), bold: true),
        for (final s in suggestions)
          row(s.isChannel ? Icons.account_circle_outlined : Icons.smart_display_outlined, s.text, () {
            ref.read(searchControllerProvider.notifier).submit(s.text);
            context.push(s.isChannel ? '/channel/${s.id}' : '/watch/${s.id}');
          }),
      ],
    );
  }
}

class _Body extends ConsumerWidget {
  const _Body({required this.state, required this.onSearch});
  final SearchState state;
  final ValueChanged<String> onSearch;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = state;
    final ctrl = ref.read(searchControllerProvider.notifier);
    final r = s.result;
    final showFilters = s.query.isNotEmpty || s.topic != null;
    if (r != null && r.isEmpty) {
      return Column(
        children: [
          if (showFilters) _Filters(state: s),
          Expanded(
            child: _NoResults(channels: s.filter == SearchFilter.channels, onSuggest: () => showSuggestChannelSheet(context, ref)),
          ),
        ],
      );
    }
    if (s.error != null && r == null) {
      return MessageView(
        icon: Icons.wifi_off_rounded,
        title: "Can't search right now",
        body: 'Check your connection and try again.',
        action: 'Try again',
        onAction: () => ctrl.submit(s.query),
      );
    }
    final p = context.pal;
    final recent = [
      for (final q in s.recent)
        if (q.toLowerCase() != s.query.toLowerCase()) q,
    ];
    final children = <Widget>[
      if (showFilters) _Filters(state: s),
      if (s.loading)
        const Padding(
          padding: EdgeInsets.all(40),
          child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
        ),
      if (r != null) ...[
        if (r.matchedAnyWord)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
            child: Text('No video has every word. Showing close matches.', style: TextStyle(fontSize: 13, color: p.muted)),
          ),
        for (final c in r.channels)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: ChannelResultCard(
              channel: c,
              onFollowChanged: (v) => ctrl.patchChannel(c.id, following: v),
            ),
          ),
        for (final v in r.videos)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                VideoRow(video: v),
                if (r.spokenMatches.contains(v.id)) _SpokenHint(query: s.query),
              ],
            ),
          ),
        if (s.loadingMore)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          ),
      ],
      // Before a search: recent searches and topics. Results stand alone (review #19).
      if (!s.loading && r == null) ...[if (recent.isNotEmpty) _Recent(recent: recent, onSearch: onSearch), _Topics(selected: s.topic)],
      const SizedBox(height: 32),
    ];
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n.metrics.extentAfter < 600) ctrl.loadMore();
        return false;
      },
      child: ListView(keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag, children: children),
    );
  }
}

class _Filters extends ConsumerWidget {
  const _Filters({required this.state});
  final SearchState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ctrl = ref.read(searchControllerProvider.notifier);
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        // The chips sit on the bottom edge (14 px below the top); their touch
        // targets take the whole row (QA round 5: 34-36 px tall).
        padding: const EdgeInsets.symmetric(horizontal: 16),
        children: [
          for (final f in SearchFilter.values)
            if (f != SearchFilter.channels || state.query.isNotEmpty) ...[
              _Chip(label: f.label, selected: state.filter == f, onTap: () => ctrl.setFilter(f)),
              const SizedBox(width: 8),
            ],
          if (state.topic != null) _Chip(label: Topic.nameOf(state.topic!), selected: true, onTap: ctrl.clearTopic, trailing: Icons.close_rounded),
        ],
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.selected, required this.onTap, this.trailing});
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? trailing;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    void tap() {
      HapticFeedback.selectionClick();
      onTap();
    }

    return ChoiceSemantics(
      selected: selected,
      child: TapTarget(
        onTap: tap,
        width: false,
        alignment: Alignment.bottomCenter,
        child: SizedBox(
          height: 34,
          child: Material(
            color: selected ? p.text : p.surface,
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: tap,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      style: TextStyle(fontSize: 13, fontWeight: selected ? FontWeight.w700 : FontWeight.w600, color: selected ? p.bg : p.text),
                    ),
                    if (trailing != null) ...[const SizedBox(width: 4), Icon(trailing, size: 14, color: selected ? p.bg : p.text)],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Recent extends ConsumerWidget {
  const _Recent({required this.recent, required this.onSearch});
  final List<String> recent;
  final ValueChanged<String> onSearch;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final ctrl = ref.read(searchControllerProvider.notifier);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 4, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Recent searches',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.muted),
                ),
              ),
              TextButton(
                onPressed: ctrl.clearRecent,
                child: Text('Clear all', style: TextStyle(fontSize: 13, color: p.muted)),
              ),
            ],
          ),
          for (final q in recent)
            InkWell(
              onTap: () => onSearch(q),
              child: SizedBox(
                height: 44,
                child: Row(
                  children: [
                    Icon(Icons.history_rounded, size: 20, color: context.pal.faint),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Text(
                        q,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 15, color: p.text2),
                      ),
                    ),
                    IconButton(
                      onPressed: () => ctrl.removeRecent(q),
                      icon: Icon(Icons.close_rounded, size: 18, color: p.muted),
                      tooltip: 'Remove $q',
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Topics extends ConsumerWidget {
  const _Topics({required this.selected});
  final int? selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Browse topics',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.muted),
          ),
          // The chips' touch targets reach 6 px above and below them (QA round 5:
          // 36 px tall), so the rows need no gap of their own.
          const SizedBox(height: 4),
          Wrap(spacing: 8, children: [for (final t in Topic.all) _topic(context, ref, t, on: t.id == selected)]),
        ],
      ),
    );
  }
}

Widget _topic(BuildContext context, WidgetRef ref, Topic t, {required bool on}) {
  final p = context.pal;
  void browse() {
    HapticFeedback.selectionClick();
    FocusScope.of(context).unfocus();
    ref.read(searchControllerProvider.notifier).browseTopic(t.id);
  }

  return TapTarget(
    onTap: browse,
    label: t.name,
    selected: on,
    width: false,
    child: Material(
      color: on ? p.text : p.surface,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: browse,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Text(
            t.name,
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: on ? p.bg : p.text),
          ),
        ),
      ),
    ),
  );
}

/// The search field on Home (design: Home); opens the search screen.
class HomeSearchBar extends StatelessWidget {
  const HomeSearchBar({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Semantics(
        button: true,
        label: 'Search videos, channels or words',
        excludeSemantics: true,
        child: Material(
          color: p.surface,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => context.push('/search'),
            // Full size to touch (QA round 7 Android L4: 42 tall).
            child: SizedBox(
              key: const ValueKey('home-search'),
              height: math.max(42, minTapTarget(context)),
              child: Row(
                children: [
                  const SizedBox(width: 14),
                  Icon(Icons.search_rounded, size: 20, color: p.muted),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Search videos, channels or words',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 14, color: p.muted),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Under a video found only through its subtitles: why it is in the results.
class _SpokenHint extends StatelessWidget {
  const _SpokenHint({required this.query});
  final String query;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    // Under the title beside a full-size thumbnail; on small phones under the whole
    // row. Either way it may take two lines, so the match is not cut to "Said in the
    // vide…" (QA round 5, iPhone L4).
    return LayoutBuilder(
      builder: (context, box) {
        final thumb = videoRowThumbWidth(box.maxWidth);
        return Padding(
          padding: EdgeInsets.only(left: thumb < 150 ? 0 : thumb + 12, top: 4),
          child: _line(p),
        );
      },
    );
  }

  Widget _line(StPalette p) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(Icons.closed_caption_outlined, size: 14, color: p.muted),
      const SizedBox(width: 4),
      Expanded(
        child: Text(
          'Said in the video: “${query.trim()}”',
          maxLines: 2, // a second line rather than "Said in the vide…"
          style: TextStyle(fontSize: 12, height: 1.3, color: p.muted),
          overflow: TextOverflow.ellipsis,
        ),
      ),
    ],
  );
}

/// Empty results (design: SearchEmpty): the action button sizes to its label.
class _NoResults extends StatelessWidget {
  const _NoResults({required this.onSuggest, this.channels = false});
  final VoidCallback onSuggest;

  /// The Channels filter is on: the message talks about channels.
  final bool channels;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(color: p.surface, shape: BoxShape.circle),
              child: Icon(Icons.search_rounded, color: p.muted, size: 32),
            ),
            const SizedBox(height: 16),
            Text(
              channels ? 'No channels found' : 'No videos found',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 8),
            Text(
              channels
                  ? 'Try a different name, or check the spelling. You can also suggest a channel for us to add.'
                  : 'Try a different word, or check the spelling. You can also suggest a channel for us to add.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, height: 1.5, color: p.muted),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: onSuggest,
              style: FilledButton.styleFrom(
                backgroundColor: p.primaryFill,
                foregroundColor: p.primaryInk,
                minimumSize: const Size(0, 46),
                padding: const EdgeInsets.symmetric(horizontal: 20),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, fontFamily: 'Inter'),
              ),
              child: const Text('Suggest a channel'),
            ),
          ],
        ),
      ),
    );
  }
}
