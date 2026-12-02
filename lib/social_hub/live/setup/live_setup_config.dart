// LIVE SETUP WIZARD — the choices the host makes before going live.
//
// Everything maps onto the Live Studio backend:
// - mode / layout → lsStart `kind` + `settings` (StudioSettings);
// - title / cover / category / audience / join requests → lsStart extras;
// - looks / lighting / beauty → LiveLooksController + live_streams/{id}.liveEffects;
// - comments → lsSetChatMode right after the start.

import 'package:flutter/material.dart';

import '../../../backend/live_studio/contracts/studio_contracts.dart';
import '../../../backend/live_studio/settings/settings_rules.dart';
import '../../../looks/models/oneova_look.dart' show BoostBeautyConfig;

/// How the live is staged. Solo and Studio share the exact same 3D Broadcast
/// Studio Stage and all studio functionalities; Solo starts focused on the host
/// with guest requests ready to open anytime.
enum LiveSetupMode {
  /// Host on the main studio stage with full studio lighting, table, and tools;
  /// guest wall seats open anytime on demand.
  solo('Solo Studio', 'Full studio stage focused on you. Open guest seats anytime.', Icons.person_rounded),

  /// Multi-panel studio: guests appear as video windows on the studio walls and
  /// viewers can request to join right away.
  studio('Multi-Guest', 'Bring guests & co-hosts onto the studio walls live.', Icons.view_quilt_rounded),

  /// Phone game in the center, host camera in a bubble.
  game('Game Live', 'Stream your game in 1080p with your camera in a bubble.', Icons.sports_esports_rounded),

  /// Shop owners: the studio stage with products from the shop on the table,
  /// the first one featured, so viewers can buy while watching.
  shop('Sell Live', 'Show products from your shop. Viewers buy while you talk.', Icons.storefront_rounded);

  const LiveSetupMode(this.label, this.blurb, this.icon);
  final String label;
  final String blurb;
  final IconData icon;

  /// Value used in links (`/live/setup?mode=`) and on scheduled lives.
  String get wire => switch (this) {
        LiveSetupMode.solo => 'solo',
        LiveSetupMode.studio => 'studio',
        LiveSetupMode.game => 'game',
        LiveSetupMode.shop => 'shop',
      };

  static LiveSetupMode fromQuery(String? q) => switch (q) {
        'studio' => LiveSetupMode.studio,
        'gaming' || 'game' => LiveSetupMode.game,
        'shop' || 'sell' => LiveSetupMode.shop,
        _ => LiveSetupMode.solo,
      };
}

/// Who can watch (`audienceMode` on the stream doc, enforced by lsToken).
enum LiveAudience {
  public('public', 'Everyone', 'Anyone on Oneova can watch.', Icons.public_rounded),
  followers('followers', 'Followers', 'Only your followers can watch.', Icons.group_rounded);

  const LiveAudience(this.wire, this.label, this.blurb, this.icon);
  final String wire;
  final String label;
  final String blurb;
  final IconData icon;
}

/// Comment rules (`lsSetChatMode`).
enum LiveChatMode {
  open('open', 'Open', 'Everyone can comment.', Icons.forum_rounded),
  slow('slow', 'Slow mode', 'Rate-limited comments.', Icons.hourglass_bottom_rounded),
  followers('followers', 'Followers', 'Only followers comment.', Icons.how_to_reg_rounded);

  const LiveChatMode(this.wire, this.label, this.blurb, this.icon);
  final String wire;
  final String label;
  final String blurb;
  final IconData icon;
}

/// Beauty levels for the live camera, all 0–1.
@immutable
class LiveBeauty {
  const LiveBeauty({
    this.smooth = 0,
    this.tone = 0,
    this.glow = 0,
    this.slim = 0,
    this.jaw = 0,
    this.nose = 0,
    this.eyes = 0,
    this.eyeLight = 0,
    this.teeth = 0,
  });

  final double smooth;
  final double tone;
  final double glow;
  final double slim;
  final double jaw;
  final double nose;
  final double eyes;
  final double eyeLight;
  final double teeth;

  static const natural = LiveBeauty(smooth: 0.42, tone: 0.28, glow: 0.32, eyeLight: 0.24);
  static const glowUp = LiveBeauty(smooth: 0.58, tone: 0.44, glow: 0.62, eyeLight: 0.42, teeth: 0.32);
  static const sculpt = LiveBeauty(smooth: 0.38, tone: 0.24, glow: 0.28, slim: 0.38, jaw: 0.32, nose: 0.22, eyes: 0.24);
  static const studio = LiveBeauty(smooth: 0.52, tone: 0.50, glow: 0.48, slim: 0.18, eyeLight: 0.38, teeth: 0.26);

  /// Named looks shown as one-tap presets.
  static const presets = <(String, IconData, LiveBeauty)>[
    ('Natural', Icons.spa_rounded, natural),
    ('Glow', Icons.wb_sunny_rounded, glowUp),
    ('Sculpt', Icons.face_retouching_natural_rounded, sculpt),
    ('Studio', Icons.light_mode_rounded, studio),
  ];

