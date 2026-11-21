import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../shared/theme/app_theme.dart';
import '../data/shop3d_repository.dart';
import '../models/scan_models.dart';
import '../models/shop_models.dart';
import 'live_scan_screen.dart';

/// Path of the live scan screen for go_router: `/shops/product/scan?id=<productId>&part=interior`.
/// Pass the [ShopProduct] as `extra` to skip loading it.
const liveScanPath = '/shops/product/scan';

String liveScanLocation(String productId, {ScanPartKind? part}) =>
    Uri(path: liveScanPath, queryParameters: {'id': productId, 'part': ?part?.name}).toString();

/// Live scan route for the app router (add next to the other `/shops/product/*` routes,
/// with `redirect: _requireAuth`).
GoRoute liveScanRoute({GoRouterRedirect? redirect}) => GoRoute(
      path: liveScanPath,
      redirect: redirect,
      pageBuilder: (context, state) {
        final part = state.uri.queryParameters['part'];
        final kind = part == null ? null : ScanPartKind.parse(part);
        final extra = state.extra;
        return MaterialPage(
          fullscreenDialog: true,
          child: extra is ShopProduct
              ? LiveScanScreen(product: extra, initialPart: kind)
              : _LoadProduct(productId: state.uri.queryParameters['id'] ?? '', part: kind),
        );
      },
    );

class _LoadProduct extends ConsumerWidget {
  const _LoadProduct({required this.productId, this.part});
  final String productId;
  final ScanPartKind? part;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (productId.isEmpty) return _message(context, 'Save the product first, then scan it in 3D.');
    final p = ref.watch(shopProductProvider(productId));
    return p.when(
      data: (product) => product == null
          ? _message(context, "This product wasn't found.")
          : LiveScanScreen(product: product, initialPart: part),
      loading: () => Scaffold(
        backgroundColor: context.bg,
        body: const Center(child: CircularProgressIndicator(color: AppColors.brandBlue)),
      ),
      error: (_, _) => _message(context, "Couldn't open this product. Check your connection."),
    );
  }

  Widget _message(BuildContext context, String text) => Scaffold(
        backgroundColor: context.bg,
        appBar: AppBar(backgroundColor: context.bg, foregroundColor: context.textPrimary, elevation: 0),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Text(text, textAlign: TextAlign.center, style: AppTypography.body(context.textSecondary)),
          ),
        ),
      );
}
