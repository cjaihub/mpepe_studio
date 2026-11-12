import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:share_plus/share_plus.dart';

import '../../shared/theme/app_theme.dart';
import '../data/shop3d_repository.dart';
import '../models/shop_models.dart';
import 'product_3d_viewer.dart';
import 'product_info_card.dart';
import 'stage_style.dart';

/// Public link for a storefront.
String shopShareUrl(String shopId) => 'https://oneova.web.app/shops/$shopId';

String productRoute(ShopProduct p, ProductVariant? v) =>
    '/shops/p/${p.id}${v == null ? '' : '?variant=${Uri.encodeQueryComponent(v.id)}'}';

String checkoutRoute(ShopProduct p, ProductVariant? v) =>
    '/biz/checkout/${p.id}${v == null ? '' : '?variant=${Uri.encodeQueryComponent(v.id)}'}';

/// One full-screen shop stage: seller header, live status, the product on a
/// lit platform (3D when the seller uploaded a model), a product switcher and
/// the floating commerce card.
class ShopStageView extends ConsumerStatefulWidget {
  const ShopStageView({
    super.key,
    required this.shop,
    this.live,
    this.active = true,
    this.preview = false,
    this.onClose,
    this.productsOverride,
  });

  final Shop3D shop;
  final ShopLive? live;

  /// Only the visible page runs the 3D web view.
  final bool active;

  /// Seller preview: real layout and data, inert commerce actions.
  final bool preview;
  final VoidCallback? onClose;

  /// Seller preview shows the seller's catalog including drafts.
  final List<ShopProduct>? productsOverride;

  @override
  ConsumerState<ShopStageView> createState() => _ShopStageViewState();
}

class _ShopStageViewState extends ConsumerState<ShopStageView> {
  String? _productId;
  final Map<String, ProductVariant> _variants = {};

  ShopProduct? _current(List<ShopProduct> products) {
    if (products.isEmpty) return null;
    final want = _productId ?? widget.shop.featuredProductId;
    for (final p in products) {
      if (p.id == want) return p;
    }
    return products.firstWhere((p) => p.sellable, orElse: () => products.first);
  }

  ProductVariant? _variantOf(ShopProduct p) {
    if (p.variants.isEmpty) return null;
    return _variants[p.id] ?? p.variants.firstWhere((v) => !v.soldOut, orElse: () => p.variants.first);
  }

  bool get _isOwner => ref.read(shop3dRepositoryProvider).uid == widget.shop.ownerId;

