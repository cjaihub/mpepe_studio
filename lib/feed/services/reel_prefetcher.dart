import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../backend/social/models/content.dart';
import '../../providers/settings_provider.dart';
import 'reel_hls.dart';
import 'reel_segment_cache.dart';

final reelPrefetcherProvider = Provider<ReelPrefetcher>((ref) {
  final p = ReelPrefetcher(config: ReelPlaybackConfig.loadFromRemoteConfig());
  // Settings > Reels & Playback > Data saver, live.
  ref.listen<AsyncValue<Map<String, dynamic>>>(settingsProvider, (_, next) {
    final playback = next.value?['playback'];
    p.dataSaver = playback is Map && playback['dataSaver'] == true;
  }, fireImmediately: true);
  ref.onDispose(p.dispose);
  return p;
});

enum _JobPriority {
  immediateThumb, // Covers for current..current+8
  hotVideo, // First chunks of converted reels, or whole MP4s, just ahead
  windowThumb, // Covers for current+9..current+windowSize (60 shorts)
  deepVideo, // Whole MP4s of not-yet-converted reels further ahead
}

/// Fetches what the next reels need before the user swipes to them.
///
/// 1. **Covers**: the next [windowSize] (60) reels' covers, so fast flings
///    never hit an empty cover (only the next 8 when Data saver is on).
/// 2. **Converted reels** ([Content.hasHls]): only the first 1-2 chunks
///    (2 s each) of the next few reels, at the quality they will play at,
///    into [ReelSegmentCache]. That is enough for an instant start and costs
///    a fraction of a whole file.
/// 3. **Not-yet-converted reels**: whole MP4 files, as before, but fewer
///    ahead. All depths come from [ReelPlaybackConfig] (Remote Config).
/// 4. **Active-Playback Anti-Starvation**:
///    - When the active reel reports buffering via [setActiveReelBuffering],
///      deep background downloads pause launching new transfers so 100% of
///      bandwidth serves the on-screen reel, then automatically resume.
/// 3. **Warm Disk-Cache Indexing & Corruption Guard**:
///    - Indexes already-cached disk files into [_readyVideos] immediately on
///      window update so cached reels play from disk even after cold launch,
///      and evicts zero-byte/corrupt files on playback error.
class ReelPrefetcher {
  static const int windowSize = 60;
  static const int immediateThumbsAhead = 8;

  static const int maxHotConcurrentWifi = 3;
  static const int maxHotConcurrentCellular = 2;
  static const int maxDeepConcurrent = 1;

  static final CacheManager defaultVideoCache = CacheManager(Config(
    'oneova_reel_videos_v1',
    stalePeriod: const Duration(days: 3),
    maxNrOfCacheObjects: 120,
  ));

  static final CacheManager defaultThumbCache = CacheManager(Config(
    'oneova_reel_thumbs_v1',
    stalePeriod: const Duration(days: 7),
    maxNrOfCacheObjects: 600,
  ));

  /// Shared thumbnail cache used by `CachedNetworkImageProvider` on the feed.
  static CacheManager get thumbCache => defaultThumbCache;
  static CacheManager get videoCache => defaultVideoCache;

  final BaseCacheManager _videoCache;
  final BaseCacheManager _thumbCache;

  final ReelPlaybackConfig _config;
  final ReelSegmentCache _segments;

  /// Chosen chunk playlist per converted reel, so the prefetch and the
  /// player ask for the same chunks.
  final Map<String, String> _hlsChoice = {};
  final Set<String> _hlsFailed = {};
  final Set<String> _hlsDone = {};
  bool _dataSaver = false;
  List<Content>? _lastFeed;
  int _lastIndex = 0;

  final Map<String, String> _readyVideos = {};
  final Set<String> _thumbsDone = {};
  final Set<String> _indexedCheckInFlight = {};
  final List<_Job> _queue = [];
  final Map<String, _JobPriority> _inFlight = {};
  Set<String> _wanted = {};

  bool _cellular = false;
  bool _offline = false;
  bool _activeReelBuffering = false;
  bool _disposed = false;
  StreamSubscription<List<ConnectivityResult>>? _netSub;

