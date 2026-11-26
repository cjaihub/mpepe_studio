import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../shared/theme/app_theme.dart';
import '../data/currencies.dart' show formatShopPrice;
import '../models/scan_models.dart';
import '../models/shop_models.dart';
import 'stage_chrome.dart';
import 'stage_style.dart';

/// The floating glass product card on the live stage: name, rating, price
/// (with the compare-at price and discount, or the live deal), condition and
/// where the 3D came from, colour swatches, then Buy now and Add to cart.
///
/// Prices are display only; checkout re-prices on the server.
class StageBuyCard extends StatelessWidget {
  const StageBuyCard({
    super.key,
    required this.product,
    required this.style,
    required this.variant,
    required this.onVariant,
    required this.onBuy,
    this.onAddToCart,
    this.onOpen,
    this.deal,
    this.shopRating,
    this.isOwner = false,
    this.preview = false,
  });

  final ShopProduct product;
  final StageStyle style;
  final ProductVariant? variant;
  final ValueChanged<ProductVariant> onVariant;
  final VoidCallback onBuy;
  final VoidCallback? onAddToCart;

  /// Opens the full product page (tap on the name).
  final VoidCallback? onOpen;
  final LiveDeal? deal;

  /// Shown when the product has no reviews of its own yet.
  final double? shopRating;
  final bool isOwner;

  /// Seller preview: real layout, inert actions.
  final bool preview;

  @override
  Widget build(BuildContext context) {
    final p = product;
    final s = style;
    final onDeal = deal != null && deal!.appliesTo(p.id);
    final price = onDeal ? deal!.priceFor(p.price, p.currency) : p.price;
    final listPrice = onDeal ? p.price : p.compareAtPrice;
    final pct = onDeal ? deal!.percentOff : p.discountPercent;
    final soldOut = p.soldOut || (variant?.soldOut ?? false);
    final canBuy = !isOwner && !soldOut && p.price > 0 && !preview;
    final rating = p.rating ?? shopRating;
    final swatches = [for (final v in p.variants) if (v.swatch != null) v];
    final scanned = p.modelSource == ModelSource.scan;
    final condition = p.condition;

    return StageGlass(
      style: s,
      radius: AppRadius.lg,
      tint: AppColors.brandBlue,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            button: onOpen != null,
            label: 'Open ${p.name}',
            excludeSemantics: true,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onOpen,
              child: Text(
                p.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.title3(s.fg).copyWith(fontSize: 15, height: 1.25, letterSpacing: -0.2),
              ),
            ),
          ),
          if (rating != null) ...[
            const SizedBox(height: 4),
            _RatingLine(rating: rating, count: p.rating == null ? 0 : p.reviewCount, style: s, shopWide: p.rating == null),
          ],
          const SizedBox(height: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              formatShopPrice(price, p.currency),
              style: AppTypography.metric(s.fg).copyWith(fontSize: 21, fontWeight: FontWeight.w800, letterSpacing: -0.4),
            ),
          ),
          if (pct != null && listPrice != null) ...[
            const SizedBox(height: 2),
            Row(
              children: [
                Flexible(
                  child: Text(
                    formatShopPrice(listPrice, p.currency),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.small(s.fgSecondary).copyWith(
                      decoration: TextDecoration.lineThrough,
                      decorationColor: s.fgSecondary,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(color: AppColors.brandPink, borderRadius: BorderRadius.circular(AppRadius.xs)),
                  child: Text(
                    '-$pct%',
                    style: AppTypography.micro(AppColors.brandWhite).copyWith(fontWeight: FontWeight.w900, fontSize: 10.5),
                  ),
                ),
              ],
            ),
          ],
          if ((condition?.isUsed ?? false) || scanned) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: [
                if (condition != null && condition.isUsed) _Tag(icon: Icons.fact_check_outlined, label: 'Used · ${condition.grade.label}', style: s),
                if (scanned) _Tag(icon: Icons.videocam_outlined, label: ModelSource.scan.label, style: s, accent: true),
              ],
            ),
          ],
          if (soldOut || (variant?.stock ?? p.stock ?? 99) <= 5) ...[
            const SizedBox(height: 6),
            Text(
              soldOut ? 'Sold out' : 'Only ${variant?.stock ?? p.stock} left',
              style: AppTypography.caption(AppColors.brandPink).copyWith(fontWeight: FontWeight.w700),
            ),
          ],
          if (swatches.isNotEmpty) ...[
            const SizedBox(height: 10),
            _Swatches(swatches: swatches, selected: variant, style: s, onPick: onVariant),
          ],
          const SizedBox(height: 12),
          _BuyButton(
            label: isOwner ? 'Your product' : (soldOut ? 'Sold out' : 'Buy now'),
            icon: isOwner ? Icons.storefront_outlined : Icons.shopping_cart_rounded,
            onTap: canBuy ? onBuy : null,
            style: s,
          ),
          if (onAddToCart != null && !isOwner) ...[
            const SizedBox(height: 8),
            _CartButton(onTap: canBuy ? onAddToCart : null, style: s),
          ],
        ],
      ),
    );
  }
}

