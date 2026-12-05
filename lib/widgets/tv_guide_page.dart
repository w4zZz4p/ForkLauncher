/*
 * ForkLauncher
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flauncher/flauncher_channel.dart';
import 'package:flauncher/l10n/app_localizations.dart';
import 'package:flauncher/providers/tv_guide_service.dart';
import 'package:flauncher/widgets/settings/settings_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

/// Full-screen TV guide: channels with what's on now on the left, the chosen channel's schedule on the
/// right, and the focused programme's description below it.
class TvGuidePage extends StatefulWidget {
  const TvGuidePage({super.key});

  @override
  State<TvGuidePage> createState() => _TvGuidePageState();
}

class _TvGuidePageState extends State<TvGuidePage> with WidgetsBindingObserver {
  final FLauncherChannel _channel = FLauncherChannel();
  late Timer _clock;
  DateTime _now = DateTime.now();
  int _channelIndex = 0;
  GuideProgramme? _focusedProgramme;
  final FocusNode _firstProgrammeFocus = FocusNode(debugLabel: 'firstProgramme');
  final List<FocusNode> _channelFocus = [];

  FocusNode _channelNode(int i) {
    while (_channelFocus.length <= i) {
      _channelFocus.add(FocusNode(debugLabel: 'channel${_channelFocus.length}'));
    }
    return _channelFocus[i];
  }

  /// Left from the schedule goes back to the channel it belongs to, not the one beside the focused row.
  KeyEventResult _onScheduleKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.arrowLeft && _channelFocus.isNotEmpty) {
      _channelNode(_channelIndex).requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void initState() {
    super.initState();
    // Progress bars and "now" move on; a minute is fine-grained enough.
    _clock = Timer.periodic(const Duration(seconds: 30), (_) => setState(() => _now = DateTime.now()));
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final guide = context.read<TvGuideService>();
      guide.refreshIfStale();
      _loadTvChannels(askPermission: true);
      // Opened while the launcher is still starting, the home screen behind takes focus once its apps load.
      for (final ms in const [300, 1000, 2500]) {
        Future.delayed(Duration(milliseconds: ms), _ensureFocus);
      }
    });
  }

  /// Switching channels needs the TV's channel list, which READ_TV_LISTINGS unlocks; Android asks once.
  Future<void> _loadTvChannels({required bool askPermission}) async {
    final guide = context.read<TvGuideService>();
    await guide.loadTvChannels();
    if (askPermission && mounted && !guide.canTune && !await _channel.checkWatchNextPermission()) {
      await _channel.requestWatchNextPermission();
    }
  }

  DateTime _resumedAt = DateTime.fromMillisecondsSinceEpoch(0);

  // Back from Android's permission dialog.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      _resumedAt = DateTime.now();
      _loadTvChannels(askPermission: false);
      // A system dialog (the permission prompt) takes focus away; give it back so the remote works.
      // Flutter settles focus a moment after resuming, so wait for that first.
      Future.delayed(const Duration(milliseconds: 400), _ensureFocus);
    }
  }

  /// Channels the TV has come first, in its numbering, so the guide reads like the TV's own channel list.
  List<GuideChannel> _inTvOrder(TvGuideService guide) {
    int number(GuideChannel c) => int.tryParse(guide.tvChannelFor(c.name)?.number ?? '') ?? 1 << 30;
    final sorted = [...guide.channels];
    mergeSort(sorted, compare: (a, b) => number(a).compareTo(number(b)));
    return sorted;
  }

  Future<void> _tune(GuideChannel channel) async {
    final tv = context.read<TvGuideService>().tvChannelFor(channel.name);
    // The OK that closed the permission dialog reaches the guide as well; it shouldn't switch channels.
    if (tv == null || DateTime.now().difference(_resumedAt) < const Duration(seconds: 1)) return;
    if (await _channel.tuneToChannel(tv.id) && mounted) {
      // Done with the guide; Home should then show the home screen, not the guide again.
      Navigator.of(context).maybePop();
    }
  }

  /// Puts focus back on the chosen channel when something outside the guide holds it.
  void _ensureFocus() {
    if (mounted && _channelFocus.isNotEmpty && !_pageFocus.hasFocus) {
      _channelNode(_channelIndex).requestFocus();
    }
  }

  final FocusScopeNode _pageFocus = FocusScopeNode(debugLabel: 'tvGuide');

  @override
  void dispose() {
    _pageFocus.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _clock.cancel();
    _firstProgrammeFocus.dispose();
    for (final node in _channelFocus) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final localizations = AppLocalizations.of(context)!;
    final guide = context.watch<TvGuideService>();
    final channels = _inTvOrder(guide);
    final channel = channels.isEmpty ? null : channels[_channelIndex.clamp(0, channels.length - 1)];
    final theme = Theme.of(context);

    Widget body;
    if (channels.isEmpty) {
      body = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (guide.loading) const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(
              guide.failed ? localizations.tvGuideUnavailable : localizations.tvGuideLoading,
              style: theme.textTheme.bodyLarge,
            ),
          ],
        ),
      );
    } else {
      body = Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 330,
            child: FocusTraversalGroup(
              child: ListView(
                cacheExtent: 4000,
                padding: const EdgeInsets.symmetric(vertical: 8),
                children: [
                  for (var i = 0; i < channels.length; i++)
                    _ChannelRow(
                      focusNode: _channelNode(i),
                      channel: channels[i],
                      number: guide.tvChannelFor(channels[i].name)?.number,
                      now: _now,
                      autofocus: i == 0,
                      selected: i == _channelIndex,
                      onFocused: () => setState(() {
                        _channelIndex = i;
                        _focusedProgramme = null;
                      }),
                      // OK switches to the channel when the TV has it; otherwise it moves to the schedule.
                      onPressed: () => guide.tvChannelFor(channels[i].name) != null
                          ? _tune(channels[i])
                          : _firstProgrammeFocus.requestFocus(),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: _onScheduleKey,
                    child: FocusTraversalGroup(
                      child: _Schedule(
                        key: ValueKey(channel!.name),
                        channel: channel,
                        now: _now,
                        firstFocus: _firstProgrammeFocus,
                        onFocused: (p) => setState(() => _focusedProgramme = p),
                        onPressed: () => _tune(channel),
                        noData: localizations.tvGuideNoData,
                      ),
                    ),
                  ),
                ),
                _Description(programme: _focusedProgramme ?? channel.currentAt(_now), now: _now),
              ],
            ),
          ),
        ],
      );
    }

    return FocusScope(
      node: _pageFocus,
      child: Scaffold(
        backgroundColor: SettingsStyle.panelBottom,
        body: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [SettingsStyle.panelTop, SettingsStyle.panelBottom],
            ),
          ),
          padding: const EdgeInsets.fromLTRB(32, 20, 32, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.live_tv, size: 26),
                  const SizedBox(width: 12),
                  Text(localizations.tvGuide, style: theme.textTheme.headlineSmall),
                  const SizedBox(width: 16),
                  if (guide.loading && channels.isNotEmpty)
                    const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                  const Spacer(),
                  Text(
                    DateFormat.MMMEd(localizations.localeName).add_Hm().format(_now),
                    style: theme.textTheme.titleMedium?.copyWith(color: Colors.white70),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Expanded(child: body),
            ],
          ),
        ),
      ),
    );
  }
}

String _hm(DateTime t) => DateFormat.Hm().format(t);

class _ChannelRow extends StatelessWidget {
  final FocusNode focusNode;
  final GuideChannel channel;
  final String? number;
  final DateTime now;
  final bool autofocus;
  final bool selected;
  final VoidCallback onFocused;
  final VoidCallback onPressed;

  const _ChannelRow({
    required this.focusNode,
    required this.channel,
    required this.number,
    required this.now,
    required this.autofocus,
    required this.selected,
    required this.onFocused,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final current = channel.currentAt(now);
    final accent = Theme.of(context).colorScheme.primary;
    return SettingsFocusCard(
      focusNode: focusNode,
      autofocus: autofocus,
      onPressed: onPressed,
      onFocusChange: (focused) {
        if (focused) onFocused();
      },
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      builder: (context, highlighted) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  number == null || number!.isEmpty ? channel.name : '$number  ${channel.name}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: highlighted || selected ? Colors.white : Colors.white70,
                  ),
                ),
              ),
              // Found in the TV's own channel list, so OK switches to it.
              if (number != null)
                Icon(
                  Icons.live_tv_rounded,
                  size: 16,
                  color: highlighted ? Colors.white : accent.withValues(alpha: 0.8),
                ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            current == null ? '—' : current.fullTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, color: Colors.white60),
          ),
          if (current != null) ...[
            const SizedBox(height: 5),
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: current.progressAt(now),
                minHeight: 3,
                color: accent,
                backgroundColor: Colors.white12,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Schedule extends StatefulWidget {
  final GuideChannel channel;
  final DateTime now;
  final FocusNode firstFocus;
  final ValueChanged<GuideProgramme> onFocused;
  final VoidCallback onPressed;
  final String noData;

  const _Schedule({
    super.key,
    required this.channel,
    required this.now,
    required this.firstFocus,
    required this.onFocused,
    required this.onPressed,
    required this.noData,
  });

  @override
  State<_Schedule> createState() => _ScheduleState();
}

/// The programme list with the day of its topmost rows pinned above it, so later rows read clearly as tomorrow's.
class _ScheduleState extends State<_Schedule> {
  final ScrollController _scroll = ScrollController();
  final GlobalKey _listKey = GlobalKey();
  final Map<DateTime, GlobalKey> _dayKeys = {};
  DateTime? _pinnedDay;
  bool _scrolled = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_updatePinnedDay);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// The pinned day is the last day whose heading has scrolled up to the top of the list.
  void _updatePinnedDay() {
    final list = _listKey.currentContext?.findRenderObject() as RenderBox?;
    if (list == null) return;
    DateTime? day;
    for (final entry in _dayKeys.entries) {
      final heading = entry.value.currentContext?.findRenderObject() as RenderBox?;
      if (heading == null || !heading.attached) continue;
      if (heading.localToGlobal(Offset.zero, ancestor: list).dy <= 0) day = entry.key;
    }
    final scrolled = _scroll.hasClients && _scroll.offset > 0;
    if (day != _pinnedDay || scrolled != _scrolled) {
      setState(() {
        _pinnedDay = day;
        _scrolled = scrolled;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final programmes = widget.channel.upcoming(widget.now);
    if (programmes.isEmpty) {
      return Center(child: Text(widget.noData, style: Theme.of(context).textTheme.bodyLarge));
    }
    final localeName = AppLocalizations.of(context)!.localeName;
    final dayStyle = TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Theme.of(context).colorScheme.primary);
    String dayLabel(DateTime day) => DateFormat.MMMMEEEEd(localeName).format(day);
    DateTime dayOf(GuideProgramme p) => DateTime(p.start.year, p.start.month, p.start.day);

    final firstDay = dayOf(programmes.first);
    final children = <Widget>[];
    DateTime? day;
    for (var i = 0; i < programmes.length; i++) {
      final p = programmes[i];
      final pDay = dayOf(p);
      if (day != null && pDay != day) {
        children.add(
          Padding(
            key: _dayKeys.putIfAbsent(pDay, GlobalKey.new),
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
            child: Text(dayLabel(pDay), style: dayStyle),
          ),
        );
      }
      day = pDay;
      children.add(
        _ProgrammeRow(
          programme: p,
          now: widget.now,
          focusNode: i == 0 ? widget.firstFocus : null,
          onFocused: () => widget.onFocused(p),
          onPressed: widget.onPressed,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Same 4 px under the text as the day headings in the list, which the rows' 3 px margin then extends.
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          child: Text(dayLabel(_pinnedDay ?? firstDay), style: dayStyle),
        ),
        Expanded(
          child: ShaderMask(
            // Once scrolled, rows fade out at the top so the gap under the pinned day stays the same.
            shaderCallback: (rect) => LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [if (_scrolled) Colors.transparent else Colors.white, Colors.white],
              stops: [0, 7 / rect.height],
            ).createShader(rect),
            blendMode: BlendMode.dstIn,
            child: ListView(
              key: _listKey,
              controller: _scroll,
              cacheExtent: 8000,
              padding: const EdgeInsets.only(bottom: 4),
              children: children,
            ),
          ),
        ),
      ],
    );
  }
}

class _ProgrammeRow extends StatelessWidget {
  final GuideProgramme programme;
  final DateTime now;
  final FocusNode? focusNode;
  final VoidCallback onFocused;
  final VoidCallback onPressed;

  const _ProgrammeRow({
    required this.programme,
    required this.now,
    required this.focusNode,
    required this.onFocused,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final onNow = programme.isOnAt(now);
    final accent = Theme.of(context).colorScheme.primary;
    return SettingsFocusCard(
      focusNode: focusNode,
      onPressed: onPressed,
      onFocusChange: (focused) {
        if (focused) onFocused();
      },
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      builder: (context, highlighted) => Row(
        children: [
          SizedBox(
            width: 104,
            child: Text(
              '${_hm(programme.start)}–${_hm(programme.stop)}',
              style: TextStyle(
                fontSize: 14,
                fontFeatures: const [FontFeature.tabularFigures()],
                color: onNow ? accent : Colors.white60,
                fontWeight: onNow ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ),
          Expanded(
            child: Text(
              programme.fullTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15,
                color: highlighted || onNow ? Colors.white : Colors.white.withValues(alpha: 0.85),
                fontWeight: onNow ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ),
          if (onNow) ...[
            const SizedBox(width: 12),
            SizedBox(
              width: 60,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  value: programme.progressAt(now),
                  minHeight: 3,
                  color: accent,
                  backgroundColor: Colors.white12,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Description extends StatelessWidget {
  final GuideProgramme? programme;
  final DateTime now;

  const _Description({required this.programme, required this.now});

  @override
  Widget build(BuildContext context) {
    final p = programme;
    if (p == null) return const SizedBox(height: 8);
    return Container(
      height: 112,
      margin: const EdgeInsets.fromLTRB(8, 20, 8, 0),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(SettingsStyle.cardRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${_hm(p.start)}–${_hm(p.stop)}  ${p.fullTitle}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: Text(
              p.description,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, color: Colors.white70, height: 1.35),
            ),
          ),
        ],
      ),
    );
  }
}
