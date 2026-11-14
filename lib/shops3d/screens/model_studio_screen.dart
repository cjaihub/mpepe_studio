import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:model_viewer_plus/model_viewer_plus.dart';

import '../data/model3d_repository.dart';
import '../data/shop3d_repository.dart';
import '../models/model3d_models.dart';

/// `/shops/product/model?id=` — review, adjust and publish the AI-made 3D model of a product.
/// Publishing sets the product's model3dUrl, so the shop, feed and AR use it right away.
final _editorProvider = FutureProvider.autoDispose.family<ThreeDEditorState, String>(
  (ref, productId) => ref.watch(model3dRepositoryProvider).openEditor(productId),
);

/// One model in focus, a single tool panel below it.
class ModelStudioScreen extends ConsumerStatefulWidget {
  const ModelStudioScreen({super.key, required this.productId});
  final String productId;

  @override
  ConsumerState<ModelStudioScreen> createState() => _ModelStudioScreenState();
}

class _ModelStudioScreenState extends ConsumerState<ModelStudioScreen> {
  int _tab = 0;
  bool _busy = false;
  ThreeDLighting? _lighting;
  ThreeDCamera? _camera;
  ThreeDManifest? _preview;

  String get _pid => widget.productId;

  Future<void> _run(Future<void> Function(ThreeDEditorState s) action, ThreeDEditorState s,
      {String? done}) async {
    setState(() => _busy = true);
    try {
      await action(s);
      ref.invalidate(_editorProvider(_pid));
      if (done != null && mounted) _toast(done);
    } on ThreeDApiException catch (e) {
      if (e.isConflict && e.code == 'conflict') ref.invalidate(_editorProvider(_pid));
      if (mounted) _toast(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(_editorProvider(_pid));
    return Scaffold(
      appBar: AppBar(
        title: const Text('3D model studio'),
        actions: [
          async.maybeWhen(
            data: (s) => TextButton(
              onPressed: _busy || s.isDraftLive
                  ? null
                  : () => _run((s) async {
                        await ref.read(model3dRepositoryProvider).publish(_pid, s.revision);
                      }, s, done: 'Published — buyers can now view it in 3D'),
              child: Text(s.isDraftLive ? 'Live' : 'Publish'),
            ),
            orElse: () => const SizedBox.shrink(),
          ),
        ],
      ),
      body: async.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text(e.toString())),
        data: (s) => Column(children: [
          if (_busy) const LinearProgressIndicator(minHeight: 2),
          if (s.draft.quality != null && !s.draft.quality!.passed) _QualityBanner(quality: s.draft.quality!),
          if (s.activeJob != null) _JobBanner(jobId: s.activeJob!.jobId, onDone: () => ref.invalidate(_editorProvider(_pid))),
          Expanded(
            child: _StudioModelView(
              manifest: _preview ?? s.assets,
              lighting: _lighting ?? s.assets.lighting,
              camera: _camera ?? s.assets.camera,
              autoRotate: false,
            ),
          ),
          NavigationBar(
            selectedIndex: _tab,
            onDestinationSelected: (i) => setState(() => _tab = i),
            destinations: const [
              NavigationDestination(icon: Icon(Icons.wb_sunny_outlined), label: 'Light'),
              NavigationDestination(icon: Icon(Icons.threesixty), label: 'Angle'),
              NavigationDestination(icon: Icon(Icons.palette_outlined), label: 'Material'),
              NavigationDestination(icon: Icon(Icons.auto_awesome_outlined), label: 'AI'),
              NavigationDestination(icon: Icon(Icons.history), label: 'Versions'),
            ],
          ),
          SizedBox(height: 210, child: _panel(s)),
        ]),
      ),
    );
  }