  LiveBeauty copyWith({
    double? smooth,
    double? tone,
    double? glow,
    double? slim,
    double? jaw,
    double? nose,
    double? eyes,
    double? eyeLight,
    double? teeth,
  }) =>
      LiveBeauty(
        smooth: smooth ?? this.smooth,
        tone: tone ?? this.tone,
        glow: glow ?? this.glow,
        slim: slim ?? this.slim,
        jaw: jaw ?? this.jaw,
        nose: nose ?? this.nose,
        eyes: eyes ?? this.eyes,
        eyeLight: eyeLight ?? this.eyeLight,
        teeth: teeth ?? this.teeth,
      );

  /// For the live camera's GPU processor.
  BoostBeautyConfig toBoost({bool enabled = true}) => !enabled
      ? const BoostBeautyConfig()
      : BoostBeautyConfig(
          isEnabled: true,
          smoothSkin: smooth,
          evenTone: tone,
          autoBoostLevel: glow,
          faceSlim: slim,
          jawSlim: jaw,
          noseSlim: nose,
          eyeEnlarge: eyes,
          eyeBrighten: eyeLight,
          teethWhitening: teeth,
        );

  factory LiveBeauty.fromBoost(BoostBeautyConfig b) => LiveBeauty(
        smooth: b.smoothSkin,
        tone: b.evenTone,
        glow: b.autoBoostLevel,
        slim: b.faceSlim,
        jaw: b.jawSlim,
        nose: b.noseSlim,
        eyes: b.eyeEnlarge,
        eyeLight: b.eyeBrighten,
        teeth: b.teethWhitening,
      );

  @override
  bool operator ==(Object other) =>
      other is LiveBeauty &&
      other.smooth == smooth &&
      other.tone == tone &&
      other.glow == glow &&
      other.slim == slim &&
      other.jaw == jaw &&
      other.nose == nose &&
      other.eyes == eyes &&
      other.eyeLight == eyeLight &&
      other.teeth == teeth;

  @override
  int get hashCode => Object.hash(smooth, tone, glow, slim, jaw, nose, eyes, eyeLight, teeth);
}

/// The wizard's draft, immutable.
@immutable
class LiveSetupConfig {
  const LiveSetupConfig({
    this.mode = LiveSetupMode.solo,
    this.title = '',
    this.category = 'Entertainment',
    this.gameTitle = '',
    this.coverPath,
    this.cameraOn = true,
    this.micOn = true,
    this.beautyOn = true,
    this.beauty = LiveBeauty.natural,
    this.lookId = 'neutral',
    this.lightingId = 'natural',
    this.settings = const StudioSettings(),
    this.audience = LiveAudience.public,
    this.chatMode = LiveChatMode.open,
    this.slowSeconds = 15,
    this.joinRequests = true,
    this.record = true,
    this.restream = true,
    this.landscape = false,
    this.coverUrl,
    this.scheduleId,
    this.productIds = const [],
  });

  final LiveSetupMode mode;
  final String title;
  final String category;
  final String gameTitle;

  /// Local file picked for the cover; uploaded when going live.
  final String? coverPath;
  final bool cameraOn;
  final bool micOn;
  final bool beautyOn;

  /// Beauty levels (applied while [beautyOn]).
  final LiveBeauty beauty;

  /// Active Cinema Look preset ID (`neutral`, `portrait_glow`, `golden_hour`, etc.).
  final String lookId;

  /// Active Studio Key Lighting preset ID (`natural`, `warm_ring`, `dual_neon`, etc.).
  final String lightingId;

  /// Studio look + panels (theme, guest size, speaker mode, names).
  final StudioSettings settings;
  final LiveAudience audience;
  final LiveChatMode chatMode;
  final int slowSeconds;

  /// Viewers may request to join on stage (available in both Solo Studio & Multi-Guest Studio).
  final bool joinRequests;

  /// Record the 1080p stage (no comments / likes) to the host's library.
  final bool record;

  /// Push the live to the host's enabled Live destinations (RTMP).
  final bool restream;

  /// 16:9 recording / restream frame instead of 9:16.
  final bool landscape;

  /// Cover already uploaded (from a scheduled live); used when [coverPath] is null.
  final String? coverUrl;

  /// The scheduled live this session fulfils (lsSchedule `started`).
  final String? scheduleId;

  /// Sell Live: shop products put on the live table, first one featured.
  final List<String> productIds;

  /// Both Solo Studio and Multi-Guest Studio use the full 3D Broadcast Studio stage.
  bool get multiPanel => mode != LiveSetupMode.game;
  bool get acceptsRequests => multiPanel && joinRequests;

  String get effectiveTitle {
    final t = title.trim();
    if (t.isNotEmpty) return t;
    return mode == LiveSetupMode.game && gameTitle.trim().isNotEmpty ? 'Playing ${gameTitle.trim()}' : 'Live on Oneova';
  }

