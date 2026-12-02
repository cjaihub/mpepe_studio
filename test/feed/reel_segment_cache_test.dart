import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oneova/feed/services/reel_segment_cache.dart';

/// Fake reels bucket serving a 2-quality converted reel, counting requests.
class _FakeBucket {
  late HttpServer server;
  final Map<String, int> hits = {};
  final Map<String, List<int>> files = {
    for (final v in ['v0', 'v1'])
      '/reels/r1/$v/index.m3u8': '#EXTM3U\n#EXT-X-TARGETDURATION:2\n'
              '#EXTINF:2.0,\nseg_000.ts\n#EXTINF:2.0,\nseg_001.ts\n#EXTINF:2.0,\nseg_002.ts\n'
              '#EXT-X-ENDLIST\n'
          .codeUnits,
    for (final v in ['v0', 'v1'])
      for (var i = 0; i < 3; i++)
        '/reels/r1/$v/seg_00$i.ts': List<int>.generate(40000, (b) => (b + i) % 256),
  };

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      hits.update(req.uri.path, (n) => n + 1, ifAbsent: () => 1);
      final body = files[req.uri.path];
      if (body == null) {
        req.response.statusCode = 404;
      } else {
        req.response.add(body);
      }
      await req.response.close();
    });
  }

  String variant(int i) => 'http://127.0.0.1:${server.port}/reels/r1/v$i/index.m3u8';
}

