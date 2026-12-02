import 'dart:io';

import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oneova/backend/social/models/content.dart';
import 'package:oneova/feed/services/reel_hls.dart';
import 'package:oneova/feed/services/reel_prefetcher.dart';
import 'package:oneova/feed/services/reel_segment_cache.dart';

const _host = 'storage.googleapis.com';
const _base = 'https://$_host/mpepe-2b4bd-reels/reels/abc';

Map<String, Object?> _readyMap({String base = _base}) => {
      'status': 'ready',
      'url': '$base/master.m3u8',
      // Deliberately out of order: the app sorts lowest first.
      'variants': [
        {'url': '$base/v2/index.m3u8', 'width': 720, 'height': 1280, 'bandwidth': 2696000},
        {'url': '$base/v0/index.m3u8', 'width': 360, 'height': 640, 'bandwidth': 746000},
        {'url': '$base/v1/index.m3u8', 'width': 540, 'height': 960, 'bandwidth': 1396000},
      ],
      'posterUrl': '$base/poster.jpg',
      'preview': '/9j/4AAQSkZJRg==',
      'firstSegmentBytes': 90000,
      'segmentSeconds': 2,
    };

/// Records whole-file downloads instead of doing them.
class _RecordingCache implements BaseCacheManager {
  final List<String> downloads = [];

  @override
  Future<FileInfo?> getFileFromCache(String key, {bool ignoreMemCache = false}) async => null;

