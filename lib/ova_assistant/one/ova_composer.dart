import 'dart:async';
import 'dart:convert';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:image_picker/image_picker.dart';
import 'package:pdfx/pdfx.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;
import 'package:video_compress/video_compress.dart';

import '../../shared/audio/cloud_dictation.dart';
import '../../shared/audio/mic_coordinator.dart';
import '../../shared/audio/speech_hub.dart';
import '../../shared/permissions/oneova_permissions.dart';
import '../../shared/theme/app_theme.dart';
import 'ova_parts.dart';

enum OvaAttachKind { image, video, file }

/// Something the person added to a message: a photo, a video or a file.
class OvaAttachment {
  final OvaAttachKind kind;
  final String name;

  /// A picture Ova can look at (the photo, a video frame or a PDF's first page).
  final Uint8List? imageBytes;

  /// Words from a text file, given to Ova with the message.
  final String? text;
  final String? path;

  const OvaAttachment({required this.kind, required this.name, this.imageBytes, this.text, this.path});

  IconData get icon => switch (kind) {
        OvaAttachKind.image => Icons.image_outlined,
        OvaAttachKind.video => Icons.movie_outlined,
        OvaAttachKind.file => Icons.description_outlined,
      };
}

/// A quick task from the tools menu.
class OvaQuickTool {
  final IconData icon;
  final String label;
  final String prompt;
  const OvaQuickTool(this.icon, this.label, this.prompt);
}

/// The one Ova input bar: type, talk, attach, tools, and the voice mode button.
class OvaComposer extends StatefulWidget {
  final OvaMode mode;
  final bool busy;
  final String hint;
  final String? initialText;

  /// Agent mode only reads text files; photos and video go through Chat.
  final bool mediaAllowed;
  final bool showScreenTools;
  final void Function(String text, List<OvaAttachment> attachments) onSend;
  final VoidCallback onStop;
  final VoidCallback onVoiceMode;
  final VoidCallback onOpenTools;
  final VoidCallback? onAskAboutScreen;

  /// Extra lines shown above the field (picked tool, "Search the web on").
  final List<Widget> chips;

  const OvaComposer({
    super.key,
    required this.mode,
    required this.busy,
    required this.hint,
    required this.onSend,
    required this.onStop,
    required this.onVoiceMode,
    required this.onOpenTools,
    this.initialText,
    this.mediaAllowed = true,
    this.showScreenTools = false,
    this.onAskAboutScreen,
    this.chips = const [],
  });

  @override
  State<OvaComposer> createState() => OvaComposerState();
}

class OvaComposerState extends State<OvaComposer> {
  final TextEditingController _input = TextEditingController();
  final FocusNode _focus = FocusNode();
  final List<OvaAttachment> _attachments = [];
  final SpeechHub _speech = SpeechHub.instance;
  MicLease? _micLease;
  CloudDictation? _cloud;
  bool _usingCloud = false;
  bool _listening = false;
  bool _tidying = false;
  bool _preparing = false;
  String _prefix = '';

