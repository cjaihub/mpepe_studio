import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../shared/theme/app_theme.dart';
import '../library/library_repository.dart';
import '../models/scan_models.dart';
import '../models/shop_models.dart';
import 'live_scan_screen.dart';
import 'scan_upload_queue.dart';
import 'widgets/scan_progress_card.dart';

/// Looks for a ready-made model in the Oneova 3D library before the seller films.
/// Return the best match, or null to go straight to filming. When it returns a match the
/// scan screen offers "Use this model" / "Film my own"; choosing the library pops the screen
/// with [LiveScanUseLibrary] (the caller then runs `library3d.use`).
/// The default asks the 3D library (`library3d` match); tests and callers can override
/// [scanLibraryLookupProvider] or pass `libraryLookup` to [LiveScan.open] / [ScanIn3DButton].
typedef LibraryMatchLookup = Future<LibraryMatch?> Function(ShopProduct product);

Future<LibraryMatch?> noLibraryMatch(ShopProduct product) async => null;

final scanLibraryLookupProvider = Provider<LibraryMatchLookup>((ref) => ref.watch(libraryBestMatchLookupProvider));

/// How the live scan screen closed.
sealed class LiveScanResult {
  const LiveScanResult();
}

/// Frames are uploading / the 3D build has started. Progress: [scanUploadQueueProvider].
class LiveScanSent extends LiveScanResult {
  const LiveScanSent(this.scans, {this.isNew});
  final List<PendingScan> scans;

  /// What the seller said: true = brand new, false = second-hand, null = not said.
  /// The product editor can use it to pre-fill the condition card.
  final bool? isNew;
}

/// The seller picked a library model instead of filming.
class LiveScanUseLibrary extends LiveScanResult {
  const LiveScanUseLibrary(this.match);
  final LibraryMatch match;
}

/// Entry points other screens use.
class LiveScan {
  LiveScan._();

  static Route<LiveScanResult> route(ShopProduct product, {ScanPartKind? partKind, LibraryMatchLookup? libraryLookup}) =>
      MaterialPageRoute<LiveScanResult>(
        fullscreenDialog: true,
        settings: const RouteSettings(name: '/shops/product/scan'),
        builder: (_) => LiveScanScreen(product: product, initialPart: partKind, libraryLookup: libraryLookup),
      );

  /// Opens the guided scan for [product]. Null when the seller closed it without sending.
  static Future<LiveScanResult?> open(
    BuildContext context,
    ShopProduct product, {
    ScanPartKind? partKind,
    LibraryMatchLookup? libraryLookup,
  }) =>
      Navigator.of(context).push(route(product, partKind: partKind, libraryLookup: libraryLookup));
}

/// "Scan in 3D" button. While a scan of this product is uploading or building it shows that
/// progress instead, so the seller always sees where things are.
class ScanIn3DButton extends ConsumerStatefulWidget {
  const ScanIn3DButton({super.key, required this.product, this.partKind, this.onResult, this.libraryLookup});

  final ShopProduct product;
  final ScanPartKind? partKind;
  final ValueChanged<LiveScanResult>? onResult;
  final LibraryMatchLookup? libraryLookup;

  @override
  ConsumerState<ScanIn3DButton> createState() => _ScanIn3DButtonState();
}

class _ScanIn3DButtonState extends ConsumerState<ScanIn3DButton> {
  @override
  void initState() {
    super.initState();
    ref.read(scanUploadQueueProvider).resume();
  }

  Future<void> _open() async {
    final r = await LiveScan.open(context, widget.product,
        partKind: widget.partKind, libraryLookup: widget.libraryLookup);
    if (r != null) widget.onResult?.call(r);
  }

  @override
  Widget build(BuildContext context) {
    final queue = ref.watch(scanUploadQueueProvider);
    final button = OutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        foregroundColor: AppColors.brandBlue,
        side: BorderSide(color: context.border),
        minimumSize: const Size(double.infinity, 44),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
      ),
      onPressed: widget.product.id.isEmpty ? null : _open,
      icon: const Icon(Icons.threesixty_rounded, size: 20),
      label: const Text('Scan in 3D'),
    );
    return ValueListenableBuilder<List<PendingScan>>(
      valueListenable: queue.scans,
      builder: (context, _, _) {
        final latest = queue.latestFor(widget.product.id);
        final showCard = latest != null &&
            (latest.active || DateTime.now().difference(latest.createdAt) < const Duration(hours: 6));
        if (!showCard) return button;
        return Column(mainAxisSize: MainAxisSize.min, children: [
          ScanProgressCard(scan: latest),
          const SizedBox(height: 8),
          button,
        ]);
      },
    );
  }
}
