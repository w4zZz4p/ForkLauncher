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

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// Lithuanian TV schedules from public XMLTV feeds. The TV's own guide can't be opened on this
/// firmware, and the broadcast only carries the current and next programme.
const List<String> tvGuideFeeds = [
  // The first feed wins when both have as many programmes for a channel.
  'https://epgshare01.online/epgshare01/epg_ripper_LT1.xml.gz',
  'https://www.open-epg.com/files/lithuania1.xml.gz',
];

/// Free-to-air DVB-T channels in Lithuania, in guide order.
const List<String> tvGuideChannels = [
  'LRT Televizija',
  'LRT Plius',
  'LNK',
  'TV3',
  'BTV',
  'TV1',
  'Lietuvos rytas TV',
  'Info TV',
  'TV6',
  'TV8',
  '2TV',
  'Delfi TV',
];

const Duration _maxAge = Duration(hours: 6);

class GuideProgramme {
  final DateTime start;
  final DateTime stop;
  final String title;
  final String subtitle;
  final String description;

  const GuideProgramme(this.start, this.stop, this.title, {this.subtitle = '', this.description = ''});

  /// "Title — episode", leaving out a subtitle that only repeats the title.
  String get fullTitle => subtitle.isNotEmpty && subtitle != title ? '$title — $subtitle' : title;

  bool isOnAt(DateTime time) => !start.isAfter(time) && stop.isAfter(time);

  /// How far through the programme [time] is, from 0 to 1.
  double progressAt(DateTime time) {
    final total = stop.difference(start).inSeconds;
    if (total <= 0) return 0;
    return (time.difference(start).inSeconds / total).clamp(0.0, 1.0);
  }

  List<Object> toJson() => [start.millisecondsSinceEpoch, stop.millisecondsSinceEpoch, title, subtitle, description];

  factory GuideProgramme.fromJson(List<dynamic> json) => GuideProgramme(
    DateTime.fromMillisecondsSinceEpoch(json[0] as int),
    DateTime.fromMillisecondsSinceEpoch(json[1] as int),
    json[2] as String,
    subtitle: json[3] as String,
    description: json[4] as String,
  );
}

class GuideChannel {
  final String name;
  final List<GuideProgramme> programmes;

  /// The feed the programmes came from; feeds can be wrong about time zones in different ways.
  final String source;

  const GuideChannel(this.name, this.programmes, {this.source = ''});

  GuideProgramme? currentAt(DateTime time) {
    for (final p in programmes) {
      if (p.isOnAt(time)) return p;
    }
    return null;
  }

  GuideProgramme? nextAfter(DateTime time) {
    for (final p in programmes) {
      if (p.start.isAfter(time)) return p;
    }
    return null;
  }

  /// Programmes not yet over at [time], in order.
  List<GuideProgramme> upcoming(DateTime time) => programmes.where((p) => p.stop.isAfter(time)).toList();

  Map<String, Object> toJson() => {
    'name': name,
    'source': source,
    'programmes': [for (final p in programmes) p.toJson()],
  };

  factory GuideChannel.fromJson(Map<String, dynamic> json) => GuideChannel(json['name'] as String, [
    for (final p in json['programmes'] as List<dynamic>) GuideProgramme.fromJson(p as List<dynamic>),
  ], source: json['source'] as String? ?? '');
}

/// One of the TV's own channels, which the guide can switch to.
class TvChannel {
  final int id;
  final String number;

  const TvChannel(this.id, this.number);
}

/// Maps guide channel names to the TV's channels by name. [rows] come from FLauncherChannel.getTvChannels.
/// When a name appears twice (an HD and an SD copy, say), a channel shown in the TV's list wins, then the lower number.
Map<String, TvChannel> matchTvChannels(List<Map<String, dynamic>> rows) {
  int numberOf(Map<String, dynamic> row) =>
      int.tryParse('${row['number'] ?? ''}'.split(RegExp(r'[^0-9]')).first) ?? 1 << 30;
  final sorted = [...rows]
    ..sort((a, b) {
      final browsable = (b['browsable'] == true ? 1 : 0) - (a['browsable'] == true ? 1 : 0);
      return browsable != 0 ? browsable : numberOf(a).compareTo(numberOf(b));
    });
  final result = <String, TvChannel>{};
  for (final row in sorted) {
    final name = row['name'] as String?;
    final id = row['id'] as int?;
    if (name == null || name.isEmpty || id == null) continue;
    result.putIfAbsent(normalizeChannelName(name), () => TvChannel(id, '${row['number'] ?? ''}'));
  }
  return result;
}