  /// Reactive count of locally ready videos for diagnostics/tests.
  final ValueNotifier<int> readyVideoCountNotifier = ValueNotifier<int>(0);

  ReelPrefetcher({
    BaseCacheManager? customVideoCache,
    BaseCacheManager? customThumbCache,
    bool monitorConnectivity = true,
    ReelPlaybackConfig? config,
    ReelSegmentCache? segmentCache,
  })  : _videoCache = customVideoCache ?? defaultVideoCache,
        _thumbCache = customThumbCache ?? defaultThumbCache,
        _config = config ?? ReelPlaybackConfig.current,
        _segments = segmentCache ??
            ReelSegmentCache(
              maxBytes: (config ?? ReelPlaybackConfig.current).hlsCacheMb * 1024 * 1024,
              allowedHosts: (config ?? ReelPlaybackConfig.current).hlsHosts,
            ) {
    if (monitorConnectivity) {
      _netSub = Connectivity().onConnectivityChanged.listen(_onNetwork, onError: (_) {});
      Connectivity().checkConnectivity().then(_onNetwork, onError: (_) {});
    }
    if (segmentCache == null && monitorConnectivity && _config.hlsEnabled) {
      _segments.start().then((_) => _reapply(), onError: (Object e) {
        debugPrint('[ReelPrefetcher] chunk cache could not start: $e');
      });
    }
  }

  ReelSegmentCache get segmentCache => _segments;
  bool get isCellular => _cellular;
  bool get dataSaver => _dataSaver;

  /// Data saver (Settings > Reels & Playback): lowest quality, one chunk of
  /// the next reel only, no whole-file downloads further ahead.
  set dataSaver(bool on) {
    if (_dataSaver == on) return;
    _dataSaver = on;
    _hlsChoice.clear();
    _reapply();
  }

  void _reapply() {
    final feed = _lastFeed;
    if (feed != null && !_disposed) update(feed, _lastIndex);
  }

  /// The chunk playlist [c] plays from, or null to play its MP4. Chosen once
  /// per reel from network type, Data saver and measured speed.
  String? hlsVariantFor(Content c) {
    if (!_config.hlsEnabled || !c.hasHls || _hlsFailed.contains(c.id)) return null;
    final hit = _hlsChoice[c.id];
    if (hit != null) return hit;
    final variants = c.hls!.variants;
    final i = chooseRungIndex(
      variants: variants,
      cellular: _cellular,
      dataSaver: _dataSaver,
      measuredKbps: _segments.estimatedKbps,
      config: _config,
    );
    if (_hlsChoice.length >= 400) _hlsChoice.remove(_hlsChoice.keys.first);
    return _hlsChoice[c.id] = variants[i].url;
  }

  /// Local address the player should open for a converted reel, or null
  /// when it should play the MP4 (not converted, cache not running yet, or
  /// chunk playback failed for it earlier).
  String? hlsPlaybackUrl(Content c) {
    final variant = hlsVariantFor(c);
    return variant == null ? null : _segments.playbackUrl(variant);
  }

  /// The reel keeps stalling: the next lower quality's local address, or
  /// null when it already plays the lowest one.
  String? lowerHlsPlaybackUrl(Content c) {
    final current = _hlsChoice[c.id];
    final variants = c.hls?.variants ?? const <ReelHlsVariant>[];
    final i = variants.indexWhere((v) => v.url == current);
    if (i <= 0) return null;
    final lower = variants[i - 1].url;
    _hlsChoice[c.id] = lower;
    return _segments.playbackUrl(lower);
  }

  /// Chunk playback failed for [contentId]: play its MP4 from now on.
  void markHlsFailed(String contentId) {
    _hlsFailed.add(contentId);
    final variant = _hlsChoice.remove(contentId);
    if (variant != null) unawaited(_segments.evict(variant));
  }

  bool _playsHls(Content c) => _segments.isRunning && hlsVariantFor(c) != null;