  @override
  void initState() {
    super.initState();
    if (widget.initialText != null) _input.text = widget.initialText!;
    _input.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    unawaited(_speech.cancel(this));
    unawaited(_cloud?.dispose());
    unawaited(_micLease?.release());
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Puts text in the field (a tools menu prompt) without sending it.
  void setText(String text, {bool focus = true}) {
    _input.text = text;
    _input.selection = TextSelection.collapsed(offset: text.length);
    if (focus) _focus.requestFocus();
  }

  /// Adds a picture taken elsewhere (the phone screen).
  void attachImage(Uint8List bytes, String name) {
    setState(() => _attachments.add(OvaAttachment(kind: OvaAttachKind.image, name: name, imageBytes: bytes)));
  }

  bool get _hasContent => _input.text.trim().isNotEmpty || _attachments.isNotEmpty;

  void _send() {
    if (!_hasContent || widget.busy) return;
    if (_listening) unawaited(_stopVoice(commit: false));
    HapticFeedback.lightImpact();
    final text = _input.text.trim();
    final files = List<OvaAttachment>.of(_attachments);
    _input.clear();
    setState(_attachments.clear);
    widget.onSend(text, files);
  }

  void _snack(String msg, {SnackBarAction? action}) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating, action: action),
    );
  }

  // ── attachments ─────────────────────────────────────────────────────────

  Future<void> _openAttachMenu() async {
    HapticFeedback.selectionClick();
    _focus.unfocus();
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: context.surface,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl))),
      builder: (ctx) {
        Widget tile(String id, IconData icon, String label, {bool enabled = true}) => Expanded(
              child: Opacity(
                opacity: enabled ? 1 : 0.4,
                child: InkWell(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  onTap: enabled ? () => Navigator.pop(ctx, id) : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Column(
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: ctx.surfaceMid,
                            borderRadius: BorderRadius.circular(AppRadius.md),
                            border: Border.all(color: ctx.border),
                          ),
                          child: Icon(icon, size: 20, color: AppColors.brandBlue),
                        ),
                        const SizedBox(height: 6),
                        Text(label, style: ovaText(ctx, size: 11.5, weight: FontWeight.w500)),
                      ],
                    ),
                  ),
                ),
              ),
            );
        final media = widget.mediaAllowed;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(children: [
                  tile('camera', Icons.photo_camera_outlined, 'Camera', enabled: media),
                  tile('photos', Icons.photo_library_outlined, 'Photos', enabled: media),
                  tile('video', Icons.videocam_outlined, 'Video', enabled: media),
                  tile('file', Icons.attach_file_rounded, 'File'),
                  if (widget.showScreenTools && widget.onAskAboutScreen != null)
                    tile('screen', Icons.screenshot_monitor_rounded, 'My screen'),
                ]),
                if (!media)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'Photos and video work in Chat. Agent reads text files.',
                      style: ovaText(ctx, size: 11, color: ctx.textMuted),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'camera':
        await _pickImage(ImageSource.camera);
      case 'photos':
        await _pickImage(ImageSource.gallery);
      case 'video':
        await _pickVideo();
      case 'file':
        await _pickFile();
      case 'screen':
        widget.onAskAboutScreen?.call();
    }
  }

  Future<void> _pickImage(ImageSource source) async {
    try {
      final x = await ImagePicker().pickImage(source: source, maxWidth: 1440, imageQuality: 84);
      if (x == null) return;
      final bytes = await x.readAsBytes();
      if (!mounted) return;
      setState(() => _attachments.add(OvaAttachment(
            kind: OvaAttachKind.image,
            name: source == ImageSource.camera ? 'Photo' : x.name,
            imageBytes: bytes,
            path: x.path,
          )));
    } catch (_) {
      _snack('Could not add that photo.');
    }
  }

  Future<void> _pickVideo() async {
    try {
      final x = await ImagePicker().pickVideo(source: ImageSource.gallery, maxDuration: const Duration(minutes: 10));
      if (x == null) return;
      setState(() => _preparing = true);
      Uint8List? frame;
      try {
        frame = await VideoCompress.getByteThumbnail(x.path, quality: 70);
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _preparing = false;
        _attachments.add(OvaAttachment(kind: OvaAttachKind.video, name: x.name, imageBytes: frame, path: x.path));
      });
    } catch (_) {
      if (mounted) setState(() => _preparing = false);
      _snack('Could not add that video.');
    }
  }

  static const _textExt = {'txt', 'md', 'csv', 'json', 'srt', 'vtt', 'html', 'xml', 'log', 'yaml', 'yml', 'dart', 'js', 'ts', 'py'};

  Future<void> _pickFile() async {
    try {
      final f = await FilePicker.pickFile(type: FileType.any);
      if (f == null) return;
      final ext = f.name.contains('.') ? f.name.split('.').last.toLowerCase() : '';
      setState(() => _preparing = true);
      OvaAttachment? a;
      if (_textExt.contains(ext)) {
        final bytes = await f.readAsBytes();
        var text = utf8.decode(bytes, allowMalformed: true);
        if (text.length > 12000) text = '${text.substring(0, 12000)}\n…';
        a = OvaAttachment(kind: OvaAttachKind.file, name: f.name, text: text, path: f.path);
      } else if (ext == 'pdf' && f.path != null && widget.mediaAllowed) {
        Uint8List? page;
        try {
          final doc = await PdfDocument.openFile(f.path!);
          final p = await doc.getPage(1);
          final img = await p.render(width: p.width * 1.5, height: p.height * 1.5, format: PdfPageImageFormat.jpeg, quality: 80);
          await p.close();
          await doc.close();
          page = img?.bytes;
        } catch (_) {}
        a = OvaAttachment(kind: OvaAttachKind.file, name: f.name, imageBytes: page, path: f.path);
      } else if ({'jpg', 'jpeg', 'png', 'webp', 'heic'}.contains(ext) && widget.mediaAllowed) {
        a = OvaAttachment(kind: OvaAttachKind.image, name: f.name, imageBytes: await f.readAsBytes(), path: f.path);
      } else {
        if (mounted) setState(() => _preparing = false);
        _snack('Ova can read text files, PDFs and photos for now.');
        return;
      }
      if (!mounted) return;
      setState(() {
        _preparing = false;
        _attachments.add(a!);
      });
    } catch (_) {
      if (mounted) setState(() => _preparing = false);
      _snack('Could not open that file.');
    }
  }

  // ── voice typing ────────────────────────────────────────────────────────

  Future<void> _toggleDictation() async {
    if (_listening) {
      await _stopVoice(commit: true);
      return;
    }
    HapticFeedback.lightImpact();
    PermissionStatus? mic;
    try {
      mic = await OneovaPermissions.instance.request(AppPermission.microphone);
    } catch (_) {}
    if (!mounted) return;
    if (mic != null && !mic.isGranted) {
      _snack(
        mic.isPermanentlyDenied ? 'Microphone is off for Oneova. Turn it on in Settings.' : 'Ova needs the microphone to hear you.',
        action: mic.isPermanentlyDenied ? SnackBarAction(label: 'Settings', onPressed: openAppSettings) : null,
      );
      return;
    }
    final got = await MicCoordinator.instance.acquire(
      MicUser.voiceTyping,
      onPreempted: () async {
        await _stopVoice(commit: false, release: false);
        _micLease = null;
      },
      onInterruption: (i) {
        if (i == MicInterruption.heldByOtherApp && _listening && mounted) {
          _snack('Another app is using the microphone.');
          unawaited(_stopVoice(commit: true));
        }
      },
    );
    if (got is MicBusy) {
      _snack(got.message);
      return;
    }
    _micLease = got as MicLease;
    if (!mounted) {
      await _micLease?.release();
      _micLease = null;
      return;
    }
    final existing = _input.text.trim();
    _prefix = existing.isNotEmpty ? '$existing ' : '';
    _usingCloud = false;
    setState(() => _listening = true);
    final started = await _speech.listen(
      owner: this,
      options: stt.SpeechListenOptions(partialResults: true, cancelOnError: true),
      onStatus: (s) {
        if (!mounted || !_listening || _usingCloud) return;
        if (s == 'done' || s == 'notListening' || s == 'preempted') unawaited(_stopVoice(commit: false));
      },
      onError: (err) {
        if (!mounted || !_listening || _usingCloud) return;
        if (err.errorMsg == 'error_no_match' || err.errorMsg == 'error_speech_timeout') {
          unawaited(_stopVoice(commit: false));
        } else {
          unawaited(_startCloud());
        }
      },
      onSoundLevel: (_) {},
      onResult: (r) {
        if (!mounted || !_listening || _usingCloud) return;
        final combined = '$_prefix${r.recognizedWords}';
        setText(combined, focus: false);
        if (r.finalResult && combined.trim().isNotEmpty) unawaited(_tidy(combined.trim()));
      },
    );
    if (!started && mounted && _listening) await _startCloud();
  }

  Future<void> _startCloud() async {
    if (_usingCloud || !mounted || !_listening) return;
    await _speech.cancel(this);
    _usingCloud = true;
    _cloud ??= CloudDictation();
    final ok = await _cloud!.start(
      autoStopOnSilence: true,
      onLevel: (_) {},
      onSilenceCommit: () => unawaited(_stopVoice(commit: true)),
    );
    if (!ok) {
      _usingCloud = false;
      _snack('Voice typing is not available on this phone. You can still type.');
      await _stopVoice(commit: false);
    }
  }

  /// Punctuation and small fixes (voiceTidy, Vertex AI). Keeps the words as heard if it fails.
  Future<void> _tidy(String raw) async {
    if (!mounted) return;
    setState(() => _tidying = true);
    try {
      final res = await FirebaseFunctions.instance.httpsCallable('voiceTidy').call<Map<String, dynamic>>({'text': raw});
      final clean = (res.data['text'] as String?)?.trim() ?? '';
      if (mounted && clean.isNotEmpty && _input.text.trim() == raw) setText(clean, focus: false);
    } catch (_) {
    } finally {
      if (mounted) setState(() => _tidying = false);
    }
  }

  Future<void> _stopVoice({bool commit = true, bool release = true}) async {
    final wasCloud = _usingCloud;
    _usingCloud = false;
    if (mounted && _listening) setState(() => _listening = false);
    await _speech.stop(this);
    if (wasCloud) {
      if (commit) {
        try {
          final words = (await _cloud?.stopAndTranscribe() ?? '').trim();
          if (mounted && words.isNotEmpty) {
            final combined = '$_prefix$words';
            setText(combined, focus: false);
            await _tidy(combined.trim());
          }
        } catch (_) {}
      } else {
        await _cloud?.cancel();
      }
    }
    if (release) {
      final lease = _micLease;
      _micLease = null;
      await lease?.release();
    }
  }

  // ── build ───────────────────────────────────────────────────────────────

  Widget _circleButton({required IconData icon, required String tooltip, required VoidCallback onTap, bool filled = false, Color? fill}) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: filled ? (fill ?? AppColors.brandBlue) : Colors.transparent,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 34,
            height: 34,
            child: Icon(icon, size: 19, color: filled ? AppColors.brandWhite : context.textSecondary),
          ),
        ),
      ),
    );
  }

  Widget _attachmentStrip() {
    return SizedBox(
      height: 52,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
        itemCount: _attachments.length + (_preparing ? 1 : 0),
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (context, i) {
          if (i == _attachments.length) {
            return const SizedBox(
              width: 44,
              child: Center(child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.brandBlue))),
            );
          }
          final a = _attachments[i];
          return Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                height: 44,
                constraints: const BoxConstraints(minWidth: 44, maxWidth: 160),
                decoration: BoxDecoration(
                  color: context.surfaceMid,
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  border: Border.all(color: context.border),
                ),
                clipBehavior: Clip.antiAlias,
                child: a.imageBytes != null && a.kind != OvaAttachKind.file
                    ? Stack(fit: StackFit.passthrough, children: [
                        Image.memory(a.imageBytes!, width: 44, height: 44, fit: BoxFit.cover),
                        if (a.kind == OvaAttachKind.video)
                          const Positioned.fill(child: Icon(Icons.play_circle_fill_rounded, size: 18, color: AppColors.brandWhite)),
                      ])
                    : Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(a.icon, size: 16, color: AppColors.brandBlue),
                          const SizedBox(width: 6),
                          Flexible(child: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: ovaText(context, size: 11))),
                        ]),
                      ),
              ),
              Positioned(
                top: -6,
                right: -6,
                child: GestureDetector(
                  onTap: () => setState(() => _attachments.removeAt(i)),
                  child: Container(
                    decoration: BoxDecoration(color: context.textPrimary, shape: BoxShape.circle),
                    padding: const EdgeInsets.all(2),
                    child: Icon(Icons.close_rounded, size: 11, color: context.bg),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final busy = widget.busy;
    final Widget trailing;
    if (busy) {
      trailing = _circleButton(icon: Icons.stop_rounded, tooltip: 'Stop', filled: true, fill: context.textPrimary, onTap: widget.onStop);
    } else if (_hasContent) {
      trailing = _circleButton(icon: Icons.arrow_upward_rounded, tooltip: 'Send', filled: true, onTap: _send);
    } else {
      trailing = _circleButton(icon: Icons.graphic_eq_rounded, tooltip: 'Talk with Ova', filled: true, onTap: widget.onVoiceMode);
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        decoration: BoxDecoration(
          color: context.surface,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(
            color: _focus.hasFocus || _listening ? AppColors.brandBlue.withValues(alpha: 0.55) : context.border,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_attachments.isNotEmpty || _preparing) _attachmentStrip(),
            if (widget.chips.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
                child: Align(alignment: Alignment.centerLeft, child: Wrap(spacing: 6, runSpacing: 4, children: widget.chips)),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 10, 0),
              child: TextField(
                controller: _input,
                focusNode: _focus,
                minLines: 1,
                maxLines: 5,
                textCapitalization: TextCapitalization.sentences,
                style: ovaText(context, size: 14, height: 1.35),
                decoration: InputDecoration(
                  isDense: true,
                  filled: false,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 8),
                  hintText: _listening ? 'Listening…' : (_tidying ? 'Tidying your words…' : widget.hint),
                  hintStyle: ovaText(context, size: 14, color: context.textMuted),
                ),
                onSubmitted: (_) => _send(),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 6, 6),
              child: Row(
                children: [
                  _circleButton(icon: Icons.add_rounded, tooltip: 'Add photos, video or files', onTap: _openAttachMenu),
                  _circleButton(icon: Icons.tune_rounded, tooltip: 'Tools and modes', onTap: widget.onOpenTools),
                  const Spacer(),
                  _listening
                      ? _circleButton(icon: Icons.mic_rounded, tooltip: 'Stop voice typing', filled: true, fill: AppColors.brandPink, onTap: _toggleDictation)
                          .animate(onPlay: (c) => c.repeat(reverse: true))
                          .scaleXY(begin: 1, end: 1.08, duration: 700.ms)
                      : _circleButton(icon: Icons.mic_none_rounded, tooltip: 'Voice typing', onTap: _toggleDictation),
                  const SizedBox(width: 4),
                  trailing,
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
