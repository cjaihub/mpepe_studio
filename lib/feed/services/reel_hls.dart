import 'dart:convert';

import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:flutter/foundation.dart';

/// One quality level of a converted reel (lowest first).
@immutable
class ReelHlsVariant {
  final String url; // variant playlist (…/v{i}/index.m3u8)
  final int width;
  final int height;
  final int bandwidth; // bits per second, video + audio, peak

  const ReelHlsVariant({
    required this.url,
    required this.width,
    required this.height,
    required this.bandwidth,
  });
}

/// The `hls` map the reels job writes on a post once it has been converted
/// into small 2-second chunks (functions/src/reelsHls.ts,
/// packages/reels_worker). Only the server can write it (firestore.rules).
@immutable
class ReelHls {
  final String status; // processing | ready | failed
  final List<ReelHlsVariant> variants;
  final String? posterUrl;
  final Uint8List? preview; // ~16 px JPEG, shown blurred before the cover loads
  final int firstSegmentBytes;
  final int segmentSeconds;

  const ReelHls({
    required this.status,
    this.variants = const [],
    this.posterUrl,
    this.preview,
    this.firstSegmentBytes = 0,
    this.segmentSeconds = 2,
  });

  /// Playable now. Every URL must be https on an allowed host, so a bad
  /// value can never make the app stream from somewhere unexpected.
  bool get isReady => status == 'ready' && variants.isNotEmpty;

  static ReelHls? fromMap(Object? raw, {Set<String>? allowedHosts}) {
    if (raw is! Map) return null;
    final hosts = allowedHosts ?? ReelPlaybackConfig.current.hlsHosts;
    bool ok(Object? u) {
      if (u is! String) return false;
      final uri = Uri.tryParse(u);
      return uri != null && uri.scheme == 'https' && !uri.hasQuery && hosts.contains(uri.host);
    }

    final status = raw['status'] is String ? raw['status'] as String : '';
    final variants = <ReelHlsVariant>[];
    final rawVariants = raw['variants'];
    if (rawVariants is List) {
      for (final v in rawVariants) {
        if (v is! Map || !ok(v['url'])) continue;
        variants.add(ReelHlsVariant(
          url: v['url'] as String,
          width: (v['width'] as num?)?.toInt() ?? 0,
          height: (v['height'] as num?)?.toInt() ?? 0,
          bandwidth: (v['bandwidth'] as num?)?.toInt() ?? 0,
        ));
      }
    }
    // Lowest first, whatever order the map arrived in.
    variants.sort((a, b) => a.bandwidth.compareTo(b.bandwidth));
    // A ready reel with any URL we refuse is treated as not converted, so it
    // falls back to the original MP4.
    final allVariantsOk = rawVariants is List && variants.length == rawVariants.length;

    Uint8List? preview;
    final p = raw['preview'];
    if (p is String && p.isNotEmpty && p.length < 8000) {
      try {
        preview = base64Decode(p);
      } catch (_) {}
    }
    return ReelHls(
      status: allVariantsOk ? status : 'invalid',
      variants: allVariantsOk ? variants : const [],
      posterUrl: ok(raw['posterUrl']) ? raw['posterUrl'] as String : null,
      preview: preview,
      firstSegmentBytes: (raw['firstSegmentBytes'] as num?)?.toInt() ?? 0,
      segmentSeconds: (raw['segmentSeconds'] as num?)?.toInt() ?? 2,
    );
  }
}

/// Reels playback knobs. Every value can be changed from Remote Config
/// (keys starting `reels_`) without an app update. Read once per app start.
@immutable
class ReelPlaybackConfig {
  /// Hosts reel chunks may be served from.
  final Set<String> hlsHosts;

  /// Upcoming converted reels whose first chunks are fetched ahead.
  final int hlsAheadWifi;
  final int hlsAheadCellular;

  /// Chunks (2 s each) fetched ahead per upcoming converted reel.
  final int hlsSegmentsWifi;
  final int hlsSegmentsCellular;

  /// Disk space for reel chunks, shared by every reel.
  final int hlsCacheMb;

  /// Start quality: 0 = 360p, 1 = 540p, 2 = 720p (capped to what exists).
  final int startRungWifi;
  final int startRungCellular;

  /// Not-yet-converted reels (whole MP4 files) fetched ahead.
  final int mp4HotAheadWifi;
  final int mp4HotAheadCellular;
  final int mp4DeepAheadWifi;
  final int mp4DeepAheadCellular;

  /// Turns HLS playback off in the app (falls back to MP4 everywhere).
  final bool hlsEnabled;