  void _onNetwork(List<ConnectivityResult> r) {
    if (_disposed) return;
    _offline = r.isEmpty || r.every((c) => c == ConnectivityResult.none);
    final wasCellular = _cellular;
    _cellular = !_offline &&
        !r.contains(ConnectivityResult.wifi) &&
        !r.contains(ConnectivityResult.ethernet);
    if (wasCellular != _cellular) {
      // New network: pick qualities again for reels not yet opened.
      _hlsChoice.clear();
      _reapply();
      return;
    }
    if (!_offline) _pump();
  }

  @visibleForTesting
  void setNetworkStateForTest({required bool cellular, required bool offline}) {
    _cellular = cellular;
    _offline = offline;
    if (!_offline) _pump();
  }

  /// Called by [VideoPlaybackManager] so background preloading yields bandwidth
  /// whenever the currently visible reel is opening or buffering.
  void setActiveReelBuffering(bool buffering) {
    if (_activeReelBuffering == buffering) return;
    _activeReelBuffering = buffering;
    if (!buffering && !_offline && !_disposed) {
      _pump();
    }
  }

  int get queuedJobCount => _queue.length;
  int get readyVideoCount => _readyVideos.length;

  /// Synchronous lookup of a verified local video file path if already ready.
  String? localVideoFor(String url) {
    final path = _readyVideos[url];
    if (path == null) return null;
    return path;
  }

  /// Resolves a local cached file if already on disk (even before background
  /// queue reaches it), falling back to the remote [url] without blocking UI.
  Future<String> resolvePlayableSource(String url) async {
    if (!prefetchableVideo(url)) return url;
    final mem = _readyVideos[url];
    if (mem != null) {
      final f = File(mem);
      if (f.existsSync() && f.lengthSync() > 0) return mem;
      _readyVideos.remove(url);
      readyVideoCountNotifier.value = _readyVideos.length;
    }
    try {
      final cached = await _videoCache
          .getFileFromCache(url)
          .timeout(const Duration(milliseconds: 120), onTimeout: () => null);
      if (cached != null && await cached.file.exists() && await cached.file.length() > 0) {
        _readyVideos[url] = cached.file.path;
        readyVideoCountNotifier.value = _readyVideos.length;
        return cached.file.path;
      }
    } catch (_) {}
    return url;
  }

  /// Evicts a corrupt or truncated local video cache entry so playback can
  /// immediately fall back to streaming from the network.
  Future<void> evictCorruptVideo(String url) async {
    _readyVideos.remove(url);
    readyVideoCountNotifier.value = _readyVideos.length;
    try {
      await _videoCache.removeFile(url);
    } catch (_) {}
  }

  static bool prefetchableVideo(String url) =>
      url.startsWith('http') && !url.contains('.m3u8') && !url.contains('.mpd');

