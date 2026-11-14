/// AI 3D models for 3D Shops (`three_d_jobs`, `three_d_models`, `model3d` callable results).
library;

enum ThreeDJobStatus { queued, running, succeeded, failed, cancelled, unknown }

ThreeDJobStatus _jobStatus(String? s) => ThreeDJobStatus.values.firstWhere(
      (e) => e.name == s,
      orElse: () => ThreeDJobStatus.unknown,
    );

class ThreeDJob {
  const ThreeDJob({
    required this.jobId,
    required this.productId,
    required this.kind,
    required this.status,
    required this.progress,
    this.stage,
    this.errorMessage,
    this.errorCode,
    this.resultVersionId,
    this.tips = const [],
  });

  final String jobId;
  final String productId;
  final String kind;
  final ThreeDJobStatus status;
  final int progress;
  final String? stage;
  final String? errorMessage;
  final String? errorCode;
  final String? resultVersionId;
  final List<String> tips;

  bool get isActive => status == ThreeDJobStatus.queued || status == ThreeDJobStatus.running;

  /// Bad or unsafe media can't be retried as is; everything else resumes where it stopped.
  bool get needsNewPhotos => const {'invalid_input', 'unsafe_content'}.contains(errorCode);

  /// Parses both the API response and the Firestore `three_d_jobs` document.
  factory ThreeDJob.fromMap(Map<String, dynamic> m) {
    final plan = (m['plan'] as List?)?.cast<String>() ?? const [];
    final idx = (m['stage_index'] as num?)?.toInt() ?? 0;
    return ThreeDJob(
      jobId: m['job_id'] as String,
      productId: m['product_id'] as String? ?? '',
      kind: m['kind'] as String? ?? 'generate',
      status: _jobStatus(m['status'] as String?),
      progress: (m['progress'] as num?)?.toInt() ?? 0,
      stage: idx < plan.length ? plan[idx] : null,
      errorMessage: (m['error'] as Map?)?['message'] as String?,
      errorCode: (m['error'] as Map?)?['code'] as String?,
      resultVersionId: m['result_version_id'] as String?,
      tips: ((m['tips'] ?? (m['artifacts'] as Map?)?['tips']) as List?)?.cast<String>() ?? const [],
    );
  }

  /// Friendly, low-distraction label for the current step.
  String get stageLabel => switch (stage) {
        'ingest' => 'Checking your photos',
        'analyze' => 'Understanding the product',
        'generate' => 'Building the 3D shape',
        'repair' => 'Fixing small gaps',
        'texture' => 'Sharpening textures',
        'optimize' => 'Making it fast to load',
        'validate' => 'Quality check',
        'export' => 'Preparing AR files',
        'finalize' => 'Almost done',
        _ => status == ThreeDJobStatus.succeeded ? 'Ready' : 'Waiting to start',
      };
}

class ThreeDLod {
  const ThreeDLod({required this.lod, required this.url, required this.bytes, this.triangles});
  final int lod;
  final String url;
  final int bytes;
  final int? triangles;

  factory ThreeDLod.fromMap(Map<String, dynamic> m) => ThreeDLod(
        lod: (m['lod'] as num).toInt(),
        url: m['url'] as String,
        bytes: (m['bytes'] as num?)?.toInt() ?? 0,
        triangles: (m['triangles'] as num?)?.toInt(),
      );
}

class ThreeDLighting {
  const ThreeDLighting({
    this.preset = 'studio',
    this.exposure = 1.0,
    this.shadowIntensity = 0.6,
    this.environmentRotationDeg = 0,
  });
  final String preset;
  final double exposure;
  final double shadowIntensity;
  final double environmentRotationDeg;

