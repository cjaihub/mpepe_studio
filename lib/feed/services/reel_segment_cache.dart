import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Shared disk cache for converted reels (HLS playlists and 2-second chunks),
/// served to the players through a tiny HTTP server on 127.0.0.1.
///
/// Why: media_kit (mpv) keeps nothing between players or app runs. Playing
/// through this cache means
///  * chunks fetched ahead for the next reels are read from disk on swipe,
///    so the reel starts at once;
///  * swiping back or replaying downloads nothing;
///  * one size limit covers every reel.
///
/// URL shape: `http://127.0.0.1:<port>/h/<host>/<path>` maps to
/// `https://<host>/<path>`. Keeping the path means relative chunk names
/// inside playlists resolve back through the cache on their own.
///
/// Converted reels never change once written, so files stay until the
/// size limit pushes the least recently used ones out.
class ReelSegmentCache {
  ReelSegmentCache({
    required this.maxBytes,
    required this.allowedHosts,
    Directory? directory,
    this.originScheme = 'https',
  }) : _injectedDir = directory;

  int maxBytes;

  /// Only these hosts are fetched; anything else is refused.
  Set<String> allowedHosts;

  /// `https` in the app; tests use a local http server.
  final String originScheme;
  final Directory? _injectedDir;
  Directory? _dir;
  HttpServer? _server;
  Future<void>? _starting;
  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 8)
    ..idleTimeout = const Duration(seconds: 30);

  final Map<String, Future<File?>> _inFlight = {};
  int _totalBytes = 0;
  bool _trimming = false;

  /// Smoothed download speed, in kbit/s. 0 until a chunk has been timed.
  double estimatedKbps = 0;

  /// Bytes served from disk vs fetched from the network.
  int hitBytes = 0;
  int missBytes = 0;

  bool get isRunning => _server != null;

  Future<void> start() => _starting ??= _start();

  Future<void> _start() async {
    final dir = _injectedDir ??
        Directory('${(await getApplicationCacheDirectory()).path}/reels_hls_v1');
    await dir.create(recursive: true);
    await for (final f in dir.list()) {
      if (f is! File) continue;
      if (f.path.endsWith('.part')) {
        await f.delete().catchError((_) => f);
      } else {
        _totalBytes += await f.length();
      }
    }
    _dir = dir;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handle, onError: (Object e) => debugPrint('[ReelSegmentCache] $e'));
    _server = server;
    unawaited(_trim());
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
    _starting = null;
  }

  bool _allowed(Uri uri) =>
      uri.scheme == originScheme && !uri.hasQuery && allowedHosts.contains(uri.host);

  /// URL the player should open for [url], or null when the cache is not
  /// running or [url] is not one it serves.
  String? playbackUrl(String url) {
    final server = _server;
    final uri = Uri.tryParse(url);
    if (server == null || uri == null || !_allowed(uri)) return null;
    return 'http://127.0.0.1:${server.port}/h/${uri.authority}${uri.path}';
  }

  /// Fetches (or reuses) the variant playlist [variantUrl] and its first
  /// [segments] chunks, so playback can start from disk.
  Future<bool> prefetch(String variantUrl, int segments, {bool Function()? cancelled}) async {
    if (!isRunning) return false;
    final playlist = await _textOf(variantUrl);
    if (playlist == null) return false;
    final base = Uri.parse(variantUrl);
    final chunks = playlist
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty && !l.startsWith('#'))
        .take(segments);
    for (final c in chunks) {
      if (cancelled?.call() ?? false) return false;
      if (await _ensureCached(base.resolve(c).toString()) == null) return false;
    }
    return true;
  }

  /// True when the playlist and first chunk of [variantUrl] are on disk.
  bool hasStart(String variantUrl) {
    final dir = _dir;
    if (dir == null || !_fileFor(variantUrl).existsSync()) return false;
    try {
      final text = _fileFor(variantUrl).readAsStringSync();
      final first = text
          .split('\n')
          .map((l) => l.trim())
          .firstWhere((l) => l.isNotEmpty && !l.startsWith('#'), orElse: () => '');
      if (first.isEmpty) return false;
      return _fileFor(Uri.parse(variantUrl).resolve(first).toString()).existsSync();
    } catch (_) {
      return false;
    }
  }

  /// Drops [variantUrl]'s playlist so a bad copy is fetched again.
  Future<void> evict(String variantUrl) async {
    if (_dir == null) return;
    final f = _fileFor(variantUrl);
    if (f.existsSync()) await f.delete().catchError((_) => f);
  }

  Future<String?> _textOf(String url) async {
    final f = await _ensureCached(url);
    if (f == null) return null;
    try {
      return await f.readAsString();
    } catch (_) {
      return null;
    }
  }

  File _fileFor(String origin) {
    final key = sha1.convert(utf8.encode(origin)).toString();
    return File('${_dir!.path}/$key');
  }

  /// Makes sure [origin] is on disk. Callers asking at once share one download.
  Future<File?> _ensureCached(String origin) {
    final uri = Uri.tryParse(origin);
    if (_dir == null || uri == null || !_allowed(uri)) return Future.value(null);
    final file = _fileFor(origin);
    if (file.existsSync()) {
      // Mark as recently used. Failure is harmless.
      file.setLastModified(DateTime.now()).ignore();
      return Future.value(file);
    }
    return _inFlight.putIfAbsent(origin, () async {
      try {
        return await _download(uri, file);
      } finally {
        _inFlight.remove(origin);
      }
    });
  }

  Future<File?> _download(Uri origin, File file) async {
    final part = File('${file.path}.part');
    final watch = Stopwatch()..start();
    try {
      final req = await _client.getUrl(origin);
      final res = await req.close();
      if (res.statusCode != HttpStatus.ok) {
        await res.drain<void>();
        return null;
      }
      final sink = part.openWrite();
      var bytes = 0;
      try {
        await for (final chunk in res) {
          bytes += chunk.length;
          sink.add(chunk);
        }
      } finally {
        await sink.close();
      }
      await part.rename(file.path);
      missBytes += bytes;
      _recordSpeed(bytes, watch.elapsedMicroseconds);
      _totalBytes += bytes;
      if (_totalBytes > maxBytes) unawaited(_trim());
      return file;
    } catch (e) {
      debugPrint('[ReelSegmentCache] download failed $origin ($e)');
      if (part.existsSync()) await part.delete().catchError((_) => part);
      return null;
    }
  }

  void _recordSpeed(int bytes, int micros) {
    // Small files (playlists) measure delay, not speed.
    if (bytes < 32 * 1024 || micros <= 0) return;
    final kbps = bytes * 8 / 1000 / (micros / 1e6);
    estimatedKbps = estimatedKbps == 0 ? kbps : estimatedKbps * 0.7 + kbps * 0.3;
  }

  Future<void> _trim() async {
    final dir = _dir;
    if (dir == null || _trimming || _totalBytes <= maxBytes) return;
    _trimming = true;
    try {
      final files = <File>[];
      await for (final f in dir.list()) {
        if (f is File && !f.path.endsWith('.part')) files.add(f);
      }
      final stats = <File, FileStat>{for (final f in files) f: await f.stat()};
      files.sort((a, b) => stats[a]!.modified.compareTo(stats[b]!.modified));
      // Trim to 90% so the next write does not trim again.
      final target = (maxBytes * 0.9).round();
      var total = stats.values.fold<int>(0, (s, st) => s + st.size);
      for (final f in files) {
        if (total <= target) break;
        total -= stats[f]!.size;
        await f.delete().catchError((_) => f);
      }
      _totalBytes = total;
    } finally {
      _trimming = false;
    }
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      final segs = req.uri.pathSegments;
      final isRead = req.method == 'GET' || req.method == 'HEAD';
      if (!isRead || segs.length < 3 || segs[0] != 'h') {
        res.statusCode = HttpStatus.notFound;
        await res.close();
        return;
      }
      final origin = '$originScheme://${segs[1]}/${segs.skip(2).join('/')}';
      final wasCached = _dir != null && _fileFor(origin).existsSync();
      final file = await _ensureCached(origin);
      if (file == null) {
        res.statusCode = HttpStatus.badGateway;
        await res.close();
        return;
      }
      final length = await file.length();
      if (wasCached) hitBytes += length;
      res.headers.contentType = _typeFor(origin);
      res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');

      var start = 0, end = length - 1;
      final range = req.headers.value(HttpHeaders.rangeHeader);
      final m = range == null ? null : RegExp(r'bytes=(\d*)-(\d*)').firstMatch(range);
      if (m != null) {
        if (m[1]!.isNotEmpty) start = int.parse(m[1]!);
        if (m[2]!.isNotEmpty) end = int.parse(m[2]!).clamp(0, length - 1);
        if (m[1]!.isEmpty && m[2]!.isNotEmpty) {
          start = (length - int.parse(m[2]!)).clamp(0, length);
          end = length - 1;
        }
        if (start > end || start >= length) {
          res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$length');
          await res.close();
          return;
        }
        res.statusCode = HttpStatus.partialContent;
        res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$length');
      }
      res.contentLength = end - start + 1;
      if (req.method == 'HEAD') {
        await res.close();
        return;
      }
      await res.addStream(file.openRead(start, end + 1));
      await res.close();
    } catch (_) {
      // The player closed the connection mid-file (normal on fast swipes).
      try {
        await res.close();
      } catch (_) {}
    }
  }

  ContentType _typeFor(String path) {
    if (path.endsWith('.m3u8')) return ContentType('application', 'vnd.apple.mpegurl');
    if (path.endsWith('.ts')) return ContentType('video', 'mp2t');
    if (path.endsWith('.jpg')) return ContentType('image', 'jpeg');
    return ContentType.binary;
  }
}