class _RatingLine extends StatelessWidget {
  const _RatingLine({required this.rating, required this.count, required this.style, required this.shopWide});
  final double rating;
  final int count;
  final StageStyle style;

  /// The shop's rating stands in until the product has reviews.
  final bool shopWide;

  @override
  Widget build(BuildContext context) {
    final reviews = count > 0 ? '(${compactCount(count)} ${count == 1 ? 'review' : 'reviews'})' : (shopWide ? 'shop rating' : '');
    return Semantics(
      label: 'Rated ${rating.toStringAsFixed(1)} out of 5${count > 0 ? ', $count reviews' : ''}',
      excludeSemantics: true,
      child: Row(
        children: [
          const Icon(Icons.star_rounded, size: 15, color: AppColors.ratingGold),
          const SizedBox(width: 3),
          Text(rating.toStringAsFixed(1), style: AppTypography.small(AppColors.ratingGold).copyWith(fontWeight: FontWeight.w800)),
          if (reviews.isNotEmpty) ...[
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                reviews,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.caption(style.fgSecondary),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag({required this.icon, required this.label, required this.style, this.accent = false});
  final IconData icon;
  final String label;
  final StageStyle style;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final c = accent ? Color.lerp(AppColors.brandBlue, AppColors.brandWhite, style.dark ? 0.55 : 0)! : style.fgSecondary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: (accent ? AppColors.brandBlue : style.fg).withValues(alpha: accent ? 0.22 : 0.08),
        borderRadius: BorderRadius.circular(AppRadius.full),
        border: Border.all(color: (accent ? AppColors.brandBlue : style.fg).withValues(alpha: 0.28)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: c),
          const SizedBox(width: 3),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.micro(c).copyWith(fontWeight: FontWeight.w700, fontSize: 10),
            ),
          ),
        ],
      ),
    );
  }
}

class _Swatches extends StatelessWidget {
  const _Swatches({required this.swatches, required this.selected, required this.style, required this.onPick});
  final List<ProductVariant> swatches;
  final ProductVariant? selected;
  final StageStyle style;
  final ValueChanged<ProductVariant> onPick;

  @override
  Widget build(BuildContext context) {
    const max = 5;
    final shown = swatches.take(max).toList();
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final v in shown)
          Semantics(
            button: true,
            selected: v.id == selected?.id,
            label: v.soldOut ? '${v.name}, sold out' : v.name,
            excludeSemantics: true,
            child: GestureDetector(
              onTap: () {
                HapticFeedback.selectionClick();
                onPick(v);
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                width: 24,
                height: 24,
                padding: const EdgeInsets.all(2.5),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: v.id == selected?.id ? (style.dark ? AppColors.brandWhite : AppColors.brandBlue) : style.hairline,
                    width: v.id == selected?.id ? 2 : 1,
                  ),
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: v.swatch,
                    shape: BoxShape.circle,
                    border: Border.all(color: style.hairline),
                  ),
                  child: v.soldOut ? Icon(Icons.close_rounded, size: 11, color: style.fgMuted) : null,
                ),
              ),
            ),
          ),
        if (swatches.length > max)
          Text('+${swatches.length - max}', style: AppTypography.caption(style.fgSecondary).copyWith(fontWeight: FontWeight.w700)),
      ],
    );
  }
}

class _BuyButton extends StatefulWidget {
  const _BuyButton({required this.label, required this.icon, required this.onTap, required this.style});
  final String label;
  final IconData icon;
  final VoidCallback? onTap;
  final StageStyle style;

  @override
  State<_BuyButton> createState() => _BuyButtonState();
}

