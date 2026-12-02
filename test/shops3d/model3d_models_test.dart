
import 'package:flutter_test/flutter_test.dart';
import 'package:oneova/shops3d/data/three_d_service_repository.dart';
import 'package:oneova/shops3d/models/model3d_models.dart';

void main() {
  test('job parses Firestore document and maps stage label', () {
    final job = ThreeDJob.fromMap({
      'job_id': 'job_1',
      'product_id': 'p1',
      'kind': 'generate',
      'status': 'running',
      'progress': 42,
      'plan': ['ingest', 'analyze', 'generate'],
      'stage_index': 2,
    });
    expect(job.isActive, isTrue);
    expect(job.stageLabel, 'Building the 3D shape');
  });

  test('manifest picks a lighter LOD when constrained', () {
    final m = ThreeDManifest.fromMap({
      'product_id': 'p1',
      'version_id': 'ver_1',
      'status': 'published',
      'lods': [
        {'lod': 1, 'url': 'b', 'bytes': 100},
        {'lod': 0, 'url': 'a', 'bytes': 1000},
      ],
      'lighting': {'preset': 'warm', 'exposure': 1.2},
      'camera': {'theta_deg': 10, 'phi_deg': 80, 'radius_pct': 120},
    });
    expect(m.lodFor(constrained: false)!.url, 'a');
    expect(m.lodFor(constrained: true)!.url, 'b');
    expect(m.camera.orbit, '10.0deg 80.0deg 120.0%');
    expect(m.lighting.preset, 'warm');
  });

  test('failed job tells whether new photos are needed', () {
    ThreeDJob job(String code) => ThreeDJob.fromMap({
          'job_id': 'j', 'status': 'failed', 'error': {'code': code, 'message': 'x'},
        });
    expect(job('unsafe_content').needsNewPhotos, isTrue);
    expect(job('provider_error').needsNewPhotos, isFalse);
  });

  test('download URL to storage path', () {
    const url = 'https://firebasestorage.googleapis.com/v0/b/mpepe.appspot.com/o/'
        'shops%2Fu1%2Fproducts%2Fp1%2F17.png?alt=media&token=t';
    expect(ThreeDServiceRepository.storagePathFromUrl(url), 'shops/u1/products/p1/17.png');
    expect(ThreeDServiceRepository.storagePathFromUrl('https://example.com/a.png'), isNull);
  });

  test('callable errors keep the service code', () {
    final e = ThreeDApiException('quality_gate_failed', 'Not yet');
    expect(e.isConflict, isFalse);
    expect(ThreeDApiException('failed-precondition', 'x').isConflict, isTrue);
    expect(ThreeDApiException('entitlement_required', 'x').isQuotaExhausted, isTrue);
  });
}
