import 'dart:convert';
import 'dart:math' as math;

import '../models/scan_models.dart';
import '../models/shop_models.dart';

/// Pure helpers behind the buyer viewer (contract section 6). Kept free of
/// Flutter so they are cheap to unit test.

/// How a part is shown: the photo-real splat, or the mesh with AR.
enum ViewMode {
  inspect('Inspect'),
  model('3D / AR');

  const ViewMode(this.label);
  final String label;
}

/// The parts a buyer can switch between, in display order. Products that only
/// carry `model3dUrl` get one synthetic `main` part, so older listings behave
/// exactly as before.
List<ScanPart> viewerParts(ShopProduct p) {
  final own = (p.model3dUrl ?? '').startsWith('https://')
      ? ScanPart(
          id: ScanPart.mainId,
          kind: ScanPartKind.exterior,
          label: 'Outside',
          glbUrl: p.model3dUrl,
          usdzUrl: p.model3dIosUrl,
        )
      : null;
  final parts = <ScanPart>[];
  for (final s in p.scanParts) {
    if (!(s.hasMesh || s.hasSplat)) continue;
    // The scan service mirrors part `main` into model3dUrl. When they differ the
    // seller has since put another model on the product (model library, upload)
    // or removed it, so the old scan of `main` is stale.
    if (s.id == ScanPart.mainId && s.hasMesh && s.glbUrl != p.model3dUrl) {
      if (own != null) parts.add(own);
      continue;
    }
    parts.add(s);
  }
  if (parts.isNotEmpty) {
    if (own != null && !parts.any((s) => s.id == ScanPart.mainId)) parts.insert(0, own);
    return parts;
  }
  return own == null ? const [] : [own];
}

/// The part with a mesh shown in the swipe feed and the seller editor (no
/// splats there: a feed keeps to the lighter file).
ScanPart? feedPart(ShopProduct p) {
  for (final s in viewerParts(p)) {
    if (s.hasMesh) return s;
  }
  return null;
}

/// Short label for the switcher chip.
String partLabel(ScanPart part) {
  final l = part.label.trim();
  if (l.isNotEmpty) return l;
  return switch (part.kind) {
    ScanPartKind.exterior => 'Outside',
    ScanPartKind.interior => 'Inside',
    ScanPartKind.detail => 'Close-up',
  };
}

List<ViewMode> modesFor(ScanPart part) => [
      if (part.hasSplat) ViewMode.inspect,
      if (part.hasMesh) ViewMode.model,
    ];

/// Interior parts open in Inspect (first-person look-around). Others open in
/// 3D first: the mesh is the lighter download, the splat is one tap away.
ViewMode initialMode(ScanPart part) {
  if (part.kind == ScanPartKind.interior && part.hasSplat) return ViewMode.inspect;
  return part.hasMesh ? ViewMode.model : ViewMode.inspect;
}

/// "7% not filmed" when AI filled at least 5% of the surface; null otherwise.
String? notFilmedLabel(double ratio) {
  if (ratio.isNaN || ratio < 0.05) return null;
  final pct = (ratio.clamp(0, 1) * 100).round();
  return '$pct% not filmed';
}

/// A confirmed defect with its number on the model and in the Condition card.
class DefectPin {
  const DefectPin(this.number, this.defect);
  final int number;
  final ProductDefect defect;

  /// Placed on the model (valid, safe hotspot coordinates).
  bool get onModel => isSafeVec3(defect.position) && isSafeVec3(defect.normal) && isSafeId(defect.id);
}

/// Every defect a buyer may see, numbered 1..n in listing order.
List<DefectPin> numberedPins(ShopProduct p) {
  final list = p.publicDefects;
  return [for (var i = 0; i < list.length; i++) DefectPin(i + 1, list[i])];
}

/// Pins that sit on [partId] and can be drawn as hotspots.
List<DefectPin> pinsOnPart(List<DefectPin> all, String partId) =>
    [for (final d in all) if (d.defect.partId == partId && d.onModel) d];

final _vec3 = RegExp(r'^\s*-?\d{1,6}(\.\d{1,8})?(e-?\d{1,2})?(\s+-?\d{1,6}(\.\d{1,8})?(e-?\d{1,2})?){2}\s*$');
final _id = RegExp(r'^[A-Za-z0-9_-]{1,40}$');

/// Defects are seller-written, so anything that goes into the web view's HTML
/// is checked against a strict shape first.
bool isSafeVec3(String? v) => v != null && _vec3.hasMatch(v);
bool isSafeId(String v) => _id.hasMatch(v);

List<double> _parse3(String v) => v.trim().split(RegExp(r'\s+')).map(double.parse).toList();

/// `<model-viewer>` hotspot buttons for [pins] (goes into the element's slot).
String hotspotsHtml(List<DefectPin> pins) {
  final b = StringBuffer();
  for (final p in pins) {
    if (!p.onModel) continue;
    final pos = _parse3(p.defect.position!).join(' ');
    final nrm = _parse3(p.defect.normal!).join(' ');
    b.write('<button class="ov-pin" slot="hotspot-${p.defect.id}" data-id="${p.defect.id}" '
        'data-position="$pos" data-normal="$nrm" aria-label="Mark ${p.number}">${p.number}</button>');
  }
  return b.toString();
}

/// Camera orbit ("theta phi radius") looking at a pin straight along its normal.
String orbitFacing(String normal, {double radius = 0.6}) {
  final n = _parse3(normal);
  final len = math.sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]);
  if (len == 0) return '0deg 75deg ${radius}m';
  final x = n[0] / len, y = n[1] / len, z = n[2] / len;
  final theta = math.atan2(x, z) * 180 / math.pi;
  final phi = math.acos(y.clamp(-1.0, 1.0)) * 180 / math.pi;
  // Keep a little off the poles so the orbit stays stable.
  final safePhi = phi.clamp(8.0, 172.0);
  return '${theta.toStringAsFixed(1)}deg ${safePhi.toStringAsFixed(1)}deg ${radius}m';
}

/// JS that flies the `<model-viewer>` camera to [pin].
String flyToJs(DefectPin pin) {
  if (!pin.onModel) return '';
  final target = _parse3(pin.defect.position!).map((v) => '${v}m').join(' ');
  final orbit = jsonEncode(orbitFacing(pin.defect.normal!));
  return '(function(){var mv=document.querySelector("model-viewer");if(!mv)return;'
      'mv.autoRotate=false;'
      'var d=mv.getDimensions?mv.getDimensions():null;'
      'var r=d?Math.max(0.15,Math.max(d.x,d.y,d.z)*0.55):0.6;'
      'var o=$orbit.replace(/[0-9.]+m\$/,r.toFixed(3)+"m");'
      'mv.cameraTarget=${jsonEncode(target)};mv.cameraOrbit=o;mv.fieldOfView="28deg";'
      'document.querySelectorAll(".ov-pin").forEach(function(b){b.classList.toggle("on",b.dataset.id===${jsonEncode(pin.defect.id)});});'
      '})();';
}

/// Splat file type from a (possibly signed) URL.
enum SplatFormat { spz, ksplat, ply, splat }

SplatFormat? splatFormatOf(String url) {
  final path = (Uri.tryParse(url)?.path ?? url).toLowerCase();
  if (path.endsWith('.spz')) return SplatFormat.spz;
  if (path.endsWith('.ksplat')) return SplatFormat.ksplat;
  if (path.endsWith('.ply')) return SplatFormat.ply;
  if (path.endsWith('.splat')) return SplatFormat.splat;
  return null;
}