  /// `settings` partial for lsStart / lsSetSettings.
  Map<String, Object?> get settingsPartial => {
        StudioSettingsKeys.theme: settings.theme.wire,
        StudioSettingsKeys.frameColor: settings.frameColor,
        StudioSettingsKeys.frameWidth: settings.frameWidth,
        StudioSettingsKeys.studioDim: settings.studioDim,
        StudioSettingsKeys.guestSize: settings.guestSize.wire,
        StudioSettingsKeys.showNames: settings.showNames,
        StudioSettingsKeys.speakerMode: (multiPanel ? settings.speakerMode : SpeakerMode.hostPinned).wire,
        StudioSettingsKeys.studioId: settings.studioId,
      };

  LiveSetupConfig copyWith({
    LiveSetupMode? mode,
    String? title,
    String? category,
    String? gameTitle,
    String? coverPath,
    bool clearCover = false,
    bool? cameraOn,
    bool? micOn,
    bool? beautyOn,
    LiveBeauty? beauty,
    String? lookId,
    String? lightingId,
    StudioSettings? settings,
    LiveAudience? audience,
    LiveChatMode? chatMode,
    int? slowSeconds,
    bool? joinRequests,
    bool? record,
    bool? restream,
    bool? landscape,
    String? coverUrl,
    String? scheduleId,
    List<String>? productIds,
  }) =>
      LiveSetupConfig(
        mode: mode ?? this.mode,
        title: title ?? this.title,
        category: category ?? this.category,
        gameTitle: gameTitle ?? this.gameTitle,
        coverPath: clearCover ? null : (coverPath ?? this.coverPath),
        cameraOn: cameraOn ?? this.cameraOn,
        micOn: micOn ?? this.micOn,
        beautyOn: beautyOn ?? this.beautyOn,
        beauty: beauty ?? this.beauty,
        lookId: lookId ?? this.lookId,
        lightingId: lightingId ?? this.lightingId,
        settings: settings ?? this.settings,
        audience: audience ?? this.audience,
        chatMode: chatMode ?? this.chatMode,
        slowSeconds: slowSeconds ?? this.slowSeconds,
        joinRequests: joinRequests ?? this.joinRequests,
        record: record ?? this.record,
        restream: restream ?? this.restream,
        landscape: landscape ?? this.landscape,
        coverUrl: coverUrl ?? this.coverUrl,
        scheduleId: scheduleId ?? this.scheduleId,
        productIds: productIds ?? this.productIds,
      );

  /// What "Go live again" remembers (no cover file, schedule or products).
  Map<String, Object?> toMemory() => {
        'mode': mode.wire,
        'title': title,
        'category': category,
        'gameTitle': gameTitle,
        'cameraOn': cameraOn,
        'micOn': micOn,
        'beautyOn': beautyOn,
        'beauty': [beauty.smooth, beauty.tone, beauty.glow, beauty.slim, beauty.jaw, beauty.nose, beauty.eyes, beauty.eyeLight, beauty.teeth],
        'lookId': lookId,
        'lightingId': lightingId,
        'audience': audience.wire,
        'chatMode': chatMode.wire,
        'slowSeconds': slowSeconds,
        'joinRequests': joinRequests,
        'record': record,
        'restream': restream,
        'landscape': landscape,
      };

  /// Restores [toMemory]; unknown or missing values keep the defaults.
  static LiveSetupConfig fromMemory(Map<String, dynamic> m, {StudioSettings? settings}) {
    const d = LiveSetupConfig();
    T pick<T>(String k, T fallback) => m[k] is T ? m[k] as T : fallback;
    final b = m['beauty'];
    double at(int i) => b is List && b.length > i && b[i] is num ? (b[i] as num).toDouble().clamp(0.0, 1.0) : 0;
    return LiveSetupConfig(
      mode: LiveSetupMode.fromQuery(pick<String?>('mode', null)),
      title: pick('title', d.title),
      category: pick('category', d.category),
      gameTitle: pick('gameTitle', d.gameTitle),
      cameraOn: pick('cameraOn', d.cameraOn),
      micOn: pick('micOn', d.micOn),
      beautyOn: pick('beautyOn', d.beautyOn),
      beauty: b is List
          ? LiveBeauty(
              smooth: at(0), tone: at(1), glow: at(2), slim: at(3), jaw: at(4), nose: at(5), eyes: at(6), eyeLight: at(7), teeth: at(8))
          : d.beauty,
      lookId: pick('lookId', d.lookId),
      lightingId: pick('lightingId', d.lightingId),
      settings: settings ?? d.settings,
      audience: LiveAudience.values.firstWhere((a) => a.wire == m['audience'], orElse: () => d.audience),
      chatMode: LiveChatMode.values.firstWhere((c) => c.wire == m['chatMode'], orElse: () => d.chatMode),
      slowSeconds: pick<num>('slowSeconds', d.slowSeconds).toInt().clamp(5, 60),
      joinRequests: pick('joinRequests', d.joinRequests),
      record: pick('record', d.record),
      restream: pick('restream', d.restream),
      landscape: pick('landscape', d.landscape),
    );
  }
}
