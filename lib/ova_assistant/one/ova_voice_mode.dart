import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../shared/theme/app_theme.dart';
import '../services/ova_tool_registry.dart' show OvaInvocationContext;
import '../services/ova_voice_session_controller.dart';
import '../widgets/ova_fluid_voice_orb.dart';
import 'ova_parts.dart';

/// Full-screen voice: listening, thinking, speaking. Words said here join the
/// same conversation as Chat.
class OvaVoiceMode extends ConsumerStatefulWidget {
  final OvaInvocationContext invocation;
  final VoidCallback onExit;
  final void Function(String route) onOpenRoute;

  const OvaVoiceMode({super.key, required this.invocation, required this.onExit, required this.onOpenRoute});

  @override
  ConsumerState<OvaVoiceMode> createState() => _OvaVoiceModeState();
}

class _OvaVoiceModeState extends ConsumerState<OvaVoiceMode> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final n = ref.read(ovaOverlayVoiceSessionProvider.notifier);
      n.configureContext(invocation: widget.invocation, permissionContext: context);
      if (!ref.read(ovaOverlayVoiceSessionProvider).isActive) {
        n.startSession(invocation: widget.invocation, permissionContext: context);
      }
    });
  }

  void _end() {
    HapticFeedback.lightImpact();
    ref.read(ovaOverlayVoiceSessionProvider.notifier).endSession();
    widget.onExit();
  }

  void _pickVoice(OvaVoiceSessionState s) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      backgroundColor: context.surface,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              child: Align(alignment: Alignment.centerLeft, child: Text('Ova\'s voice', style: ovaText(ctx, size: 15, weight: FontWeight.w700))),
            ),
            for (final v in kOvaVertexVoices)
              ListTile(
                dense: true,
                visualDensity: VisualDensity.compact,
                leading: Icon(
                  s.voiceName == v.id ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded,
                  size: 18,
                  color: s.voiceName == v.id ? AppColors.brandBlue : ctx.textMuted,
                ),
                title: Text(v.label, style: ovaText(ctx, size: 13, weight: FontWeight.w600)),
                subtitle: Text(v.tone, style: ovaText(ctx, size: 11, color: ctx.textMuted)),
                onTap: () {
                  ref.read(ovaOverlayVoiceSessionProvider.notifier).setVoiceName(v.id);
                  Navigator.pop(ctx);
                },
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(ovaOverlayVoiceSessionProvider);
    final n = ref.read(ovaOverlayVoiceSessionProvider.notifier);
    final name = ref.watch(ovaFirstNameProvider);
    ref.listen<OvaVoiceSessionState>(ovaOverlayVoiceSessionProvider, (prev, next) {
      if (next.pendingRoute != null && next.pendingRoute != prev?.pendingRoute) {
        final route = next.pendingRoute!;
        n.consumePendingRoute();
        widget.onOpenRoute(route);
      }
    });

    final status = switch (s.phase) {
      OvaVoicePhase.listening => s.isMicMuted ? 'Your mic is off' : 'Listening',
      OvaVoicePhase.thinking => (s.friendlyActivity ?? '').trim().isNotEmpty ? s.friendlyActivity!.replaceAll('…', '') : 'Thinking',
      OvaVoicePhase.speaking => 'Speaking',
      OvaVoicePhase.paused => 'Paused',
      OvaVoicePhase.idle => 'Starting',
    };

    return Container(
      color: context.bg,
      child: SafeArea(
        child: Column(
          children: [
            SizedBox(
              height: 48,
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Back to chat',
                    onPressed: _end,
                    icon: Icon(Icons.keyboard_arrow_down_rounded, size: 26, color: context.textPrimary),
                  ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: () => _pickVoice(s),
                    icon: Icon(Icons.record_voice_over_outlined, size: 16, color: context.textSecondary),
                    label: Text(s.voiceName, style: ovaText(context, size: 12, weight: FontWeight.w600, color: context.textSecondary)),
                  ),
                  IconButton(
                    tooltip: s.captionsEnabled ? 'Hide words' : 'Show words',
                    onPressed: n.toggleCaptions,
                    icon: Icon(s.captionsEnabled ? Icons.closed_caption_rounded : Icons.closed_caption_off_outlined, size: 20, color: context.textSecondary),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  OvaFluidVoiceOrb(
                    size: 190,
                    amplitude: s.amplitude,
                    mode: s.orbMode,
                    onTap: () => n.togglePause(),
                  ),
                  const SizedBox(height: 22),
                  Text(status, style: ovaText(context, size: 16, weight: FontWeight.w600))
                      .animate(key: ValueKey(status))
                      .fadeIn(duration: 200.ms),
                  if (s.errorMessage != null && s.errorMessage!.trim().isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 32),
                      child: Text(
                        'Ova could not hear you just now.',
                        textAlign: TextAlign.center,
                        style: ovaText(context, size: 12.5, color: context.textSecondary),
                      ),
                    ),
                    const SizedBox(height: 8),
                    OvaPill(icon: Icons.refresh_rounded, label: 'Try again', onTap: n.retryMicrophone),
                  ],
                  if (s.captionsEnabled) ...[
                    const SizedBox(height: 22),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 28),
                      child: Column(
                        children: [
                          if (s.userTranscript.trim().isNotEmpty)
                            Text(
                              '$name: ${s.userTranscript.trim()}',
                              textAlign: TextAlign.center,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: ovaText(context, size: 12.5, color: context.textMuted, height: 1.35),
                            ),
                          if (s.assistantReply.trim().isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Text(
                              s.assistantReply.trim(),
                              textAlign: TextAlign.center,
                              maxLines: 5,
                              overflow: TextOverflow.ellipsis,
                              style: ovaText(context, size: 14.5, height: 1.4),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 20),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  _round(
                    context,
                    icon: s.isMicMuted ? Icons.mic_off_rounded : Icons.mic_rounded,
                    label: s.isMicMuted ? 'Mic off' : 'Mic on',
                    onTap: n.toggleMic,
                    active: s.isMicMuted,
                  ),
                  _round(
                    context,
                    icon: s.isPaused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                    label: s.isPaused ? 'Resume' : 'Pause',
                    onTap: n.togglePause,
                  ),
                  _round(context, icon: Icons.close_rounded, label: 'End', onTap: _end, danger: true),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _round(BuildContext context, {required IconData icon, required String label, required VoidCallback onTap, bool active = false, bool danger = false}) {
    final fill = danger ? AppColors.brandPink : (active ? AppColors.brandBlue : context.surfaceMid);
    final fg = danger || active ? AppColors.brandWhite : context.textPrimary;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: fill,
          shape: CircleBorder(side: danger || active ? BorderSide.none : BorderSide(color: context.border)),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () {
              HapticFeedback.selectionClick();
              onTap();
            },
            child: SizedBox(width: 56, height: 56, child: Icon(icon, size: 24, color: fg)),
          ),
        ),
        const SizedBox(height: 6),
        Text(label, style: ovaText(context, size: 11, color: context.textSecondary)),
      ],
    );
  }
}