final _episodeNumberRe = RegExp(r'\(\d+\)\s*$');
final _nonWordRe = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

/// "Spąstai (3)" and "spąstai" compare equal.
String _titleKey(String title) =>
    title.toLowerCase().replaceAll(_episodeNumberRe, '').replaceAll(_nonWordRe, ' ').trim();

/// How far the feed's times are off, judged by programmes the broadcast also lists under the same title.
/// [broadcast] maps guide channel names to the broadcast's (title, start) pairs, usually now and next.
/// One feed labelled UTC times as Lithuanian time, which put every programme two hours early.
/// Returns null when there's too little evidence to say.
Duration? estimateFeedShift(List<GuideChannel> channels, Map<String, List<(String, DateTime)>> broadcast) =>
    shiftFromVotes(feedShiftVotes(channels, broadcast));

/// Shift in minutes -> how many programmes in the feed and the broadcast agree on it.
Map<int, int> feedShiftVotes(List<GuideChannel> channels, Map<String, List<(String, DateTime)>> broadcast) {
  final votes = <int, int>{};
  for (final channel in channels) {
    final aired = broadcast[channel.name];
    if (aired == null || aired.isEmpty) continue;
    // Title keys are built once per programme; the regular expressions are the slow part on the TV.
    final feedStarts = <String, List<DateTime>>{};
    for (final p in channel.programmes) {
      feedStarts.putIfAbsent(_titleKey(p.title), () => []).add(p.start);
    }
    for (final (title, start) in aired) {
      final key = _titleKey(title);
      if (key.isEmpty) continue;
      for (final feedStart in feedStarts[key] ?? const <DateTime>[]) {
        final minutes = start.difference(feedStart).inMinutes;
        if (minutes.abs() > 14 * 60) continue;
        // Time zone mistakes come in whole or half hours; broadcasters drift by a few minutes, so round to 30.
        final rounded = (minutes / 30).round() * 30;
        votes[rounded] = (votes[rounded] ?? 0) + 1;
      }
    }
  }
  return votes;
}

/// The shift most programmes agree on, if at least two do and it clearly beats the next one. Shows that air
/// several times a day (news, series) add votes all over, so the winner needn't be a majority of all votes.
Duration? shiftFromVotes(Map<int, int> votes) {
  if (votes.isEmpty) return null;
  final ranked = votes.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
  final best = ranked.first;
  final runnerUp = ranked.length > 1 ? ranked[1].value : 0;
  if (best.value < 2 || best.value < runnerUp * 2) return null;
  return Duration(minutes: best.key);
}

class TvGuideService extends ChangeNotifier {
  final http.Client _client;
  final Future<Directory> Function() _cacheDir;
  final DateTime Function() _now;
  final Future<List<Map<String, dynamic>>> Function()? _loadTvChannels;
  final Future<Map<int, List<Map<String, dynamic>>>> Function(List<int> ids)? _loadTvPrograms;
  Map<String, TvChannel> _tvChannels = const {};

  /// Channels as the feeds give them, and the same with [_shifts] applied, which is what the guide shows.
  List<GuideChannel> _rawChannels = const [];
  List<GuideChannel> _channels = const [];
  Map<String, Duration> _shifts = const {};
  DateTime? _fetchedAt;
  bool _loading = false;
  bool _failed = false;
  bool _cacheRead = false;

  TvGuideService({
    http.Client? client,
    Future<Directory> Function()? cacheDir,
    DateTime Function()? now,
    Future<List<Map<String, dynamic>>> Function()? loadTvChannels,
    Future<Map<int, List<Map<String, dynamic>>>> Function(List<int> ids)? loadTvPrograms,
  }) : _client = client ?? http.Client(),
       _cacheDir = cacheDir ?? getApplicationSupportDirectory,
       _now = now ?? DateTime.now,
       _loadTvChannels = loadTvChannels,
       _loadTvPrograms = loadTvPrograms;

  /// How much each feed's times are moved to match the broadcast, by feed URL.
  Map<String, Duration> get shifts => _shifts;