  /// Re-targets the 60-short rolling window around [index] (the reel on screen).
  void update(List<Content> feed, int index) {
    if (_disposed || feed.isEmpty || index < 0 || index >= feed.length) return;
    _lastFeed = feed;
    _lastIndex = index;

    final cfg = _config;
    final hotAhead = _dataSaver ? 1 : (_cellular ? cfg.mp4HotAheadCellular : cfg.mp4HotAheadWifi);
    final deepAhead = _dataSaver ? 0 : (_cellular ? cfg.mp4DeepAheadCellular : cfg.mp4DeepAheadWifi);
    final hlsAhead = _dataSaver ? 1 : (_cellular ? cfg.hlsAheadCellular : cfg.hlsAheadWifi);
    final hlsSegments =
        _dataSaver ? 1 : (_cellular ? cfg.hlsSegmentsCellular : cfg.hlsSegmentsWifi);
    final end = (index + 1 + (_dataSaver ? immediateThumbsAhead : windowSize)).clamp(0, feed.length);

    // Pre-index any already-cached disk videos for the active + upcoming window
    unawaited(_indexCachedWindow(feed, index, end));

    final jobs = <_Job>[];
    final wanted = <String>{};

    void enqueue(String url, {required bool video, required _JobPriority priority}) {
      if (!wanted.add(url)) return;
      if (_inFlight.containsKey(url)) return;
      jobs.add(_Job(url, video: video, priority: priority));
    }

    void enqueueHls(String variant) {
      final key = 'hls:$hlsSegments:$variant';
      if (_hlsDone.contains(key) || !wanted.add(key)) return;
      if (_inFlight.containsKey(key)) return;
      jobs.add(_Job(key,
          video: false, priority: _JobPriority.hotVideo, hlsVariant: variant, segments: hlsSegments));
    }

    // Tier 0: Immediate cover thumbnails (current .. current + 8)
    final immEnd = (index + 1 + immediateThumbsAhead).clamp(0, end);
    for (var i = index; i < immEnd; i++) {
      final c = feed[i];
      if (c.isPhotoOrCarousel && c.mediaUrls.isNotEmpty) {
        for (final imgUrl in c.mediaUrls) {
          if (imgUrl.startsWith('http') && !_thumbsDone.contains(imgUrl)) {
            enqueue(imgUrl, video: false, priority: _JobPriority.immediateThumb);
          }
        }
      } else {
        final thumb = c.isPhotoOrCarousel ? c.mediaUrl : c.mediaMetadata.thumbnailUrl;
        if (thumb != null && thumb.startsWith('http') && !_thumbsDone.contains(thumb)) {
          enqueue(thumb, video: false, priority: _JobPriority.immediateThumb);
        }
      }
    }

    // Tier 1: first chunks of converted reels, whole MP4s of the others.
    final hotEnd = (index + 1 + hotAhead).clamp(0, feed.length);
    final hlsEnd = (index + 1 + hlsAhead).clamp(0, feed.length);
    final tierEnd = hotEnd > hlsEnd ? hotEnd : hlsEnd;
    for (var i = index + 1; i < tierEnd; i++) {
      final c = feed[i];
      if (c.isPhotoOrCarousel) continue;
      if (_playsHls(c)) {
        if (i < hlsEnd) enqueueHls(hlsVariantFor(c)!);
        continue;
      }
      if (i >= hotEnd || !prefetchableVideo(c.mediaUrl)) continue;
      if (_readyVideos.containsKey(c.mediaUrl)) continue;
      enqueue(c.mediaUrl, video: true, priority: _JobPriority.hotVideo);
    }

    // Tier 2: Remaining covers across the 60-short horizon
    for (var i = immEnd; i < (_dataSaver ? immEnd : end); i++) {
      final c = feed[i];
      if (c.isPhotoOrCarousel && c.mediaUrls.isNotEmpty) {
        for (final imgUrl in c.mediaUrls) {
          if (imgUrl.startsWith('http') && !_thumbsDone.contains(imgUrl)) {
            enqueue(imgUrl, video: false, priority: _JobPriority.windowThumb);
          }
        }
      } else {
        final thumb = c.isPhotoOrCarousel ? c.mediaUrl : c.mediaMetadata.thumbnailUrl;
        if (thumb != null && thumb.startsWith('http') && !_thumbsDone.contains(thumb)) {
          enqueue(thumb, video: false, priority: _JobPriority.windowThumb);
        }
      }
    }

    // Tier 3: whole MP4s of not-yet-converted reels further ahead.
    final deepEnd = (index + 1 + deepAhead).clamp(0, feed.length);
    for (var i = hotEnd; i < deepEnd; i++) {
      final c = feed[i];
      if (c.isPhotoOrCarousel || !prefetchableVideo(c.mediaUrl) || _playsHls(c)) continue;
      if (_readyVideos.containsKey(c.mediaUrl)) continue;
      enqueue(c.mediaUrl, video: true, priority: _JobPriority.deepVideo);
    }

    // Keep in-flight URLs that are still within the window as wanted
    for (final activeUrl in _inFlight.keys) {
      // Allow already-started hot jobs to complete cleanly
      if (_inFlight[activeUrl] == _JobPriority.hotVideo ||
          _inFlight[activeUrl] == _JobPriority.immediateThumb) {
        wanted.add(activeUrl);
      }
    }

    _wanted = wanted;
    _queue
      ..clear()
      ..addAll(jobs);
    _pump();
  }