  @override
  Future<FileInfo> downloadFile(String url,
      {String? key, Map<String, String>? authHeaders, bool force = false}) async {
    downloads.add(url);
    throw const HttpExceptionWithStatus(404, 'test');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('ReelHls.fromMap', () {
    test('reads a ready reel, lowest quality first', () {
      final hls = ReelHls.fromMap(_readyMap(), allowedHosts: {_host})!;
      expect(hls.isReady, isTrue);
      expect(hls.variants.map((v) => v.height), [640, 960, 1280]);
      expect(hls.posterUrl, '$_base/poster.jpg');
      expect(hls.preview, isNotNull);
    });

    test('refuses unknown hosts, plain http and signed URLs (plays the MP4)', () {
      for (final base in [
        'https://evil.example.com/reels/abc',
        'http://$_host/b/reels/abc',
      ]) {
        expect(ReelHls.fromMap(_readyMap(base: base), allowedHosts: {_host})!.isReady, isFalse);
      }
      final signed = _readyMap();
      (signed['variants'] as List)[0] = {
        'url': '$_base/v2/index.m3u8?token=x',
        'width': 720,
        'height': 1280,
        'bandwidth': 2696000,
      };
      expect(ReelHls.fromMap(signed, allowedHosts: {_host})!.isReady, isFalse);
    });

    test('processing, failed and missing are not playable', () {
      expect(ReelHls.fromMap({'status': 'processing'}, allowedHosts: {_host})!.isReady, isFalse);
      expect(ReelHls.fromMap({'status': 'failed'}, allowedHosts: {_host})!.isReady, isFalse);
      expect(ReelHls.fromMap(null), isNull);
    });
  });

  group('chooseRungIndex', () {
    final variants = ReelHls.fromMap(_readyMap(), allowedHosts: {_host})!.variants;
    int pick({bool cellular = false, bool saver = false, double kbps = 0}) => chooseRungIndex(
        variants: variants, cellular: cellular, dataSaver: saver, measuredKbps: kbps);

    test('starts at 540p on Wi-Fi and 360p on mobile data', () {
      expect(pick(), 1);
      expect(pick(cellular: true), 0);
    });

    test('Data saver always plays the lowest quality', () {
      expect(pick(saver: true, kbps: 50000), 0);
    });

    test('slow measured speed steps down; fast Wi-Fi steps up', () {
      expect(pick(kbps: 1200), 0); // 540p needs ~2.1 Mbps
      expect(pick(kbps: 8000), 2); // 720p needs ~6.7 Mbps to step up
      expect(pick(cellular: true, kbps: 50000), 0, reason: 'never steps up on mobile data');
    });

    test('caps to the qualities that exist', () {
      expect(
          chooseRungIndex(
              variants: variants.take(1).toList(),
              cellular: false,
              dataSaver: false,
              measuredKbps: 0),
          0);
    });
  });

  group('ReelPrefetcher with converted reels', () {
    late HttpServer bucket;
    late Directory dir;
    late ReelSegmentCache cache;
    final hits = <String>[];

    setUp(() async {
      hits.clear();
      bucket = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      bucket.listen((req) async {
        hits.add(req.uri.path);
        if (req.uri.path.endsWith('.m3u8')) {
          req.response.write('#EXTM3U\n#EXTINF:2.0,\nseg_000.ts\n#EXTINF:2.0,\nseg_001.ts\n'
              '#EXTINF:2.0,\nseg_002.ts\n#EXT-X-ENDLIST\n');
        } else {
          req.response.add(List<int>.filled(1000, 1));
        }
        await req.response.close();
      });
      dir = await Directory.systemTemp.createTemp('reel_prefetch_test');
      cache = ReelSegmentCache(
          maxBytes: 1 << 24, allowedHosts: {'127.0.0.1'}, directory: dir, originScheme: 'http');
      await cache.start();
    });

    tearDown(() async {
      await cache.stop();
      await bucket.close(force: true);
      await dir.delete(recursive: true);
    });

    Content reel(String id, {bool converted = true}) {
      final base = 'http://127.0.0.1:${bucket.port}/reels/$id';
      return Content(
        id: id,
        authorId: 'u',
        description: '',
        mediaUrl: 'https://firebasestorage.googleapis.com/v0/b/x/o/$id.mp4?alt=media',
        mediaMetadata: MediaMetadata(),
        createdAt: DateTime(2026),
        hls: converted
            ? ReelHls(status: 'ready', variants: [
                ReelHlsVariant(url: '$base/v0/index.m3u8', width: 360, height: 640, bandwidth: 746000),
                ReelHlsVariant(url: '$base/v1/index.m3u8', width: 540, height: 960, bandwidth: 1396000),
              ])
            : null,
      );
    }

    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 400));

    test('fetches first chunks of upcoming converted reels, never their MP4s', () async {
      final videos = _RecordingCache();
      final p = ReelPrefetcher(
        monitorConnectivity: false,
        customVideoCache: videos,
        customThumbCache: _RecordingCache(),
        segmentCache: cache,
        config: const ReelPlaybackConfig(hlsAheadWifi: 2, hlsSegmentsWifi: 2, mp4HotAheadWifi: 3),
      );
      p.setNetworkStateForTest(cellular: false, offline: false);
      final feed = [reel('a'), reel('b'), reel('c'), reel('d'), reel('e', converted: false)];
      p.update(feed, 0);
      await settle();

      // Next two converted reels, at 540p (Wi-Fi start), two chunks each.
      expect(hits, containsAll(['/reels/b/v1/seg_000.ts', '/reels/b/v1/seg_001.ts']));
      expect(hits, containsAll(['/reels/c/v1/seg_000.ts', '/reels/c/v1/seg_001.ts']));
      expect(hits.where((h) => h.contains('/reels/d/')), isEmpty, reason: 'beyond look-ahead');
      expect(hits.where((h) => h.endsWith('seg_002.ts')), isEmpty);
      expect(hits.where((h) => h.contains('/v0/')), isEmpty);
      expect(videos.downloads.where((u) => !u.contains('/e.mp4')), isEmpty,
          reason: 'converted reels never download the whole MP4');

      // The player opens the same quality through the local cache.
      final local = p.hlsPlaybackUrl(feed[1])!;
      expect(local, startsWith('http://127.0.0.1:${Uri.parse(cache.playbackUrl(feed[1].hls!.variants[1].url)!).port}/h/'));
      expect(local, endsWith('/reels/b/v1/index.m3u8'));

      // A stall steps down one quality; an error falls back to the MP4.
      expect(p.lowerHlsPlaybackUrl(feed[1]), endsWith('/reels/b/v0/index.m3u8'));
      expect(p.lowerHlsPlaybackUrl(feed[1]), isNull);
      p.markHlsFailed('b');
      expect(p.hlsPlaybackUrl(feed[1]), isNull);
      p.dispose();
    });

    test('Data saver: one chunk of the next reel only, lowest quality', () async {
      final p = ReelPrefetcher(
        monitorConnectivity: false,
        customVideoCache: _RecordingCache(),
        customThumbCache: _RecordingCache(),
        segmentCache: cache,
      );
      p.setNetworkStateForTest(cellular: false, offline: false);
      p.dataSaver = true;
      p.update([reel('a'), reel('b'), reel('c')], 0);
      await settle();
      final chunks = hits.where((h) => h.endsWith('.ts')).toList();
      expect(chunks, ['/reels/b/v0/seg_000.ts']);
      p.dispose();
    });
  });
}