  void _setChannels(List<GuideChannel> raw, Map<String, Duration> shifts) {
    _rawChannels = raw;
    _shifts = shifts;
    _channels = [
      for (final c in raw)
        if ((shifts[c.source] ?? Duration.zero) == Duration.zero)
          c
        else
          GuideChannel(c.name, source: c.source, [
            for (final p in c.programmes)
              GuideProgramme(
                p.start.add(shifts[c.source]!),
                p.stop.add(shifts[c.source]!),
                p.title,
                subtitle: p.subtitle,
                description: p.description,
              ),
          ]),
    ];
  }

  /// Compares the feed with what the broadcast says is on, and moves the feed's times if they're off.
  Future<void> _calibrate() async {
    final load = _loadTvPrograms;
    if (load == null || _tvChannels.isEmpty || _rawChannels.isEmpty) return;
    try {
      final ids = <int, String>{};
      for (final c in _rawChannels) {
        final tv = tvChannelFor(c.name);
        if (tv != null) ids[tv.id] = c.name;
      }
      final programs = await load(ids.keys.toList());
      final broadcast = <String, List<(String, DateTime)>>{
        for (final entry in programs.entries)
          if (ids[entry.key] != null)
            ids[entry.key]!: [
              for (final p in entry.value)
                if (p['title'] is String && p['start'] is int)
                  (p['title'] as String, DateTime.fromMillisecondsSinceEpoch(p['start'] as int)),
            ],
      };
      // Each feed is judged on its own channels: one may be right while another is hours off.
      final shifts = {..._shifts};
      for (final source in {for (final c in _rawChannels) c.source}) {
        final votes = feedShiftVotes([
          for (final c in _rawChannels)
            if (c.source == source) c,
        ], broadcast);
        final shift = shiftFromVotes(votes);
        if (shift != null) shifts[source] = shift;
        debugPrint('TV guide: ${source.isEmpty ? 'old cache' : source} votes $votes, shift ${shift?.inMinutes} min');
      }
      if (!mapEquals(shifts, _shifts)) {
        debugPrint(
          'TV guide: feed times moved to match the broadcast: ${shifts.map((k, v) => MapEntry(k, v.inMinutes))}',
        );
        _setChannels(_rawChannels, shifts);
        await _saveCache();
        notifyListeners();
      }
    } catch (e) {
      debugPrint('TV guide calibration failed: $e');
    }
  }

  /// The TV channel a guide channel can switch to, if the TV has one by that name.
  TvChannel? tvChannelFor(String guideName) => _tvChannels[normalizeChannelName(guideName)];

  /// Whether any guide channel can be switched to; false until READ_TV_LISTINGS is granted.
  bool get canTune => _tvChannels.isNotEmpty;

  /// Reads the TV's channel list again, for example after the user granted the permission.
  Future<void> loadTvChannels() async {
    final load = _loadTvChannels;
    if (load == null) return;
    try {
      _tvChannels = matchTvChannels(await load());
    } catch (e) {
      debugPrint('TV channels unreadable: $e');
    }
    notifyListeners();
    await _calibrate();
  }

  List<GuideChannel> get channels => _channels;

  bool get loading => _loading;

  /// The last download failed and there's nothing cached to show.
  bool get failed => _failed && _channels.isEmpty;