void main() {
  late _FakeBucket bucket;
  late Directory dir;
  late ReelSegmentCache cache;
  final client = HttpClient();

  ReelSegmentCache newCache(int maxBytes) => ReelSegmentCache(
        maxBytes: maxBytes,
        allowedHosts: {'127.0.0.1'},
        directory: dir,
        originScheme: 'http',
      );

  setUp(() async {
    bucket = _FakeBucket();
    await bucket.start();
    dir = await Directory.systemTemp.createTemp('reel_cache_test');
    cache = newCache(10 * 1024 * 1024);
    await cache.start();
  });

  tearDown(() async {
    await cache.stop();
    await bucket.server.close(force: true);
    await dir.delete(recursive: true);
  });

  Future<(int, List<int>)> get(String url, {String? range}) async {
    final req = await client.getUrl(Uri.parse(url));
    if (range != null) req.headers.set(HttpHeaders.rangeHeader, range);
    final res = await req.close();
    final bytes = await res.fold<List<int>>([], (a, b) => a..addAll(b));
    return (res.statusCode, bytes);
  }

  test('prefetch fetches only the first chunks of the chosen quality', () async {
    expect(await cache.prefetch(bucket.variant(1), 1), isTrue);
    expect(bucket.hits['/reels/r1/v1/seg_000.ts'], 1);
    expect(bucket.hits.containsKey('/reels/r1/v1/seg_001.ts'), isFalse);
    expect(bucket.hits.containsKey('/reels/r1/v0/seg_000.ts'), isFalse);
    expect(cache.hasStart(bucket.variant(1)), isTrue);
    expect(cache.hasStart(bucket.variant(0)), isFalse);
  });

  test('player reads prefetched chunks from disk; relative chunk names work', () async {
    await cache.prefetch(bucket.variant(0), 2);
    final local = cache.playbackUrl(bucket.variant(0))!;
    expect(local, startsWith('http://127.0.0.1:'));

    final (status, playlist) = await get(local);
    expect(status, 200);
    expect(String.fromCharCodes(playlist), contains('seg_000.ts'));
    final (segStatus, seg) = await get(Uri.parse(local).resolve('seg_000.ts').toString());
    expect(segStatus, 200);
    expect(seg, bucket.files['/reels/r1/v0/seg_000.ts']);

    // Served from disk: the bucket saw each file once.
    expect(bucket.hits['/reels/r1/v0/seg_000.ts'], 1);
    expect(bucket.hits['/reels/r1/v0/index.m3u8'], 1);
    expect(cache.hitBytes, greaterThan(0));

    // Not prefetched: fetched on demand once, then from disk.
    final seg2 = Uri.parse(local).resolve('seg_002.ts').toString();
    expect((await get(seg2)).$1, 200);
    expect((await get(seg2)).$1, 200);
    expect(bucket.hits['/reels/r1/v0/seg_002.ts'], 1);
  });

  test('range requests return the right slice', () async {
    final seg = Uri.parse(cache.playbackUrl(bucket.variant(0))!).resolve('seg_001.ts').toString();
    final (status, bytes) = await get(seg, range: 'bytes=100-199');
    expect(status, 206);
    expect(bytes, bucket.files['/reels/r1/v0/seg_001.ts']!.sublist(100, 200));
  });

  test('a missing file gives 502, not a hang', () async {
    final url = cache.playbackUrl('http://127.0.0.1:${bucket.server.port}/reels/nope/index.m3u8')!;
    expect((await get(url)).$1, 502);
  });

  test('only allowed hosts are served, and never signed URLs', () async {
    expect(cache.playbackUrl('http://example.com/reels/r1/v0/index.m3u8'), isNull);
    expect(cache.playbackUrl('${bucket.variant(0)}?token=abc'), isNull);
    final relay = 'http://127.0.0.1:${Uri.parse(cache.playbackUrl(bucket.variant(0))!).port}'
        '/h/example.com/anything';
    expect((await get(relay)).$1, 502);
  });

  test('size limit trims the least recently used files', () async {
    await cache.stop();
    cache = newCache(100000);
    await cache.start();
    await cache.prefetch(bucket.variant(0), 3); // ~120 KB
    await cache.prefetch(bucket.variant(1), 3); // ~120 KB more
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final total = dir.listSync().whereType<File>().fold<int>(0, (s, f) => s + f.lengthSync());
    expect(total, lessThanOrEqualTo(100000));
  });

  test('real converted reel plays through the cache (ffmpeg)', () async {
    final hls = await Directory.systemTemp.createTemp('reel_hls');
    // The same ladder code the Cloud Run job uses.
    final node = await Process.run('node', [
      '-e',
      '''
const {execFileSync}=require("child_process");
const L=require(process.argv[1]+"/packages/reels_worker/ladder.js");
const out=process.argv[2]; const input=out+"/in.mp4";
execFileSync("ffmpeg",["-loglevel","error","-y","-f","lavfi","-i","testsrc2=size=720x1280:rate=30:duration=6","-f","lavfi","-i","sine=duration=6","-shortest",input]);
execFileSync("ffmpeg",["-loglevel","error",...L.buildHlsArgs(input,out,L.chooseRungs(720,1280),true,30)]);
''',
      Directory.current.path,
      hls.path,
    ]);
    if (node.exitCode != 0) {
      markTestSkipped('node/ffmpeg unavailable: ${node.stderr}');
      return;
    }
    final files = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var bucketRequests = 0;
    files.listen((req) async {
      bucketRequests++;
      final f = File('${hls.path}${req.uri.path}');
      if (f.existsSync()) {
        await req.response.addStream(f.openRead());
      } else {
        req.response.statusCode = 404;
      }
      await req.response.close();
    });
    final variant = 'http://127.0.0.1:${files.port}/v0/index.m3u8';
    await cache.prefetch(variant, 1);

    Future<ProcessResult> play() => Process.run('ffmpeg', [
          '-v', 'error', '-i', cache.playbackUrl(variant)!, '-f', 'null', '-',
        ]);
    final first = await play();
    expect(first.exitCode, 0, reason: '${first.stderr}');
    final afterFirst = bucketRequests;
    // The second play comes fully from disk.
    final second = await play();
    expect(second.exitCode, 0, reason: '${second.stderr}');
    expect(bucketRequests, afterFirst);

    await files.close(force: true);
    await hls.delete(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
