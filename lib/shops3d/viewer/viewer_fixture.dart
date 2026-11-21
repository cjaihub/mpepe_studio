import 'package:flutter/material.dart';

import '../../shared/theme/app_theme.dart';
import '../models/scan_models.dart';
import '../models/shop_models.dart';
import '../widgets/stage_style.dart';
import 'condition_card.dart';
import 'product_parts_viewer.dart';

/// Developer test page for the buyer viewer, using public sample files so it
/// can be checked without the 3D service. Not shown to users and never written
/// to Firestore; run it with:
///
///     flutter run -t lib/shops3d/viewer/fixture_main.dart
///
/// Samples (pinned, CORS-open):
/// * GLB/USDZ — `<model-viewer>`'s Astronaut (modelviewer.dev shared assets).
/// * Splat — Niantic's `hornedlizard.spz` sample from nianticlabs/spz (MIT).
class ViewerFixtures {
  static const glb = 'https://modelviewer.dev/shared-assets/models/Astronaut.glb';
  static const usdz = 'https://modelviewer.dev/shared-assets/models/Astronaut.usdz';
  static const poster = 'https://modelviewer.dev/assets/poster-astronaut.png';
  static const splat =
      'https://raw.githubusercontent.com/nianticlabs/spz/bf305418722bb0663a3074f3828699df44b8c1d2/samples/hornedlizard.spz';
  static const detailGlb = 'https://modelviewer.dev/shared-assets/models/Horse.glb';

  /// Several parts, a used grade and three confirmed marks (one unconfirmed,
  /// which buyers must not see).
  static ShopProduct multiPart() => const ShopProduct(
        id: 'fixture_multi',
        ownerId: 'fixture',
        name: 'Sample scan (test page)',
        price: 120,
        imageUrl: poster,
        modelSource: ModelSource.scan,
        condition: ProductCondition(
          grade: ConditionGrade.good,
          notes: 'Works well. Light marks from normal use, shown below with real photos.',
          aiChecked: true,
        ),
        scanParts: [
          ScanPart(
            id: ScanPart.mainId,
            kind: ScanPartKind.exterior,
            label: 'Outside',
            glbUrl: glb,
            usdzUrl: usdz,
            splatUrl: splat,
            posterUrl: poster,
            notFilmedRatio: 0.07,
          ),
          ScanPart(id: 'inside', kind: ScanPartKind.interior, label: 'Inside', splatUrl: splat, posterUrl: poster),
          ScanPart(id: 'detail', kind: ScanPartKind.detail, label: 'Close-up', glbUrl: detailGlb),
        ],
        defects: [
          ProductDefect(
            id: 'd_visor000001',
            kind: DefectKind.scratch,
            label: 'Scratch on the visor',
            note: 'About 2 cm, can be felt with a nail.',
            photoUrl: poster,
            partId: ScanPart.mainId,
            position: '0 1.62 0.23',
            normal: '0 0 1',
            source: 'ai',
          ),
          ProductDefect(
            id: 'd_pack0000002',
            kind: DefectKind.wear,
            label: 'Worn edge on the backpack',
            photoUrl: poster,
            partId: ScanPart.mainId,
            position: '0 1.25 -0.22',
            normal: '0 0 -1',
          ),
          ProductDefect(
            id: 'd_hidden00003',
            kind: DefectKind.dent,
            label: 'Not confirmed yet',
            photoUrl: poster,
            partId: ScanPart.mainId,
            position: '0.3 1.0 0',
            normal: '1 0 0',
            confirmed: false,
          ),
          ProductDefect(
            id: 'd_noPin000004',
            kind: DefectKind.stain,
            label: 'Small stain on the box',
            note: 'Box only, the item is clean.',
            photoUrl: poster,
            partId: ScanPart.mainId,
          ),
        ],
      );

  /// An older listing: only `model3dUrl`, no parts, no condition.
  static ShopProduct legacy() => const ShopProduct(
        id: 'fixture_legacy',
        ownerId: 'fixture',
        name: 'Older listing (test page)',
        price: 40,
        imageUrl: poster,
        model3dUrl: glb,
        model3dIosUrl: usdz,
      );

  /// Splat-only product with a broken file: should fall back to photos.
  static ShopProduct broken() => const ShopProduct(
        id: 'fixture_broken',
        ownerId: 'fixture',
        name: 'Broken file (test page)',
        price: 10,
        imageUrl: poster,
        scanParts: [
          ScanPart(id: ScanPart.mainId, kind: ScanPartKind.exterior, label: 'Outside', splatUrl: 'https://modelviewer.dev/missing.spz'),
        ],
      );
}

/// The test page: pick a sample, then use the viewer as a buyer would.
class ViewerFixtureScreen extends StatefulWidget {
  const ViewerFixtureScreen({super.key});

  @override
  State<ViewerFixtureScreen> createState() => _ViewerFixtureScreenState();
}

class _ViewerFixtureScreenState extends State<ViewerFixtureScreen> {
  int _i = 0;
  final _control = PartsViewerController();

  static final _samples = <(String, ShopProduct Function())>[
    ('Parts + marks', ViewerFixtures.multiPart),
    ('Older listing', ViewerFixtures.legacy),
    ('Broken file', ViewerFixtures.broken),
  ];

  @override
  void dispose() {
    _control.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = _samples[_i].$2();
    final style = StageStyle.of(context, const StageConfig());
    return Scaffold(
      backgroundColor: style.base,
      body: SafeArea(
        child: Column(
          children: [
            SizedBox(
              height: 40,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                children: [
                  for (var i = 0; i < _samples.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(_samples[i].$1),
                        selected: i == _i,
                        onSelected: (_) => setState(() => _i = i),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: ProductPartsViewer(key: ValueKey(p.id), product: p, style: style, controller: _control),
            ),
            if (ConditionCard.showsFor(p))
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                child: ConditionCard(product: p, style: style, onShowPin: _control.flyTo, initiallyOpen: true),
              ),
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(p.name, style: AppTypography.caption(style.fgMuted)),
            ),
          ],
        ),
      ),
    );
  }
}
