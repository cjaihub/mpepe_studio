
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../shared/location/geo_services.dart';
import '../../shared/router.dart' show rootNavigatorKey;
import '../one/ova_parts.dart' show OvaMode;
import '../one/ova_screen.dart';
import '../services/ova_device_hub.dart';
import '../services/ova_tool_registry.dart';

/// Opens Ova. There is one Ova interface, the full-screen `/ova` page
/// ([OvaScreen]); every button, gesture and link in the app comes here.
class OvaAssistantSheet {
  OvaAssistantSheet._();

  /// True while the Ova screen is showing.
  static final ValueNotifier<bool> openState = ValueNotifier<bool>(false);

  static Future<T?> show<T>(
    BuildContext context, {
    OvaInvocationContext invocation = const OvaInvocationContext(),
    String? initialPrompt,
    bool sendInitialPrompt = false,
    Uint8List? screenContextBytes,
    String? screenContextLabel,
    bool autoStartVoice = false,
    void Function(String text)? onInsertIntoChat,
  }) {
    if (openState.value) return Future.value(null);
    final ctx = rootNavigatorKey.currentContext ?? context;
    if (!ctx.mounted) return Future.value(null);
    HapticFeedback.lightImpact();
    return GoRouter.of(ctx).push<T>(
      '/ova',
      extra: OvaLaunch(
        invocation: invocation,
        initialPrompt: initialPrompt,
        sendInitialPrompt: sendInitialPrompt,
        screenBytes: screenContextBytes,
        screenLabel: screenContextLabel,
        mode: autoStartVoice ? OvaMode.voice : OvaMode.chat,
        onInsertIntoChat: onInsertIntoChat,
      ),
    );
  }
}

/// Runs an `ova://` link from a result card (settings pages, directions).
Future<void> runOvaInternalUrl(WidgetRef ref, String url) async {
  final hub = ref.read(ovaDeviceHubProvider);
  if (url.startsWith('ova://navigate')) {
    final q = Uri.parse(url).queryParameters;
    final lat = double.tryParse(q['lat'] ?? '');
    final lng = double.tryParse(q['lng'] ?? '');
    if (lat != null && lng != null) await GeoServices.instance.openNavigation(LatLng(lat, lng), mode: q['mode'] ?? 'driving');
    return;
  }
  switch (url) {
    case 'ova://location_settings':
      await Geolocator.openLocationSettings();
    case 'ova://network_settings':
      if (OvaDeviceHub.supported) {
        await hub.openPanel('internet');
      } else {
        await openAppSettings();
      }
    case 'ova://dnd_access':
      await hub.openDndAccess();
    case 'ova://notification_access':
      // Go through the abilities screen so people read what Ova will see
      // before Android's "Notification access" page (Play disclosure rule).
      final navCtx = rootNavigatorKey.currentContext;
      if (navCtx != null && navCtx.mounted) {
        GoRouter.of(navCtx).push('/ova/abilities');
      }
  }
}