class _BuyButtonState extends State<_BuyButton> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final on = widget.onTap != null;
    return Semantics(
      button: true,
      enabled: on,
      label: widget.label,
      excludeSemantics: true,
      child: GestureDetector(
        onTapDown: on ? (_) => setState(() => _down = true) : null,
        onTapCancel: on ? () => setState(() => _down = false) : null,
        onTapUp: on ? (_) => setState(() => _down = false) : null,
        onTap: on
            ? () {
                HapticFeedback.mediumImpact();
                widget.onTap!();
              }
            : null,
        child: AnimatedScale(
          scale: _down ? 0.96 : 1,
          duration: const Duration(milliseconds: 120),
          child: Container(
            height: 40,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.md),
              gradient: on
                  ? LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color.lerp(AppColors.brandBlue, AppColors.brandWhite, 0.14)!, AppColors.brandBlue],
                    )
                  : null,
              color: on ? null : widget.style.hairline,
              border: Border.all(color: on ? AppColors.brandWhite.withValues(alpha: 0.2) : widget.style.hairline),
              boxShadow: on ? [BoxShadow(color: AppColors.brandBlue.withValues(alpha: 0.5), blurRadius: 16, offset: const Offset(0, 4))] : null,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(widget.icon, size: 17, color: on ? AppColors.brandWhite : widget.style.fgMuted),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.callout(on ? AppColors.brandWhite : widget.style.fgMuted).copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CartButton extends StatelessWidget {
  const _CartButton({required this.onTap, required this.style});
  final VoidCallback? onTap;
  final StageStyle style;

  @override
  Widget build(BuildContext context) {
    final on = onTap != null;
    final fg = on ? style.fg : style.fgMuted;
    return Semantics(
      button: true,
      enabled: on,
      label: 'Add to cart',
      excludeSemantics: true,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.md),
          onTap: on
              ? () {
                  HapticFeedback.lightImpact();
                  onTap!();
                }
              : null,
          child: Container(
            height: 36,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.md),
              color: style.fg.withValues(alpha: 0.06),
              border: Border.all(color: style.fg.withValues(alpha: 0.22)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.add_shopping_cart_rounded, size: 16, color: fg),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    'Add to cart',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.small(fg).copyWith(fontWeight: FontWeight.w600, fontSize: 12.5),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The small glass product card on the live stage: colour dot (or photo),
/// one-line name, price with the struck price and discount, a small Buy and
/// an add-to-cart icon. Tapping the card opens the full details
/// ([StageBuyCard]) in a sheet.
class StageMiniBuyCard extends StatelessWidget {
  const StageMiniBuyCard({
    super.key,
    required this.product,
    required this.style,
    required this.variant,
    required this.onBuy,
    required this.onExpand,
    this.onAddToCart,
    this.deal,
    this.isOwner = false,
    this.preview = false,
  });

  final ShopProduct product;
  final StageStyle style;
  final ProductVariant? variant;
  final VoidCallback onBuy;

  /// Opens the full details sheet.
  final VoidCallback? onExpand;
  final VoidCallback? onAddToCart;
  final LiveDeal? deal;
  final bool isOwner;
  final bool preview;

  @override
  Widget build(BuildContext context) {
    final p = product;
    final s = style;
    final onDeal = deal != null && deal!.appliesTo(p.id);
    final price = onDeal ? deal!.priceFor(p.price, p.currency) : p.price;
    final listPrice = onDeal ? p.price : p.compareAtPrice;
    final pct = onDeal ? deal!.percentOff : p.discountPercent;
    final soldOut = p.soldOut || (variant?.soldOut ?? false);
    final canBuy = !isOwner && !soldOut && p.price > 0 && !preview;
    final thumb = p.gallery.isEmpty ? '' : p.gallery.first;

    Widget lead() {
      if (variant?.swatch != null) {
        return Container(
          width: 14,
          height: 14,
          decoration: BoxDecoration(
            color: variant!.swatch,
            shape: BoxShape.circle,
            border: Border.all(color: AppColors.brandWhite.withValues(alpha: 0.8), width: 1.5),
          ),
        );
      }
      if (thumb.isNotEmpty) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: SizedBox(width: 18, height: 18, child: StageImage(url: thumb, style: s, cacheWidth: 54)),
        );
      }
      return Icon(Icons.shopping_bag_outlined, size: 16, color: s.fgSecondary);
    }

    return StageGlass(
      style: s,
      radius: AppRadius.md,
      tint: AppColors.brandBlue,
      padding: const EdgeInsets.fromLTRB(7, 6, 7, 7),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: onExpand != null,
            label: '${p.name}, ${formatShopPrice(price, p.currency)}. Show details',
            excludeSemantics: true,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onExpand == null
                  ? null
                  : () {
                      HapticFeedback.selectionClick();
                      onExpand!();
                    },
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      lead(),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          p.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.small(s.fg).copyWith(fontWeight: FontWeight.w700, fontSize: 11),
                        ),
                      ),
                      if (onExpand != null) Icon(Icons.keyboard_arrow_up_rounded, size: 14, color: s.fgSecondary),
                    ],
                  ),
                  const SizedBox(height: 3),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Row(
                      children: [
                        Text(
                          formatShopPrice(price, p.currency),
                          style: AppTypography.callout(s.fg).copyWith(fontWeight: FontWeight.w800, fontSize: 13, letterSpacing: -0.2),
                        ),
                        if (pct != null && listPrice != null) ...[
                          const SizedBox(width: 5),
                          Text(
                            formatShopPrice(listPrice, p.currency),
                            style: AppTypography.micro(s.fgSecondary).copyWith(
                              fontSize: 10,
                              decoration: TextDecoration.lineThrough,
                              decorationColor: s.fgSecondary,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                            decoration: BoxDecoration(color: AppColors.brandPink, borderRadius: BorderRadius.circular(AppRadius.xs)),
                            child: Text(
                              '-$pct%',
                              style: AppTypography.micro(AppColors.brandWhite).copyWith(fontWeight: FontWeight.w900, fontSize: 9),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: _MiniBuy(
                  label: isOwner ? 'Yours' : (soldOut ? 'Sold out' : 'Buy'),
                  onTap: canBuy ? onBuy : null,
                  style: s,
                ),
              ),
              if (onAddToCart != null && !isOwner) ...[
                const SizedBox(width: 6),
                Tooltip(
                  message: 'Add to cart',
                  child: Semantics(
                    button: true,
                    label: 'Add to cart',
                    excludeSemantics: true,
                    child: GestureDetector(
                      onTap: canBuy
                          ? () {
                              HapticFeedback.lightImpact();
                              onAddToCart!();
                            }
                          : null,
                      child: Container(
                        width: 26,
                        height: 26,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(AppRadius.sm),
                          color: s.fg.withValues(alpha: 0.08),
                          border: Border.all(color: s.fg.withValues(alpha: 0.22)),
                        ),
                        child: Icon(Icons.add_shopping_cart_rounded, size: 13, color: canBuy ? s.fg : s.fgMuted),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _MiniBuy extends StatelessWidget {
  const _MiniBuy({required this.label, required this.onTap, required this.style});
  final String label;
  final VoidCallback? onTap;
  final StageStyle style;

  @override
  Widget build(BuildContext context) {
    final on = onTap != null;
    return Semantics(
      button: true,
      enabled: on,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: on
            ? () {
                HapticFeedback.mediumImpact();
                onTap!();
              }
            : null,
        child: Container(
          height: 26,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.sm),
            color: on ? AppColors.brandBlue : style.hairline,
            boxShadow: on ? [BoxShadow(color: AppColors.brandBlue.withValues(alpha: 0.45), blurRadius: 10, offset: const Offset(0, 3))] : null,
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.small(on ? AppColors.brandWhite : style.fgMuted).copyWith(fontWeight: FontWeight.w800, fontSize: 11),
          ),
        ),
      ),
    );
  }
}

/// Full product details over the stage: the same [StageBuyCard] content on a
/// dark sheet, so the live keeps playing behind it.
Future<void> showStageBuySheet(BuildContext context, {required WidgetBuilder builder}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.darkSurface,
    barrierColor: AppColors.brandBlack.withValues(alpha: 0.35),
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl))),
    builder: (sheet) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 36,
              height: 4,
              margin: const EdgeInsets.only(bottom: 12),
              decoration: BoxDecoration(color: AppColors.textMuted, borderRadius: BorderRadius.circular(AppRadius.full)),
            ),
            builder(sheet),
          ],
        ),
      ),
    ),
  );
}