  /// Shows the cached guide at once, then downloads a new one if it's older than a few hours.
  Future<void> refreshIfStale() async {
    if (_loading) return;
    _loading = true;
    notifyListeners();
    try {
      if (!_cacheRead) {
        _cacheRead = true;
        await _readCache();
        notifyListeners();
        await _calibrate();
      }
      final fetchedAt = _fetchedAt;
      if (fetchedAt == null || _now().difference(fetchedAt) > _maxAge || _channels.isEmpty) {
        await _download();
      }
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  Future<File> _cacheFile() async => File('${(await _cacheDir()).path}/tv_guide.json');

  Future<void> _readCache() async {
    try {
      final file = await _cacheFile();
      if (!await file.exists()) return;
      final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      // Caches from before calibration dropped programmes by the feed's wrong times, so fetch those again.
      _fetchedAt = json.containsKey('shifts') ? DateTime.fromMillisecondsSinceEpoch(json['fetchedAt'] as int) : null;
      _setChannels(
        [for (final c in json['channels'] as List<dynamic>) GuideChannel.fromJson(c as Map<String, dynamic>)],
        {
          for (final e in (json['shifts'] as Map<String, dynamic>? ?? {}).entries)
            e.key: Duration(minutes: e.value as int),
        },
      );
    } catch (e) {
      debugPrint('TV guide cache unreadable: $e');
    }
  }

  Future<void> _download() async {
    final feeds = <String>[];
    final sources = <String>[];
    for (final url in tvGuideFeeds) {
      try {
        final response = await _client
            .get(Uri.parse(url), headers: {'User-Agent': 'ForkLauncher'})
            .timeout(const Duration(seconds: 60));
        if (response.statusCode != 200) throw HttpException('HTTP ${response.statusCode}');
        feeds.add(decodeFeed(response.bodyBytes));
        sources.add(url);
      } catch (e) {
        debugPrint('TV guide feed $url failed: $e');
      }
    }
    if (feeds.isEmpty) {
      _failed = true;
      return;
    }
    // Feed times may be hours off until calibrated, so keep a margin before dropping finished programmes.
    final since = _now().subtract(const Duration(hours: 15)).millisecondsSinceEpoch;
    // A 7 MB feed takes a few seconds to parse on the TV, so keep it off the UI thread.
    final channels = await compute(_parseInIsolate, _ParseRequest(feeds, sources, tvGuideChannels, since));
    // A feed that failed this time shouldn't empty the channels it supplied: keep whichever copy has more ahead.
    final cutoff = _now().subtract(const Duration(hours: 15));
    int ahead(GuideChannel c) => c.programmes.where((p) => p.stop.isAfter(cutoff)).length;
    final merged = [
      for (final fresh in channels)
        switch (_rawChannels.where((c) => c.name == fresh.name).firstOrNull) {
          final old? when ahead(old) > ahead(fresh) => old,
          _ => fresh,
        },
    ];
    // Keep the last known shifts until the broadcast says otherwise; a feed rarely changes how it's wrong.
    _setChannels(merged, _shifts);
    _fetchedAt = _now();
    _failed = false;
    await _saveCache();
    await _calibrate();
  }

  Future<void> _saveCache() async {
    try {
      final file = await _cacheFile();
      await file.writeAsString(
        jsonEncode({
          'fetchedAt': _fetchedAt!.millisecondsSinceEpoch,
          'shifts': {for (final e in _shifts.entries) e.key: e.value.inMinutes},
          'channels': [for (final c in _rawChannels) c.toJson()],
        }),
      );
    } catch (e) {
      debugPrint('TV guide cache not saved: $e');
    }
  }
}

/// Feeds are gzip-compressed; a server may also send them plain.
String decodeFeed(List<int> bytes) {
  final data = bytes.length > 1 && bytes[0] == 0x1f && bytes[1] == 0x8b ? gzip.decode(bytes) : bytes;
  return utf8.decode(data, allowMalformed: true);
}

class _ParseRequest {
  final List<String> feeds;
  final List<String> sources;
  final List<String> wanted;
  final int sinceMs;

  const _ParseRequest(this.feeds, this.sources, this.wanted, this.sinceMs);
}

List<GuideChannel> _parseInIsolate(_ParseRequest request) => mergeFeeds(
  request.feeds,
  request.wanted,
  since: DateTime.fromMillisecondsSinceEpoch(request.sinceMs),
  sources: request.sources,
);

/// Combines XMLTV [feeds] into the [wanted] channels, in that order. Each channel takes its programmes
/// from whichever feed has the most, and programmes that ended before [since] are dropped.
/// [sources] name each feed (its URL) and are recorded on the channels taken from it.
List<GuideChannel> mergeFeeds(
  List<String> feeds,
  List<String> wanted, {
  required DateTime since,
  List<String>? sources,
}) {
  final best = <String, List<GuideProgramme>>{};
  final bestSource = <String, String>{};
  for (var i = 0; i < feeds.length; i++) {
    for (final entry in parseXmltv(feeds[i]).entries) {
      final key = normalizeChannelName(entry.key);
      final programmes = entry.value.where((p) => p.stop.isAfter(since)).toList();
      if (programmes.length > (best[key]?.length ?? 0)) {
        best[key] = programmes;
        bestSource[key] = sources != null && i < sources.length ? sources[i] : '$i';
      }
    }
  }
  return [
    for (final name in wanted)
      GuideChannel(
        name,
        best[normalizeChannelName(name)] ?? const [],
        source: bestSource[normalizeChannelName(name)] ?? '',
      ),
  ];
}

final _channelRe = RegExp(r'<channel\s+id="([^"]*)"[^>]*>(.*?)</channel>', dotAll: true);
final _programmeRe = RegExp(r'<programme\s([^>]*)>(.*?)</programme>', dotAll: true);
final _attrRe = RegExp(r'(\w+)="([^"]*)"');

String _element(String body, String name) {
  final match = RegExp('<$name(?:\\s[^>]*)?>(.*?)</$name>', dotAll: true).firstMatch(body);
  return match == null ? '' : unescapeXml(match.group(1)!).trim();
}

/// Display name -> programmes sorted by start time. The feeds are simple and machine-made, so
/// regular expressions are enough and avoid an XML package.
Map<String, List<GuideProgramme>> parseXmltv(String xml) {
  final names = <String, String>{};
  for (final match in _channelRe.allMatches(xml)) {
    final id = unescapeXml(match.group(1)!);
    final name = _element(match.group(2)!, 'display-name');
    names[id] = name.isEmpty ? id : name;
  }
  final result = <String, List<GuideProgramme>>{};
  for (final match in _programmeRe.allMatches(xml)) {
    final attrs = {for (final a in _attrRe.allMatches(match.group(1)!)) a.group(1)!: unescapeXml(a.group(2)!)};
    final start = parseXmltvTime(attrs['start']);
    final stop = parseXmltvTime(attrs['stop']);
    final channel = attrs['channel'];
    if (start == null || stop == null || channel == null) continue;
    final body = match.group(2)!;
    result
        .putIfAbsent(names[channel] ?? channel, () => [])
        .add(
          GuideProgramme(
            start,
            stop,
            _element(body, 'title'),
            subtitle: _element(body, 'sub-title'),
            description: _element(body, 'desc'),
          ),
        );
  }
  for (final list in result.values) {
    list.sort((a, b) => a.start.compareTo(b.start));
  }
  return result;
}

final _timeRe = RegExp(r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})(?:\s*([+-])(\d{2})(\d{2}))?');

/// "20261113040000 +0200" -> that moment, in local time.
DateTime? parseXmltvTime(String? value) {
  final m = value == null ? null : _timeRe.firstMatch(value.trim());
  if (m == null) return null;
  int g(int i) => int.parse(m.group(i)!);
  var utc = DateTime.utc(g(1), g(2), g(3), g(4), g(5), g(6));
  if (m.group(7) != null) {
    final offset = Duration(hours: g(8), minutes: g(9));
    utc = m.group(7) == '+' ? utc.subtract(offset) : utc.add(offset);
  }
  return utc.toLocal();
}

final _entityRe = RegExp(r'&(#x[0-9a-fA-F]+|#\d+|amp|lt|gt|quot|apos);');

String unescapeXml(String s) => s.replaceAllMapped(_entityRe, (m) {
  final e = m.group(1)!;
  switch (e) {
    case 'amp':
      return '&';
    case 'lt':
      return '<';
    case 'gt':
      return '>';
    case 'quot':
      return '"';
    case 'apos':
      return "'";
  }
  final code = e.startsWith('#x') ? int.parse(e.substring(2), radix: 16) : int.parse(e.substring(1));
  return String.fromCharCode(code);
});

const _letters = {'ą': 'a', 'č': 'c', 'ę': 'e', 'ė': 'e', 'į': 'i', 'š': 's', 'ų': 'u', 'ū': 'u', 'ž': 'z'};
const _aliases = {
  'lrt': 'lrt televizija',
  'lietuvos ryto tv': 'lietuvos rytas tv',
  'lietuvos rytas': 'lietuvos rytas tv',
  'tv3 lt': 'tv3',
  'tv6 lt': 'tv6',
  'tv8 lt': 'tv8',
};

/// Feeds name the same channel differently ("TV3 LT", "TV3.lt", "LRT"), so compare on this key.
String normalizeChannelName(String name) {
  var s = name.toLowerCase().split('').map((c) => _letters[c] ?? c).join();
  s = s.replaceAll(RegExp(r'\(.*?\)'), ' ').replaceAll(RegExp(r'\.lt\b'), ' ').replaceAll(RegExp(r'\bhd\b'), ' ');
  s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return _aliases[s] ?? s;
}