  const ReelPlaybackConfig({
    this.hlsHosts = const {'storage.googleapis.com'},
    this.hlsAheadWifi = 4,
    this.hlsAheadCellular = 2,
    this.hlsSegmentsWifi = 2,
    this.hlsSegmentsCellular = 1,
    this.hlsCacheMb = 300,
    this.startRungWifi = 1,
    this.startRungCellular = 0,
    this.mp4HotAheadWifi = 5,
    this.mp4HotAheadCellular = 3,
    this.mp4DeepAheadWifi = 20,
    this.mp4DeepAheadCellular = 6,
    this.hlsEnabled = true,
  });

  static const defaults = ReelPlaybackConfig();

  static ReelPlaybackConfig _current = defaults;
  static ReelPlaybackConfig get current => _current;

  @visibleForTesting
  static set current(ReelPlaybackConfig c) => _current = c;

  /// Reads the activated Remote Config values. Never throws. Does not call
  /// `setDefaults` (that would replace other features' defaults); a key
  /// that is not set in the console keeps the default here.
  static ReelPlaybackConfig loadFromRemoteConfig() {
    try {
      final rc = FirebaseRemoteConfig.instance;
      RemoteConfigValue? v(String key) {
        final value = rc.getValue(key);
        return value.source == ValueSource.valueRemote ? value : null;
      }

      int i(String key, int fallback, int lo, int hi) {
        final value = v(key);
        if (value == null) return fallback;
        return value.asInt().clamp(lo, hi);
      }

      final hostsRaw = v('reels_hls_hosts')?.asString() ?? '';
      final hosts = hostsRaw
          .split(',')
          .map((h) => h.trim().toLowerCase())
          .where((h) => h.isNotEmpty)
          .toSet();
      _current = ReelPlaybackConfig(
        hlsHosts: hosts.isEmpty ? defaults.hlsHosts : {...defaults.hlsHosts, ...hosts},
        hlsAheadWifi: i('reels_hls_ahead_wifi', defaults.hlsAheadWifi, 0, 8),
        hlsAheadCellular: i('reels_hls_ahead_cell', defaults.hlsAheadCellular, 0, 6),
        hlsSegmentsWifi: i('reels_hls_segments_wifi', defaults.hlsSegmentsWifi, 1, 5),
        hlsSegmentsCellular: i('reels_hls_segments_cell', defaults.hlsSegmentsCellular, 1, 4),
        hlsCacheMb: i('reels_hls_cache_mb', defaults.hlsCacheMb, 50, 2000),
        startRungWifi: i('reels_start_rung_wifi', defaults.startRungWifi, 0, 2),
        startRungCellular: i('reels_start_rung_cell', defaults.startRungCellular, 0, 2),
        mp4HotAheadWifi: i('reels_mp4_hot_wifi', defaults.mp4HotAheadWifi, 0, 8),
        mp4HotAheadCellular: i('reels_mp4_hot_cell', defaults.mp4HotAheadCellular, 0, 4),
        mp4DeepAheadWifi: i('reels_mp4_deep_wifi', defaults.mp4DeepAheadWifi, 0, 55),
        mp4DeepAheadCellular: i('reels_mp4_deep_cell', defaults.mp4DeepAheadCellular, 0, 18),
        hlsEnabled: v('reels_hls_enabled')?.asBool() ?? defaults.hlsEnabled,
      );
    } catch (e) {
      debugPrint('[ReelPlaybackConfig] using defaults ($e)');
    }
    return _current;
  }
}

/// Which quality to open a converted reel at.
///
/// Starts from the network type, steps down when Data saver is on or the
/// measured download speed cannot keep up, and steps up on Wi-Fi only when
/// the speed is clearly enough. The quality is fixed per reel; reels are
/// short, and fetching the exact chunks we prefetched is what makes the
/// start instant.
int chooseRungIndex({
  required List<ReelHlsVariant> variants,
  required bool cellular,
  required bool dataSaver,
  required double measuredKbps,
  ReelPlaybackConfig config = ReelPlaybackConfig.defaults,
}) {
  if (variants.isEmpty) return 0;
  final top = variants.length - 1;
  if (dataSaver) return 0;
  var rung = (cellular ? config.startRungCellular : config.startRungWifi).clamp(0, top);
  if (measuredKbps > 0) {
    // Need ~1.5x the peak rate to start fast and not stall.
    while (rung > 0 && measuredKbps < variants[rung].bandwidth / 1000 * 1.5) {
      rung--;
    }
    if (!cellular) {
      while (rung < top && measuredKbps >= variants[rung + 1].bandwidth / 1000 * 2.5) {
        rung++;
      }
    }
  }
  return rung;
}
