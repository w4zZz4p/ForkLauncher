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

import 'package:flauncher/providers/tv_guide_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _feedA = '''<?xml version="1.0" encoding="UTF-8"?>
<tv>
  <channel id="LRT.lt"><display-name lang="lt">LRT</display-name></channel>
  <channel id="TV3.lt"><display-name lang="lt">TV3 LT</display-name></channel>
  <programme start="20261113220000 +0200" stop="20261113233000 +0200" channel="LRT.lt">
    <title lang="lt">Žinios &amp; orai</title>
    <sub-title lang="lt">1 dalis</sub-title>
    <desc lang="lt">Naujienos &quot;šiandien&quot;</desc>
  </programme>
  <programme start="20261113200000 +0200" stop="20261113220000 +0200" channel="LRT.lt">
    <title lang="lt">Panorama</title>
  </programme>
  <programme start="20261113210000 +0200" stop="20261113230000 +0200" channel="TV3.lt">
    <title lang="lt">Filmas</title>
  </programme>
</tv>''';

const _feedB = '''<tv>
  <channel id="lrt"><display-name>LRT Televizija</display-name></channel>
  <channel id="tv3"><display-name>TV3</display-name></channel>
  <programme start="20261113220000 +0200" stop="20261113233000 +0200" channel="lrt"><title>Kitas</title></programme>
  <programme start="20261113210000 +0200" stop="20261113230000 +0200" channel="tv3"><title>B1</title></programme>
  <programme start="20261113230000 +0200" stop="20261114010000 +0200" channel="tv3"><title>B2</title></programme>