  factory ThreeDLighting.fromMap(Map<String, dynamic>? m) => m == null
      ? const ThreeDLighting()
      : ThreeDLighting(
          preset: m['preset'] as String? ?? 'studio',
          exposure: (m['exposure'] as num?)?.toDouble() ?? 1.0,
          shadowIntensity: (m['shadow_intensity'] as num?)?.toDouble() ?? 0.6,
          environmentRotationDeg: (m['environment_rotation_deg'] as num?)?.toDouble() ?? 0,
        );

  Map<String, dynamic> toMap() => {
        'preset': preset,
        'exposure': exposure,
        'shadow_intensity': shadowIntensity,
        'environment_rotation_deg': environmentRotationDeg,
      };

  ThreeDLighting copyWith({String? preset, double? exposure, double? shadowIntensity}) => ThreeDLighting(
        preset: preset ?? this.preset,
        exposure: exposure ?? this.exposure,
        shadowIntensity: shadowIntensity ?? this.shadowIntensity,
        environmentRotationDeg: environmentRotationDeg,
      );
}

class ThreeDCamera {
  const ThreeDCamera({this.thetaDeg = 30, this.phiDeg = 75, this.radiusPct = 105, this.fovDeg = 30});
  final double thetaDeg;
  final double phiDeg;
  final double radiusPct;
  final double fovDeg;

  factory ThreeDCamera.fromMap(Map<String, dynamic>? m) => m == null
      ? const ThreeDCamera()
      : ThreeDCamera(
          thetaDeg: (m['theta_deg'] as num?)?.toDouble() ?? 30,
          phiDeg: (m['phi_deg'] as num?)?.toDouble() ?? 75,
          radiusPct: (m['radius_pct'] as num?)?.toDouble() ?? 105,
          fovDeg: (m['fov_deg'] as num?)?.toDouble() ?? 30,
        );

  Map<String, dynamic> toMap() =>
      {'theta_deg': thetaDeg, 'phi_deg': phiDeg, 'radius_pct': radiusPct, 'fov_deg': fovDeg};

  /// model-viewer `camera-orbit` syntax.
  String get orbit => '${thetaDeg}deg ${phiDeg}deg $radiusPct%';
  String get fov => '${fovDeg}deg';
}

class ThreeDQuality {
  const ThreeDQuality({required this.score, required this.passed, this.verdict, this.tips = const []});
  final double score;
  final bool passed;
  final String? verdict;
  final List<String> tips;

  static ThreeDQuality? fromMap(Map<String, dynamic>? m) => m == null
      ? null
      : ThreeDQuality(
          score: (m['score'] as num).toDouble(),
          passed: m['passed'] as bool? ?? false,
          verdict: m['ai_verdict'] as String?,
          tips: (m['tips'] as List?)?.cast<String>() ?? const [],
        );
}

/// What the viewer needs: LOD URLs, AR file, poster and presentation settings.
class ThreeDManifest {
  const ThreeDManifest({
    required this.productId,
    required this.versionId,
    required this.status,
    required this.lods,
    required this.lighting,
    required this.camera,
    this.usdzUrl,
    this.posterUrl,
    this.quality,
  });

  final String productId;
  final String versionId;
  final String status;
  final List<ThreeDLod> lods;
  final String? usdzUrl;
  final String? posterUrl;
  final ThreeDLighting lighting;
  final ThreeDCamera camera;
  final ThreeDQuality? quality;

  factory ThreeDManifest.fromMap(Map<String, dynamic> m) => ThreeDManifest(
        productId: m['product_id'] as String,
        versionId: m['version_id'] as String,
        status: m['status'] as String? ?? 'draft',
        lods: ((m['lods'] as List?) ?? const [])
            .map((e) => ThreeDLod.fromMap(Map<String, dynamic>.from(e as Map)))
            .toList()
          ..sort((a, b) => a.lod.compareTo(b.lod)),
        usdzUrl: (m['usdz'] as Map?)?['url'] as String?,
        posterUrl: m['poster'] as String?,
        lighting: ThreeDLighting.fromMap((m['lighting'] as Map?)?.cast<String, dynamic>()),
        camera: ThreeDCamera.fromMap((m['camera'] as Map?)?.cast<String, dynamic>()),
        quality: ThreeDQuality.fromMap((m['quality'] as Map?)?.cast<String, dynamic>()),
      );