  Widget _panel(ThreeDEditorState s) {
    final api = ref.read(model3dRepositoryProvider);
    switch (_tab) {
      case 0:
        final l = _lighting ?? s.assets.lighting;
        return ListView(padding: const EdgeInsets.all(16), children: [
          Wrap(spacing: 8, children: [
            for (final p in const ['studio', 'neutral', 'outdoor', 'warm', 'night'])
              ChoiceChip(label: Text(p), selected: l.preset == p,
                  onSelected: (_) => setState(() => _lighting = l.copyWith(preset: p))),
          ]),
          _slider('Brightness', l.exposure, 0.3, 2.5, (v) => setState(() => _lighting = l.copyWith(exposure: v))),
          _slider('Shadow', l.shadowIntensity, 0, 1, (v) => setState(() => _lighting = l.copyWith(shadowIntensity: v))),
          FilledButton(
            onPressed: _busy || _lighting == null
                ? null
                : () => _run((s) => api.saveLighting(_pid, s.revision, _lighting!), s, done: 'Lighting saved'),
            child: const Text('Save lighting'),
          ),
        ]);
      case 1:
        final c = _camera ?? s.assets.camera;
        ThreeDCamera upd({double? t, double? p, double? r}) => ThreeDCamera(
            thetaDeg: t ?? c.thetaDeg, phiDeg: p ?? c.phiDeg, radiusPct: r ?? c.radiusPct, fovDeg: c.fovDeg);
        return ListView(padding: const EdgeInsets.all(16), children: [
          _slider('Turn', c.thetaDeg, -180, 180, (v) => setState(() => _camera = upd(t: v))),
          _slider('Tilt', c.phiDeg, 10, 170, (v) => setState(() => _camera = upd(p: v))),
          _slider('Distance', c.radiusPct, 50, 250, (v) => setState(() => _camera = upd(r: v))),
          FilledButton(
            onPressed: _busy || _camera == null
                ? null
                : () => _run((s) => api.saveCamera(_pid, s.revision, _camera!), s, done: 'Default angle saved'),
            child: const Text('Use as default view'),
          ),
        ]);
      case 2:
        return _MaterialPanel(state: s, busy: _busy, run: _run, onPreview: () async {
          final m = await api.preview(_pid);
          if (mounted) setState(() => _preview = m);
        });
      case 3:
        return ListView(padding: const EdgeInsets.all(16), children: [
          _action(Icons.auto_fix_high, 'Improve with AI', 'Fix gaps and sharpen textures',
              () => _run((s) => api.improve(_pid), s, done: "Improving — we'll notify you"), s),
          _action(Icons.refresh, 'Regenerate', 'Rebuild from your original photos',
              () => _run((s) => api.regenerate(_pid), s, done: "Regenerating — we'll notify you"), s),
          _action(Icons.compress, 'Optimize size', 'Faster loading after edits',
              () => _run((s) => api.compress(_pid), s, done: 'Optimizing…'), s),
        ]);
      default:
        return _VersionsPanel(productId: _pid, state: s, run: _run);
    }
  }

  Widget _action(IconData i, String title, String sub, VoidCallback onTap, ThreeDEditorState s) => ListTile(
        leading: Icon(i),
        title: Text(title),
        subtitle: Text(sub),
        enabled: !_busy && s.activeJob == null,
        onTap: onTap,
      );

  Widget _slider(String label, double v, double min, double max, ValueChanged<double> onChanged) => Row(children: [
        SizedBox(width: 84, child: Text(label)),
        Expanded(child: Slider(value: v.clamp(min, max), min: min, max: max, onChanged: onChanged)),
      ]);
}

class _MaterialPanel extends ConsumerStatefulWidget {
  const _MaterialPanel({required this.state, required this.busy, required this.run, required this.onPreview});
  final ThreeDEditorState state;
  final bool busy;
  final Future<void> Function(Future<void> Function(ThreeDEditorState), ThreeDEditorState, {String? done}) run;
  final Future<void> Function() onPreview;

  @override
  ConsumerState<_MaterialPanel> createState() => _MaterialPanelState();
}

class _MaterialPanelState extends ConsumerState<_MaterialPanel> {
  int _index = 0;
  double _roughness = 0.6;
  double _metallic = 0;

  static const _swatches = [
    Color(0xFFFFFFFF), Color(0xFF1F1F1F), Color(0xFF990000), Color(0xFF1E3A8A),
    Color(0xFF166534), Color(0xFFB45309), Color(0xFF9CA3AF),
  ];

  @override
  Widget build(BuildContext context) {
    final api = ref.read(model3dRepositoryProvider);
    final pid = widget.state.assets.productId;
    final count = widget.state.materialCount ?? 1;
    Future<void> save({List<double>? rgba}) => widget.run((s) async {
          await api.saveMaterial(pid, s.revision, index: _index, rgba: rgba, metallic: _metallic,
              roughness: _roughness);
          await widget.onPreview();
        }, widget.state, done: 'Material updated');

    return ListView(padding: const EdgeInsets.all(16), children: [
      if (count > 1)
        Wrap(spacing: 8, children: [
          for (var i = 0; i < count; i++)
            ChoiceChip(label: Text('Part ${i + 1}'), selected: _index == i, onSelected: (_) => setState(() => _index = i)),
        ]),
      const SizedBox(height: 8),
      Wrap(spacing: 10, children: [
        for (final c in _swatches)
          InkWell(
            onTap: widget.busy ? null : () => save(rgba: [c.r, c.g, c.b, 1]),
            customBorder: const CircleBorder(),
            child: CircleAvatar(radius: 16, backgroundColor: c),
          ),
      ]),
      Row(children: [
        const SizedBox(width: 84, child: Text('Shine')),
        Expanded(child: Slider(value: 1 - _roughness, onChanged: (v) => setState(() => _roughness = 1 - v),
            onChangeEnd: (_) => save())),
      ]),
      Row(children: [
        const SizedBox(width: 84, child: Text('Metal')),
        Expanded(child: Slider(value: _metallic, onChanged: (v) => setState(() => _metallic = v),
            onChangeEnd: (_) => save())),
      ]),
      OutlinedButton.icon(
        onPressed: widget.busy
            ? null
            : () async {
                final r = await FilePicker.pickFile(
                    type: FileType.custom, allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp']);
                final path = r?.path;
                if (path == null) return;
                await widget.run((s) async {
                  final url = await ref.read(shop3dRepositoryProvider).uploadProductFile(pid, File(path));
                  final storagePath = Model3dRepository.storagePathFromUrl(url);
                  if (storagePath == null) throw ThreeDApiException('invalid_input', "Couldn't read the uploaded texture");
                  await api.useTexture(pid, s.revision, _index, storagePath);
                  await widget.onPreview();
                }, widget.state, done: 'Texture replaced');
              },
        icon: const Icon(Icons.texture),
        label: const Text('Replace texture'),
      ),
    ]);
  }
}

class _VersionsPanel extends ConsumerWidget {
  const _VersionsPanel({required this.productId, required this.state, required this.run});
  final String productId;
  final ThreeDEditorState state;
  final Future<void> Function(Future<void> Function(ThreeDEditorState), ThreeDEditorState, {String? done}) run;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final api = ref.read(model3dRepositoryProvider);
    return FutureBuilder<List<ThreeDVersion>>(
      future: api.versions(productId),
      builder: (context, snap) {
        final list = snap.data ?? const <ThreeDVersion>[];
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        return ListView.builder(
          itemCount: list.length,
          itemBuilder: (_, i) {
            final v = list[i];
            final live = v.versionId == state.publishedVersionId;
            final current = v.versionId == state.draft.versionId;
            return ListTile(
              dense: true,
              title: Text('Version ${v.number}${live ? ' · live' : current ? ' · editing' : ''}'),
              subtitle: Text(v.note ?? v.source.replaceAll('_', ' ')),
              trailing: live || current
                  ? null
                  : PopupMenuButton<String>(
                      onSelected: (a) => a == 'restore'
                          ? run((s) => api.revert(productId, s.revision, versionId: v.versionId), state,
                              done: 'Restored version ${v.number}')
                          : run((_) => api.deleteVersion(productId, v.versionId), state, done: 'Deleted'),
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'restore', child: Text('Restore')),
                        PopupMenuItem(value: 'delete', child: Text('Delete')),
                      ],
                    ),
            );
          },
        );
      },
    );
  }
}