  void _share() {
    HapticFeedback.lightImpact();
    SharePlus.instance.share(ShareParams(
      text: '${widget.shop.name} on Oneova 3D Shops\n${shopShareUrl(widget.shop.id)}',
      subject: widget.shop.name,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final style = StageStyle.of(context, widget.shop.stage);
    final productsAsync = widget.productsOverride != null
        ? AsyncValue.data(widget.productsOverride!)
        : ref.watch(shopProductsProvider(widget.shop.ownerId));

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: style.dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: Stack(
        fit: StackFit.expand,
        children: [
          StageBackdropLayer(style: style),
          SafeArea(
            child: Column(
              children: [
                _TopBar(shop: widget.shop, live: widget.live, style: style, onClose: widget.onClose, preview: widget.preview),
                if (widget.live != null)
                  _LiveBanner(live: widget.live!, style: style, preview: widget.preview)
                      .animate()
                      .fadeIn(duration: 250.ms)
                      .slideY(begin: -0.1, end: 0),
                Expanded(
                  child: productsAsync.when(
                    loading: () => Center(child: CircularProgressIndicator(color: style.accent, strokeWidth: 2)),
                    error: (_, _) => _Message(
                      style: style,
                      icon: Icons.wifi_off_rounded,
                      text: "Couldn't load this showroom. Check your connection.",
                    ),
                    data: (products) {
                      final p = _current(products);
                      if (p == null) {
                        return _Message(
                          style: style,
                          icon: Icons.inventory_2_outlined,
                          text: 'This shop is still setting up its showroom.',
                          action: widget.preview ? null : ('Visit store', () => context.push('/shops/${widget.shop.id}')),
                        );
                      }
                      return _Stage(
                        key: ValueKey(widget.shop.id),
                        shop: widget.shop,
                        products: products,
                        product: p,
                        variant: _variantOf(p),
                        style: style,
                        active: widget.active,
                        preview: widget.preview,
                        isOwner: _isOwner,
                        onPick: (x) => setState(() => _productId = x.id),
                        onVariant: (v) => setState(() => _variants[p.id] = v),
                        onShare: _share,
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Stage extends StatelessWidget {
  const _Stage({
    super.key,
    required this.shop,
    required this.products,
    required this.product,
    required this.variant,
    required this.style,
    required this.active,
    required this.preview,
    required this.isOwner,
    required this.onPick,
    required this.onVariant,
    required this.onShare,
  });

  final Shop3D shop;
  final List<ShopProduct> products;
  final ShopProduct product;
  final ProductVariant? variant;
  final StageStyle style;
  final bool active;
  final bool preview;
  final bool isOwner;
  final ValueChanged<ShopProduct> onPick;
  final ValueChanged<ProductVariant> onVariant;
  final VoidCallback onShare;

  @override
  Widget build(BuildContext context) {
    final railRight = shop.stage.card == CardPlacement.right;
    final width = MediaQuery.sizeOf(context).width;
    final cardWidth = width >= 600 ? 380.0 : width - 24;

    void open() {
      if (preview) return;
      HapticFeedback.lightImpact();
      context.push(productRoute(product, variant));
    }

    final rail = _ActionRail(
      style: style,
      preview: preview,
      shop: shop,
      onShare: onShare,
      open3d: product.has3d ? open : null,
    );

    return Column(
      children: [
        Expanded(
          child: Stack(
            children: [
              // Product + platform.
              Positioned.fill(
                child: Padding(
                  padding: EdgeInsets.only(left: railRight ? 12 : 64, right: railRight ? 64 : 12),
                  child: Column(
                    children: [
                      Expanded(
                        child: Semantics(
                          button: !preview,
                          label: 'Open ${product.name}',
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: open,
                            // The feed keeps the 3D view non-interactive so the
                            // vertical swipe always works; tap opens full 3D.
                            child: IgnorePointer(
                              child: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 280),
                                switchInCurve: Curves.easeOutCubic,
                                child: Product3DViewer(
                                  key: ValueKey(product.id),
                                  product: product,
                                  variant: variant,
                                  style: style,
                                  live: active,
                                  autoRotate: shop.stage.autoRotate,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Transform.translate(
                        offset: const Offset(0, -18),
                        child: StagePlatform(style: style, width: (cardWidth * 0.72).clamp(200, 300)),
                      ),
                    ],
                  ),
                ),
              ),
              // Explore hint.
              Positioned(
                left: 0,
                right: 0,
                bottom: 6,
                child: Center(
                  child: GestureDetector(
                    onTap: open,
                    child: GlassPanel(
                      style: style,
                      radius: AppRadius.full,
                      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(product.has3d ? Icons.threesixty_rounded : Icons.photo_library_outlined,
                              size: 14, color: style.accent),
                          const SizedBox(width: 6),
                          Text(product.has3d ? 'Tap to explore in 3D' : 'Tap for details',
                              style: AppTypography.caption(style.fg).copyWith(fontWeight: FontWeight.w600)),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              // Action rail.
              Positioned(
                top: 8,
                bottom: 8,
                right: railRight ? 10 : null,
                left: railRight ? null : 10,
                child: Center(child: rail),
              ),
            ],
          ),
        ),
        if (products.length > 1)
          _ProductStrip(products: products, current: product, style: style, onPick: onPick),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
          child: Align(
            alignment: railRight ? Alignment.centerLeft : Alignment.centerRight,
            child: SizedBox(
              width: cardWidth,
              child: ProductInfoCard(
                product: product,
                style: style,
                variant: variant,
                onVariant: onVariant,
                isOwner: isOwner,
                preview: preview,
                onOpen: preview ? null : open,
                onBuy: () => context.push(checkoutRoute(product, variant)),
              ),
            ),
          ),
        ).animate(key: ValueKey(product.id)).fadeIn(duration: 220.ms).slideY(begin: 0.04, end: 0),
      ],
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.shop, required this.live, required this.style, required this.onClose, required this.preview});
  final Shop3D shop;
  final ShopLive? live;
  final StageStyle style;
  final VoidCallback? onClose;
  final bool preview;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      child: Row(
        children: [
          Flexible(
            child: GestureDetector(
              onTap: preview ? null : () => context.push('/shops/${shop.id}'),
              child: GlassPanel(
                style: style,
                radius: AppRadius.full,
                padding: const EdgeInsets.fromLTRB(4, 4, 12, 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ClipOval(
                      child: SizedBox(
                        width: 34,
                        height: 34,
                        child: shop.avatarUrl.startsWith('http')
                            ? StageImage(url: shop.avatarUrl, style: style, cacheWidth: 120)
                            : ColoredBox(
                                color: style.accent,
                                child: Center(
                                  child: Text(
                                    shop.name.isEmpty ? '?' : shop.name.characters.first.toUpperCase(),
                                    style: AppTypography.title3(Colors.white),
                                  ),
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(shop.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTypography.sectionTitle(style.fg)),
                              ),
                              if (shop.verified) ...[
                                const SizedBox(width: 4),
                                const Icon(Icons.verified_rounded, size: 14, color: AppColors.brandBlue),
                              ],
                            ],
                          ),
                          Text(
                            shop.tagline.isNotEmpty ? shop.tagline : (live != null ? 'Live now' : 'Open now'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.caption(style.fgSecondary),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          if (live != null) ...[
            const StagePill(label: 'LIVE', color: AppColors.brandPink, icon: Icons.circle),
            const SizedBox(width: 6),
            GlassPanel(
              style: style,
              radius: AppRadius.full,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.visibility_outlined, size: 12, color: style.fg),
                  const SizedBox(width: 4),
                  Text(_compact(live!.viewerCount), style: AppTypography.micro(style.fg).copyWith(letterSpacing: 0.2)),
                ],
              ),
            ),
          ],
          const Spacer(),
          if (onClose != null)
            _CircleButton(style: style, icon: Icons.close_rounded, tooltip: 'Close', onTap: onClose!),
        ],
      ),
    );
  }
}

class _LiveBanner extends StatelessWidget {
  const _LiveBanner({required this.live, required this.style, required this.preview});
  final ShopLive live;
  final StageStyle style;
  final bool preview;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.md),
          onTap: preview
              ? null
              : () {
                  HapticFeedback.lightImpact();
                  context.push('/live/viewer/${live.streamId}');
                },
          child: GlassPanel(
            style: style,
            radius: AppRadius.md,
            padding: const EdgeInsets.fromLTRB(10, 7, 8, 7),
            child: Row(
              children: [
                const Icon(Icons.videocam_rounded, size: 16, color: AppColors.brandPink),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    live.title.isEmpty ? 'The seller is live now' : live.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.small(style.fg).copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(color: AppColors.brandPink, borderRadius: BorderRadius.circular(AppRadius.sm)),
                  child: Text('Watch live', style: AppTypography.small(Colors.white).copyWith(fontWeight: FontWeight.w700)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ActionRail extends StatelessWidget {
  const _ActionRail({required this.style, required this.preview, required this.shop, required this.onShare, this.open3d});
  final StageStyle style;
  final bool preview;
  final Shop3D shop;
  final VoidCallback onShare;
  final VoidCallback? open3d;

  @override
  Widget build(BuildContext context) {
    Widget item(IconData icon, String label, VoidCallback? onTap) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _CircleButton(style: style, icon: icon, tooltip: label, onTap: preview ? null : onTap),
              const SizedBox(height: 3),
              Text(label, style: AppTypography.caption(style.fgSecondary).copyWith(fontSize: 10)),
            ],
          ),
        );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (open3d != null) item(Icons.view_in_ar_rounded, '3D', open3d),
        item(Icons.storefront_outlined, 'Store', () => context.push('/shops/${shop.id}')),
        item(Icons.ios_share_rounded, 'Share', onShare),
        item(Icons.bookmarks_outlined, 'Saved', () => context.push('/shops/saved')),
        item(Icons.add_business_outlined, 'Sell', () => context.push('/shops/setup')),
      ],
    );
  }
}

class _ProductStrip extends StatelessWidget {
  const _ProductStrip({required this.products, required this.current, required this.style, required this.onPick});
  final List<ShopProduct> products;
  final ShopProduct current;
  final StageStyle style;
  final ValueChanged<ShopProduct> onPick;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 58,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        itemCount: products.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final p = products[i];
          final on = p.id == current.id;
          return Semantics(
            button: true,
            selected: on,
            label: p.name,
            child: GestureDetector(
              onTap: () {
                HapticFeedback.selectionClick();
                onPick(p);
              },
              child: AnimatedScale(
                scale: on ? 1 : 0.92,
                duration: const Duration(milliseconds: 150),
                child: Container(
                  width: 50,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    border: Border.all(color: on ? style.accent : style.hairline, width: on ? 1.6 : 1),
                    boxShadow: on ? AppShadows.glow(style.accent, radius: 10, spread: 0) : null,
                  ),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(AppRadius.md - 1),
                        child: StageImage(url: p.gallery.isEmpty ? '' : p.gallery.first, style: style, cacheWidth: 150),
                      ),
                      if (p.has3d)
                        Positioned(
                          right: 2,
                          bottom: 2,
                          child: Container(
                            padding: const EdgeInsets.all(2),
                            decoration: BoxDecoration(color: style.accent, borderRadius: BorderRadius.circular(AppRadius.xs)),
                            child: const Icon(Icons.view_in_ar_rounded, size: 10, color: Colors.white),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _CircleButton extends StatelessWidget {
  const _CircleButton({required this.style, required this.icon, required this.tooltip, this.onTap});
  final StageStyle style;
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap == null
            ? null
            : () {
                HapticFeedback.lightImpact();
                onTap!();
              },
        child: GlassPanel(
          style: style,
          radius: AppRadius.full,
          padding: const EdgeInsets.all(9),
          child: Icon(icon, size: 19, color: style.fg),
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.style, required this.icon, required this.text, this.action});
  final StageStyle style;
  final IconData icon;
  final String text;
  final (String, VoidCallback)? action;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 36, color: style.fgMuted),
            const SizedBox(height: 10),
            Text(text, textAlign: TextAlign.center, style: AppTypography.body(style.fgSecondary)),
            if (action != null) ...[
              const SizedBox(height: 14),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor: style.fg,
                  side: BorderSide(color: style.hairline),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                ),
                onPressed: action!.$2,
                child: Text(action!.$1),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

String _compact(int n) {
  if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
  if (n >= 1000) return '${(n / 1000).toStringAsFixed(n >= 10000 ? 0 : 1)}K';
  return '$n';
}