  Future<void> _indexCachedWindow(List<Content> feed, int start, int end) async {
    for (var i = start; i < end; i++) {
      if (_disposed) return;
      final c = feed[i];
      if (c.isPhotoOrCarousel || !prefetchableVideo(c.mediaUrl) || _playsHls(c)) continue;
      final url = c.mediaUrl;
      if (_readyVideos.containsKey(url) || !_indexedCheckInFlight.add(url)) continue;
      try {
        final info = await _videoCache.getFileFromCache(url);
        if (info != null && await info.file.exists() && await info.file.length() > 0) {
          _readyVideos[url] = info.file.path;
          readyVideoCountNotifier.value = _readyVideos.length;
        }
      } catch (_) {
      } finally {
        _indexedCheckInFlight.remove(url);
      }
    }
  }

  void _pump() {
    if (_offline || _disposed || _queue.isEmpty) return;

    final maxTotal = _activeReelBuffering
        ? 1
        : (_cellular ? maxHotConcurrentCellular : maxHotConcurrentWifi);

    var cursor = 0;
    while (_inFlight.length < maxTotal && cursor < _queue.length) {
      final job = _queue[cursor];

      if (!_wanted.contains(job.url) ||
          _inFlight.containsKey(job.url) ||
          (job.video && _readyVideos.containsKey(job.url)) ||
          (job.hlsVariant != null && _hlsDone.contains(job.url)) ||
          (!job.video && job.hlsVariant == null && _thumbsDone.contains(job.url))) {
        _queue.removeAt(cursor);
        continue;
      }

      // Anti-starvation: while the active reel is buffering, hold back deep
      // background jobs so on-screen playback starts with zero lag.
      if (_activeReelBuffering &&
          (job.priority == _JobPriority.deepVideo || job.priority == _JobPriority.windowThumb)) {
        cursor++;
        continue;
      }

      // Limit deep background video downloads to [maxDeepConcurrent] at a time
      // so hot cover/video slots remain open if the user swipes suddenly.
      if (job.priority == _JobPriority.deepVideo) {
        final deepRunning = _inFlight.values.where((p) => p == _JobPriority.deepVideo).length;
        if (deepRunning >= maxDeepConcurrent) {
          cursor++;
          continue;
        }
      }

      _queue.removeAt(cursor);
      _inFlight[job.url] = job.priority;
      unawaited(_run(job).whenComplete(() {
        _inFlight.remove(job.url);
        if (_disposed) return;
        if (job.priority == _JobPriority.deepVideo) {
          // Small frame-friendly yield between background video downloads
          Future.delayed(const Duration(milliseconds: 25), _pump);
        } else {
          _pump();
        }
      }));
    }
  }

  Future<void> _run(_Job job) async {
    final variant = job.hlsVariant;
    if (variant != null) {
      try {
        final ok = await _segments.prefetch(
          variant,
          job.segments,
          cancelled: () => _disposed || !_wanted.contains(job.url),
        );
        if (ok && !_disposed) _hlsDone.add(job.url);
      } catch (e) {
        debugPrint('[ReelPrefetcher] chunks failed: $e');
      }
      return;
    }
    final cache = job.video ? _videoCache : _thumbCache;
    try {
      final cached = await cache.getFileFromCache(job.url);
      if (_disposed || !_wanted.contains(job.url)) return;
      final fileInfo = cached ?? await cache.downloadFile(job.url);
      if (_disposed) return;
      if (job.video) {
        if (await fileInfo.file.exists() && await fileInfo.file.length() > 0) {
          _readyVideos[job.url] = fileInfo.file.path;
          readyVideoCountNotifier.value = _readyVideos.length;
        }
      } else {
        _thumbsDone.add(job.url);
      }
    } catch (e) {
      debugPrint('[ReelPrefetcher] ${job.video ? 'video' : 'thumb'} failed: $e');
    }
  }

  void dispose() {
    _disposed = true;
    _netSub?.cancel();
    unawaited(_segments.stop());
    _queue.clear();
    readyVideoCountNotifier.dispose();
  }
}

class _Job {
  final String url;
  final bool video;
  final _JobPriority priority;

  /// Set for converted reels: fetch this playlist's first [segments] chunks.
  final String? hlsVariant;
  final int segments;
  const _Job(this.url,
      {required this.video, required this.priority, this.hlsVariant, this.segments = 0});
}