class _QualityBanner extends StatelessWidget {
  const _QualityBanner({required this.quality});
  final ThreeDQuality quality;

  @override
  Widget build(BuildContext context) => MaterialBanner(
        leading: const Icon(Icons.info_outline),
        content: Text(quality.tips.isEmpty
            ? 'This model needs improvement before it can be published.'
            : 'Before publishing: ${quality.tips.take(2).join(' · ')}'),
        actions: const [SizedBox.shrink()],
      );
}

class _JobBanner extends ConsumerWidget {
  const _JobBanner({required this.jobId, required this.onDone});
  final String jobId;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(model3dJobProvider(jobId), (prev, next) {
      final job = next.value;
      if (job != null && !job.isActive) onDone();
    });
    final job = ref.watch(model3dJobProvider(jobId)).value;
    if (job == null || !job.isActive) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Row(children: [
        Expanded(child: Text(job.stageLabel)),
        SizedBox(width: 120, child: LinearProgressIndicator(value: job.progress / 100)),
      ]),
    );
  }
}

/// model-viewer environment per lighting preset ("neutral"/"legacy" are built in).
String? _environmentFor(String preset) => switch (preset) {
      'studio' || 'neutral' => 'neutral',
      _ => 'legacy',
    };

/// Shared viewer used by the buyer screen and the editor. Rotate / zoom / pan are
/// built into model-viewer; AR opens Scene Viewer (Android) or Quick Look (iOS, USDZ).
class _StudioModelView extends StatelessWidget {
  const _StudioModelView({required this.manifest, this.lighting, this.camera, this.autoRotate = true});

  final ThreeDManifest manifest;
  final ThreeDLighting? lighting;
  final ThreeDCamera? camera;
  final bool autoRotate;

  @override
  Widget build(BuildContext context) {
    // Progressive LOD: very heavy full-detail files start with the lighter LOD on phones.
    final first = manifest.lods.isEmpty ? null : manifest.lods.first;
    final lod = manifest.lodFor(constrained: (first?.bytes ?? 0) > 8 * 1024 * 1024);
    if (lod == null) return const Center(child: Text('3D model unavailable'));
    final l = lighting ?? manifest.lighting;
    final c = camera ?? manifest.camera;
    return ModelViewer(
      key: ValueKey('${lod.url}|${l.preset}|${l.exposure}|${c.orbit}'),
      src: lod.url,
      iosSrc: manifest.usdzUrl,
      poster: manifest.posterUrl,
      alt: '3D view of the product',
      backgroundColor: Theme.of(context).colorScheme.surface,
      loading: Loading.eager,
      reveal: Reveal.auto,
      cameraControls: true,
      disablePan: false,
      autoRotate: autoRotate,
      autoRotateDelay: 1500,
      interactionPrompt: InteractionPrompt.none,
      cameraOrbit: c.orbit,
      fieldOfView: c.fov,
      exposure: l.exposure,
      shadowIntensity: l.shadowIntensity,
      environmentImage: _environmentFor(l.preset),
      ar: manifest.usdzUrl != null || Theme.of(context).platform == TargetPlatform.android,
      arModes: const ['scene-viewer', 'quick-look', 'webxr'],
      debugLogging: false,
    );
  }
}
