import 'package:flutter_test/flutter_test.dart';
import 'package:oneova/shops3d/models/scan_models.dart';
import 'package:oneova/shops3d/models/shop_models.dart';
import 'package:oneova/shops3d/viewer/splat_page.dart';
import 'viewer_fixture.dart';
import 'package:oneova/shops3d/viewer/viewer_logic.dart';

void main() {
  group('viewerParts', () {
    test('older listing with only model3dUrl becomes one main part', () {
      final parts = viewerParts(ViewerFixtures.legacy());
      expect(parts, hasLength(1));
      expect(parts.single.id, ScanPart.mainId);
      expect(parts.single.glbUrl, ViewerFixtures.glb);
      expect(parts.single.usdzUrl, ViewerFixtures.usdz);
      expect(modesFor(parts.single), [ViewMode.model]);
    });

    test('scan parts keep their order and drop parts with no files', () {
      const p = ShopProduct(
        id: 'p',
        ownerId: 'u',
        name: 'n',
        model3dUrl: 'https://x/a.glb',
        scanParts: [
          ScanPart(id: 'main', kind: ScanPartKind.exterior, label: 'Outside', glbUrl: 'https://x/a.glb'),
          ScanPart(id: 'empty', kind: ScanPartKind.detail, label: 'Nothing'),
          ScanPart(id: 'in', kind: ScanPartKind.interior, label: '', splatUrl: 'https://x/a.spz'),
        ],
      );
      final parts = viewerParts(p);
      expect(parts.map((e) => e.id), ['main', 'in']);
      expect(partLabel(parts[1]), 'Inside');
    });

    test('a model put on the product after the scan replaces the stale scanned main part', () {
      const p = ShopProduct(
        id: 'p',
        ownerId: 'u',
        name: 'n',
        model3dUrl: 'https://x/library.glb',
        scanParts: [
          ScanPart(id: 'main', kind: ScanPartKind.exterior, label: 'Outside', glbUrl: 'https://x/scan.glb', splatUrl: 'https://x/s.spz'),
          ScanPart(id: 'in', kind: ScanPartKind.interior, label: '', splatUrl: 'https://x/a.spz'),
        ],
      );
      final parts = viewerParts(p);
      expect(parts.map((e) => e.id), ['main', 'in']);
      expect(parts.first.glbUrl, 'https://x/library.glb');
      expect(parts.first.hasSplat, isFalse);
    });

    test('model removed after the scan: the scanned main part is dropped, other parts stay', () {
      const p = ShopProduct(
        id: 'p',
        ownerId: 'u',
        name: 'n',
        scanParts: [
          ScanPart(id: 'main', kind: ScanPartKind.exterior, label: 'Outside', glbUrl: 'https://x/scan.glb'),
          ScanPart(id: 'in', kind: ScanPartKind.interior, label: '', splatUrl: 'https://x/a.spz'),
        ],
      );
      expect(viewerParts(p).map((e) => e.id), ['in']);
    });

    test('no 3D at all gives no parts', () {
      expect(viewerParts(const ShopProduct(id: 'p', ownerId: 'u', name: 'n')), isEmpty);
    });
  });

  group('modes', () {
    test('interiors open in Inspect, exteriors in 3D when there is a mesh', () {
      final parts = viewerParts(ViewerFixtures.multiPart());
      expect(initialMode(parts[0]), ViewMode.model);
      expect(modesFor(parts[0]), [ViewMode.inspect, ViewMode.model]);
      expect(initialMode(parts[1]), ViewMode.inspect);
      expect(modesFor(parts[1]), [ViewMode.inspect]);
      expect(initialMode(parts[2]), ViewMode.model);
    });

    test('splat-only exterior opens in Inspect', () {
      const part = ScanPart(id: 'm', kind: ScanPartKind.exterior, label: '', splatUrl: 'https://x/s.ksplat');
      expect(initialMode(part), ViewMode.inspect);
    });
  });

  test('not filmed label from 5%', () {
    expect(notFilmedLabel(0), isNull);
    expect(notFilmedLabel(0.049), isNull);
    expect(notFilmedLabel(0.05), '5% not filmed');
    expect(notFilmedLabel(0.074), '7% not filmed');
    expect(notFilmedLabel(3), '100% not filmed');
    expect(notFilmedLabel(double.nan), isNull);
  });

  group('pins', () {
    test('only confirmed defects with a photo are numbered', () {
      final pins = numberedPins(ViewerFixtures.multiPart());
      expect(pins.map((e) => e.number), [1, 2, 3]);
      expect(pins.map((e) => e.defect.id), isNot(contains('d_hidden00003')));
      expect(pins[2].onModel, isFalse, reason: 'no position: listed, not pinned');
      expect(pinsOnPart(pins, 'main').map((e) => e.number), [1, 2]);
      expect(pinsOnPart(pins, 'inside'), isEmpty);
    });

    test('hotspot HTML is built only from safe values', () {
      const bad = ProductDefect(
        id: 'd_x"><script>',
        kind: DefectKind.dent,
        label: 'x',
        photoUrl: 'https://x/p.jpg',
        partId: 'main',
        position: '0 0 0',
        normal: '0 0 1',
      );
      const badPos = ProductDefect(
        id: 'd_ok',
        kind: DefectKind.dent,
        label: 'x',
        photoUrl: 'https://x/p.jpg',
        partId: 'main',
        position: '0 0 0" onload="alert(1)',
        normal: '0 0 1',
      );
      expect(const DefectPin(1, bad).onModel, isFalse);
      expect(const DefectPin(2, badPos).onModel, isFalse);
      expect(hotspotsHtml(const [DefectPin(1, bad), DefectPin(2, badPos)]), isEmpty);

      final html = hotspotsHtml(numberedPins(ViewerFixtures.multiPart()));
      expect(html, contains('slot="hotspot-d_visor000001"'));
      expect(html, contains('data-position="0.0 1.62 0.23"'));
      expect(html, contains('>1</button>'));
      expect(html, isNot(contains('d_noPin000004')));
    });

    test('camera faces the pin along its normal', () {
      expect(orbitFacing('0 0 1'), startsWith('0.0deg 90.0deg'));
      expect(orbitFacing('1 0 0'), startsWith('90.0deg 90.0deg'));
      expect(orbitFacing('0 1 0'), startsWith('0.0deg 8.0deg'), reason: 'kept off the pole');
      final js = flyToJs(numberedPins(ViewerFixtures.multiPart()).first);
      expect(js, contains('mv.cameraTarget="0.0m 1.62m 0.23m"'));
    });
  });

  group('splat page', () {
    test('format comes from the path, not the signed query', () {
      expect(splatFormatOf('https://cdn/x/scene.spz?X-Goog-Signature=abc'), SplatFormat.spz);
      expect(splatFormatOf('https://cdn/x/scene.KSPLAT'), SplatFormat.ksplat);
      expect(splatFormatOf('https://cdn/x/scene.ply'), SplatFormat.ply);
      expect(splatFormatOf('https://cdn/x/scene.bin'), isNull);
    });

    test('pinned renderer versions and no way to break out of the script', () {
      final html = splatPageHtml(url: 'https://x/a.spz?q=</script><b>', firstPerson: true, background: '#ffffff');
      expect(html, contains('gaussian-splats-3d@0.4.7'));
      expect(html, contains('three@0.160.1'));
      expect(html, contains('"format":"Spz"'));
      expect(html, contains('"firstPerson":true'));
      expect(html, contains('sharedMemoryForWorkers: false'));
      expect(html, isNot(contains('</script><b>')));
    });
  });
}