</tv>''';

void main() {
  group('parseXmltvTime', () {
    test('applies the offset', () {
      expect(parseXmltvTime('20261113040000 +0200')!.toUtc(), DateTime.utc(2026, 11, 13, 2));
      expect(parseXmltvTime('20261113040000 -0130')!.toUtc(), DateTime.utc(2026, 11, 13, 5, 30));
    });

    test('rejects malformed values', () {
      expect(parseXmltvTime(null), isNull);
      expect(parseXmltvTime('soon'), isNull);
    });
  });

  test('unescapeXml decodes named and numeric entities', () {
    expect(unescapeXml('a &amp; b &lt;c&gt; &quot;d&quot; &apos;e&apos; &#261; &#x17E;'), 'a & b <c> "d" \'e\' ą ž');
  });

  test('normalizeChannelName matches the names feeds use', () {
    expect(normalizeChannelName('LRT'), normalizeChannelName('LRT Televizija'));
    expect(normalizeChannelName('TV3 LT'), normalizeChannelName('TV3'));
    expect(normalizeChannelName('TV3.lt'), normalizeChannelName('TV3'));
    expect(normalizeChannelName('Lietuvos ryto TV'), normalizeChannelName('Lietuvos rytas TV'));
    expect(normalizeChannelName('LNK HD'), normalizeChannelName('LNK'));
    expect(normalizeChannelName('Lietuvos Rytas'), normalizeChannelName('Lietuvos rytas TV'));
    expect(normalizeChannelName('LRT PLIUS HD'), normalizeChannelName('LRT Plius'));
  });

  test('parseXmltv groups programmes by display name, sorted by start', () {
    final result = parseXmltv(_feedA);
    final lrt = result['LRT']!;
    expect(lrt.map((p) => p.title), ['Panorama', 'Žinios & orai']);
    expect(lrt[1].subtitle, '1 dalis');
    expect(lrt[1].description, 'Naujienos "šiandien"');
    expect(lrt[1].fullTitle, 'Žinios & orai — 1 dalis');
    expect(result['TV3 LT']!.single.title, 'Filmas');
  });

  test('mergeFeeds keeps the wanted channels in order, taking the fuller feed per channel', () {
    final since = DateTime.utc(2026, 11, 13, 19); // 21:00 +0200, so Panorama (till 22:00) is still on
    final channels = mergeFeeds([_feedA, _feedB], ['TV3', 'LRT Televizija', 'LNK'], since: since);
    expect(channels.map((c) => c.name), ['TV3', 'LRT Televizija', 'LNK']);
    expect(channels[0].programmes.map((p) => p.title), ['B1', 'B2']); // feed B has more
    expect(channels[1].programmes.map((p) => p.title), ['Panorama', 'Žinios & orai']); // feed A has more
    expect(channels[2].programmes, isEmpty);
  });

  test('shiftFromVotes needs a clear winner, not a majority', () {
    expect(shiftFromVotes({0: 103, 60: 11, -60: 9, 30: 9, 300: 8}), Duration.zero);
    expect(shiftFromVotes({120: 10, 0: 6}), isNull);
    expect(shiftFromVotes({120: 1}), isNull);
    expect(shiftFromVotes({}), isNull);
  });

  test('mergeFeeds drops programmes that ended before since', () {
    final since = DateTime.utc(2026, 11, 13, 20, 30); // after Panorama ends
    final lrt = mergeFeeds([_feedA], ['LRT Televizija'], since: since).single;
    expect(lrt.programmes.map((p) => p.title), ['Žinios & orai']);
  });

  test('GuideChannel finds the current and next programme', () {
    final channel = mergeFeeds([_feedA], ['LRT Televizija'], since: DateTime.utc(2026)).single;
    final at = DateTime.utc(2026, 11, 13, 19, 30); // 21:30 +0200
    expect(channel.currentAt(at)!.title, 'Panorama');
    expect(channel.nextAfter(at)!.title, 'Žinios & orai');
    expect(channel.currentAt(at)!.progressAt(at), closeTo(0.75, 0.001));
  });

  test('matchTvChannels pairs guide names with TV channels, preferring listed, low-numbered ones', () {
    final matched = matchTvChannels([
      {'id': 7, 'name': 'LNK HD', 'number': '12', 'browsable': true},
      {'id': 3, 'name': 'LNK', 'number': '3', 'browsable': true},
      {'id': 9, 'name': 'LRT', 'number': '1', 'browsable': false},
      {'id': 4, 'name': 'LRT HD', 'number': '40', 'browsable': true},
      {'id': 5, 'name': null, 'number': '5'},
    ]);
    expect(matched[normalizeChannelName('LNK')]!.id, 3);
    expect(matched[normalizeChannelName('LRT Televizija')]!.id, 4); // the hidden copy loses
    expect(matched[normalizeChannelName('LRT Televizija')]!.number, '40');
    expect(matched.length, 2);
  });

  test('TvGuideService finds the TV channel for a guide channel', () async {
    final guide = TvGuideService(
      client: MockClient((_) async => http.Response('', 500)),
      loadTvChannels: () async => [
        {'id': 11, 'name': 'TV3 HD', 'number': '4', 'browsable': true},
      ],
    );
    expect(guide.canTune, isFalse);
    await guide.loadTvChannels();
    expect(guide.canTune, isTrue);
    expect(guide.tvChannelFor('TV3')!.id, 11);
    expect(guide.tvChannelFor('LNK'), isNull);
  });

  group('estimateFeedShift', () {
    final feed = mergeFeeds([_feedA], ['LRT Televizija', 'TV3'], since: DateTime.utc(2026));
    DateTime local(int h, int m) => DateTime.utc(2026, 11, 13, h - 2, m); // +0200

    test('finds the shift from programmes the broadcast lists under the same title', () {
      final shift = estimateFeedShift(feed, {
        'LRT Televizija': [('Panorama', local(22, 0)), ('Žinios & orai', local(0, 0))],
        'TV3': [('Filmas (2)', local(23, 0))],
      });
      expect(shift, const Duration(hours: 2));
    });

    test('says nothing without enough agreeing programmes', () {
      expect(estimateFeedShift(feed, {}), isNull);
      expect(
        estimateFeedShift(feed, {
          'TV3': [('Filmas', local(23, 0))],
        }),
        isNull,
      );
      expect(
        estimateFeedShift(feed, {
          'LRT Televizija': [('Panorama', local(22, 0)), ('Žinios & orai', local(23, 0))],
        }),
        isNull,
      );
    });

    test('ignores a few minutes of broadcaster drift', () {
      expect(
        estimateFeedShift(feed, {
          'LRT Televizija': [('Panorama', local(22, 7)), ('Žinios & orai', local(23, 56))],
        }),
        const Duration(hours: 2),
      );
    });

    test('is zero when the feed is right', () {
      expect(
        estimateFeedShift(feed, {
          'LRT Televizija': [('Panorama', local(20, 0)), ('Žinios & orai', local(22, 0))],
        }),
        Duration.zero,
      );
    });
  });

  test('TvGuideService moves feed times to match the broadcast', () async {
    final dir = await Directory.systemTemp.createTemp('tv_guide_shift');
    addTearDown(() => dir.delete(recursive: true));
    final guide = TvGuideService(
      client: MockClient((_) async => http.Response.bytes(utf8.encode(_feedA), 200)),
      cacheDir: () async => dir,
      now: () => DateTime.utc(2026, 11, 13, 19),
      loadTvChannels: () async => [
        {'id': 1, 'name': 'LRT HD', 'number': '1', 'browsable': true},
      ],
      loadTvPrograms: (ids) async => {
        1: [
          {'title': 'Panorama', 'start': DateTime.utc(2026, 11, 13, 20).millisecondsSinceEpoch},
          {'title': 'Žinios & orai', 'start': DateTime.utc(2026, 11, 13, 22).millisecondsSinceEpoch},
        ],
      },
    );
    await guide.loadTvChannels();
    await guide.refreshIfStale();
    expect(guide.shifts, {tvGuideFeeds[0]: const Duration(hours: 2)});
    expect(guide.channels.first.programmes.first.start.isAtSameMomentAs(DateTime.utc(2026, 11, 13, 20)), isTrue);

    // The shift is kept with the cache.
    final cached = TvGuideService(cacheDir: () async => dir, now: () => DateTime.utc(2026, 11, 13, 19));
    await cached.refreshIfStale();
    expect(cached.shifts, {tvGuideFeeds[0]: const Duration(hours: 2)});
  });

  test('TvGuideService shifts each feed on its own', () async {
    final dir = await Directory.systemTemp.createTemp('tv_guide_shift2');
    addTearDown(() => dir.delete(recursive: true));
    final guide = TvGuideService(
      client: MockClient(
        (request) async =>
            http.Response.bytes(utf8.encode(request.url.toString() == tvGuideFeeds[0] ? _feedA : _feedB), 200),
      ),
      cacheDir: () async => dir,
      now: () => DateTime.utc(2026, 11, 13, 19),
      loadTvChannels: () async => [
        {'id': 1, 'name': 'LRT HD', 'number': '1', 'browsable': true},
        {'id': 3, 'name': 'TV3', 'number': '3', 'browsable': true},
      ],
      loadTvPrograms: (ids) async => {
        // LRT comes from feed A, two hours early; TV3 from feed B, which is right.
        1: [
          {'title': 'Panorama', 'start': DateTime.utc(2026, 11, 13, 20).millisecondsSinceEpoch},
          {'title': 'Žinios & orai', 'start': DateTime.utc(2026, 11, 13, 22).millisecondsSinceEpoch},
        ],
        3: [
          {'title': 'B1', 'start': DateTime.utc(2026, 11, 13, 19).millisecondsSinceEpoch},
          {'title': 'B2', 'start': DateTime.utc(2026, 11, 13, 21).millisecondsSinceEpoch},
        ],
      },
    );
    await guide.loadTvChannels();
    await guide.refreshIfStale();
    expect(guide.shifts, {tvGuideFeeds[0]: const Duration(hours: 2), tvGuideFeeds[1]: Duration.zero});
    final tv3 = guide.channels.firstWhere((c) => c.name == 'TV3');
    expect(tv3.programmes.first.start.isAtSameMomentAs(DateTime.utc(2026, 11, 13, 19)), isTrue);
  });

  group('TvGuideService', () {
    late Directory dir;
    var now = DateTime.utc(2026, 11, 13, 19, 30);

    setUp(() async => dir = await Directory.systemTemp.createTemp('tv_guide_test'));
    tearDown(() async => dir.delete(recursive: true));

    TvGuideService service(http.Client client) =>
        TvGuideService(client: client, cacheDir: () async => dir, now: () => now);

    test('downloads gzip feeds, skips a failing one and caches the result', () async {
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        if (request.url.toString() == tvGuideFeeds[0])
          return http.Response.bytes(gzip.encode(utf8.encode(_feedA)), 200);
        return http.Response('down', 503);
      });

      final guide = service(client);
      await guide.refreshIfStale();
      expect(requests, tvGuideFeeds.length);
      expect(guide.failed, isFalse);
      expect(guide.channels.map((c) => c.name), tvGuideChannels);
      expect(guide.channels.first.programmes.map((p) => p.title), ['Panorama', 'Žinios & orai']);

      // A fresh cache is used without downloading again.
      final again = service(MockClient((_) async => throw StateError('should not download')));
      await again.refreshIfStale();
      expect(again.channels.first.programmes.length, 2);
    });

    test('reports failure when no feed can be downloaded and nothing is cached', () async {
      final guide = service(MockClient((_) async => http.Response('down', 503)));
      await guide.refreshIfStale();
      expect(guide.failed, isTrue);
      expect(guide.channels, isEmpty);
    });

    test('keeps showing a stale cache when the download fails', () async {
      final ok = service(MockClient((_) async => http.Response.bytes(utf8.encode(_feedA), 200)));
      await ok.refreshIfStale();

      now = now.add(const Duration(hours: 7));
      final offline = service(MockClient((_) async => throw const SocketException('offline')));
      await offline.refreshIfStale();
      expect(offline.failed, isFalse);
      expect(offline.channels.first.programmes, isNotEmpty);
    });
  });
}
