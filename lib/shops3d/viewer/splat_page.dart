import 'dart:convert';

import 'viewer_logic.dart';

/// Pinned, MIT-licensed renderer files. jsDelivr serves exact npm versions as
/// immutable files; bump both together and re-check on a mid-range Android.
const kSplatLibUrl = 'https://cdn.jsdelivr.net/npm/@mkkellogg/gaussian-splats-3d@0.4.7/build/gaussian-splats-3d.module.js';
const kThreeUrl = 'https://cdn.jsdelivr.net/npm/three@0.160.1/build/three.module.js';

/// Origin the page is loaded under (CDN files must allow it via CORS).
const kSplatPageBase = 'https://oneova.web.app/';

/// HTML page that renders one Gaussian splat with GaussianSplats3D and reports
/// back over the `Splat` JS channel: `{t:'progress',p}`, `{t:'load'}`,
/// `{t:'error',m}`.
///
/// * [firstPerson] — camera stands in the middle and looks around (interiors).
/// * Otherwise it frames the object and orbits it, zooming in close.
///
/// Settings favour mid-range phones: no shared memory (no cross-origin
/// isolation needed), CPU sort, half-precision covariances, no spherical
/// harmonics, progressive load so the first splats show while downloading,
/// and the pixel ratio capped at 1.5.
String splatPageHtml({
  required String url,
  required bool firstPerson,
  required String background,
  bool lowPower = true,
}) {
  final format = switch (splatFormatOf(url)) {
    SplatFormat.spz => 'Spz',
    SplatFormat.ksplat => 'KSplat',
    SplatFormat.ply => 'Ply',
    SplatFormat.splat => 'Splat',
    null => null,
  };
  final cfg = jsonEncode({
    'url': url,
    'format': format,
    'firstPerson': firstPerson,
    'lowPower': lowPower,
  }).replaceAll('<', r'\u003c');
  final imports = jsonEncode({
    'imports': {'three': kThreeUrl, '@mkkellogg/gaussian-splats-3d': kSplatLibUrl},
  });
  // `background` is built by the app from AppColors (never user text).
  return '''<!doctype html>
<html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
<style>
html,body{margin:0;height:100%;overflow:hidden;background:$background;touch-action:none;-webkit-user-select:none;user-select:none}
#v{position:fixed;inset:0}
canvas{outline:none}
</style>
<script type="importmap">$imports</script>
</head><body><div id="v"></div>
<script>
function ovPost(o){try{Splat.postMessage(JSON.stringify(o));}catch(e){}}
window.addEventListener('error',function(e){ovPost({t:'error',m:String(e.message||'error')});});
window.addEventListener('unhandledrejection',function(e){ovPost({t:'error',m:String((e.reason&&e.reason.message)||e.reason||'error')});});
setTimeout(function(){if(!window.__ovStarted)ovPost({t:'error',m:'renderer did not start'});},20000);
</script>
<script type="module">
import * as THREE from 'three';
import * as GS from '@mkkellogg/gaussian-splats-3d';
window.__ovStarted = true;
const cfg = $cfg;
const fp = cfg.firstPerson;
const root = document.getElementById('v');
const opts = {
  rootElement: root,
  cameraUp: [0, 1, 0],
  initialCameraPosition: fp ? [0, 0, 0.01] : [0, 0.4, 3],
  initialCameraLookAt: [0, 0, 0],
  sharedMemoryForWorkers: false,
  gpuAcceleratedSort: false,
  integerBasedSort: true,
  halfPrecisionCovariancesOnGPU: true,
  sphericalHarmonicsDegree: 0,
  antialiased: false,
  dynamicScene: false,
  logLevel: GS.LogLevel.None,
  sceneRevealMode: GS.SceneRevealMode.Gradual,
  splatSortDistanceMapPrecision: cfg.lowPower ? 16 : 20,
};
const viewer = new GS.Viewer(opts);
if (cfg.lowPower && viewer.renderer) viewer.renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 1.5));

function frame() {
  const mesh = viewer.splatMesh; const n = mesh ? mesh.getSplatCount() : 0;
  if (!n) return;
  // Robust bounds: sample up to 4000 centres, ignore the outer 5% (stray floaters).
  const step = Math.max(1, Math.floor(n / 4000)); const xs = [], ys = [], zs = []; const c = new THREE.Vector3();
  for (let i = 0; i < n; i += step) { mesh.getSplatCenter(i, c, true); xs.push(c.x); ys.push(c.y); zs.push(c.z); }
  const q = (a, f) => { a.sort((x, y) => x - y); return a[Math.min(a.length - 1, Math.max(0, Math.floor(a.length * f)))]; };
  const lo = new THREE.Vector3(q(xs, .05), q(ys, .05), q(zs, .05));
  const hi = new THREE.Vector3(q(xs, .95), q(ys, .95), q(zs, .95));
  const centre = lo.clone().add(hi).multiplyScalar(0.5);
  const size = Math.max(0.05, hi.clone().sub(lo).length());
  const cam = viewer.camera, ctl = viewer.controls;
  if (!cam || !ctl) return;
  if (fp) {
    cam.position.copy(centre);
    ctl.target.copy(centre).add(new THREE.Vector3(0, 0, -0.01));
    ctl.enableZoom = false; ctl.enablePan = false;
    ctl.minDistance = 0.005; ctl.maxDistance = 0.02;
    ctl.rotateSpeed = -0.35;
  } else {
    ctl.target.copy(centre);
    cam.position.copy(centre).add(new THREE.Vector3(0, size * 0.18, size * 0.95));
    ctl.enablePan = false;
    ctl.minDistance = size * 0.08; ctl.maxDistance = size * 3;
    ctl.rotateSpeed = 0.6; ctl.zoomSpeed = 0.9;
  }
  ctl.enableDamping = true; ctl.dampingFactor = 0.08;
  cam.near = Math.max(0.001, size * 0.002); cam.updateProjectionMatrix();
  ctl.update();
}

const sceneOpts = { showLoadingUI: false, progressiveLoad: true, splatAlphaRemovalThreshold: 5,
  onProgress: (p) => ovPost({ t: 'progress', p: Math.max(0, Math.min(1, (p || 0) / 100)) }) };
if (cfg.format) sceneOpts.format = GS.SceneFormat[cfg.format];
let framed = false;
viewer.start();
const poll = setInterval(() => { if (!framed && viewer.splatMesh && viewer.splatMesh.getSplatCount() > 2000) { framed = true; frame(); } }, 250);
viewer.addSplatScene(cfg.url, sceneOpts).then(() => {
  clearInterval(poll); if (!framed) frame(); ovPost({ t: 'load' });
}).catch((e) => { clearInterval(poll); ovPost({ t: 'error', m: String((e && e.message) || e) }); });
window.addEventListener('pagehide', () => { try { viewer.dispose(); } catch (e) {} });
</script></body></html>''';
}