  /// Progressive loading: phones on slow networks start with a lighter LOD.
  ThreeDLod? lodFor({required bool constrained}) {
    if (lods.isEmpty) return null;
    if (!constrained) return lods.first;
    return lods.length > 1 ? lods[1] : lods.first;
  }
}

class ThreeDVersion {
  const ThreeDVersion({
    required this.versionId,
    required this.number,
    required this.status,
    required this.source,
    required this.createdAt,
    this.note,
    this.quality,
    this.formats = const [],
  });

  final String versionId;
  final int number;
  final String status;
  final String source;
  final DateTime createdAt;
  final String? note;
  final ThreeDQuality? quality;
  final List<String> formats;

  factory ThreeDVersion.fromMap(Map<String, dynamic> m) => ThreeDVersion(
        versionId: m['version_id'] as String,
        number: (m['number'] as num).toInt(),
        status: m['status'] as String,
        source: m['source'] as String,
        createdAt: DateTime.tryParse(m['created_at'] as String? ?? '') ?? DateTime.now(),
        note: m['note'] as String?,
        quality: ThreeDQuality.fromMap((m['quality'] as Map?)?.cast<String, dynamic>()),
        formats: (m['formats'] as List?)?.cast<String>() ?? const [],
      );
}

class ThreeDEditorState {
  const ThreeDEditorState({
    required this.revision,
    required this.draft,
    required this.assets,
    required this.publishedVersionId,
    this.materialCount,
    this.activeJob,
  });

  final int revision;
  final ThreeDVersion draft;
  final ThreeDManifest assets;
  final String? publishedVersionId;
  final int? materialCount;
  final ThreeDJob? activeJob;

  bool get isDraftLive => draft.versionId == publishedVersionId;

  factory ThreeDEditorState.fromMap(Map<String, dynamic> m) {
    final active = m['active_job'] as Map?;
    return ThreeDEditorState(
      revision: (m['revision'] as num).toInt(),
      draft: ThreeDVersion.fromMap(Map<String, dynamic>.from(m['draft'] as Map)),
      assets: ThreeDManifest.fromMap(Map<String, dynamic>.from(m['assets'] as Map)),
      publishedVersionId: (m['model'] as Map?)?['published_version_id'] as String?,
      materialCount: (m['material_count'] as num?)?.toInt(),
      activeJob: active == null ? null : ThreeDJob.fromMap(Map<String, dynamic>.from(active)),
    );
  }
}

/// Result of asking the service to start work: a job, or an existing model reused at no cost.
class ThreeDTicket {
  const ThreeDTicket({required this.decision, required this.reason, this.job, this.versionId});
  final String decision;
  final String reason;
  final ThreeDJob? job;
  final String? versionId;

  factory ThreeDTicket.fromMap(Map<String, dynamic> m) => ThreeDTicket(
        decision: m['decision'] as String,
        reason: m['reason'] as String? ?? '',
        job: m['job'] == null ? null : ThreeDJob.fromMap(Map<String, dynamic>.from(m['job'] as Map)),
        versionId: m['version_id'] as String?,
      );
}

/// Error from the `model3d` / `productAi` callables. [code] is the service's own code when
/// it sent one (e.g. `quality_gate_failed`, `entitlement_required`), else the callable code.
class ThreeDApiException implements Exception {
  ThreeDApiException(this.code, this.message, [this.details = const {}]);
  final String code;
  final String message;
  final Map<String, dynamic> details;

  bool get isConflict => code == 'conflict' || code == 'failed-precondition';
  bool get isQuotaExhausted => code == 'entitlement_required' || code == 'resource-exhausted';
  bool get notAvailable => code == 'unavailable';

  @override
  String toString() => message;
}
