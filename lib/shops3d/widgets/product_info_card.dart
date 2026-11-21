import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../shared/theme/app_theme.dart';
import '../../social_hub/biz_commerce/checkout_screen.dart' show formatMoney;
import '../data/shop3d_repository.dart';
import '../models/shop_models.dart';
import 'stage_style.dart';

/// Compact floating commerce card: name, price, discount, stock, options and
/// the buy actions. Prices shown here are display only — checkout re-prices
/// on the server.
class ProductInfoCard extends ConsumerWidget {
  const ProductInfoCard({
    super.key,
    required this.product,
    required this.style,
    required this.variant,
    required this.onVariant,
    required this.onBuy,
    this.onOpen,
    this.isOwner = false,
    this.preview = false,
  });

  final ShopProduct product;
  final StageStyle style;
  final ProductVariant? variant;
  final ValueChanged<ProductVariant> onVariant;
  final VoidCallback onBuy;
  final VoidCallback? onOpen;
  final bool isOwner;

  /// Seller preview: actions are shown but do nothing.
  final bool preview;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = product;
    final pct = p.discountPercent;
    final soldOut = p.soldOut || (variant?.soldOut ?? false);
    final saved = ref.watch(productSavedProvider(p.id)).value ?? false;

    return GlassPanel(
      style: style,
      strong: true,
      padding: const EdgeInsets.fromLTRB(12, 11, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onOpen,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(p.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.title3(style.fg).copyWith(fontSize: 14.5)),
                ),
                if (onOpen != null) Icon(Icons.chevron_right_rounded, size: 18, color: style.fgMuted),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              Text(formatMoney(p.price, p.currency), style: AppTypography.metric(style.fg).copyWith(fontSize: 19)),
              if (pct != null) ...[
                Text(
                  formatMoney(p.compareAtPrice!, p.currency),
                  style: AppTypography.small(style.fgMuted).copyWith(decoration: TextDecoration.lineThrough),
                ),
                StagePill(label: '-$pct%', color: AppColors.brandPink),
              ],
              if (p.condition?.isUsed == true)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppRadius.full),
                    border: Border.all(color: style.hairline),
                  ),
                  child: Text('Used · ${p.condition!.grade.label}', style: AppTypography.caption(style.fgSecondary)),
                ),
            ],
          ),
          const SizedBox(height: 4),
          _StockLine(product: p, variant: variant, style: style),
          if (p.variants.isNotEmpty) ...[
            const SizedBox(height: 10),
            _VariantPicker(product: p, selected: variant, style: style, onPick: onVariant),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 40,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.brandBlue,
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: style.hairline,
                      disabledForegroundColor: style.fgMuted,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
                      textStyle: AppTypography.callout(Colors.white),
                    ),
                    onPressed: (isOwner || soldOut || p.price <= 0 || preview)
                        ? null
                        : () {
                            HapticFeedback.lightImpact();
                            onBuy();
                          },
                    icon: Icon(isOwner ? Icons.storefront_outlined : Icons.shopping_bag_outlined, size: 17),
                    label: Text(isOwner ? 'Your product' : (soldOut ? 'Sold out' : 'Buy now')),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _SquareButton(
                style: style,
                icon: saved ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
                color: saved ? AppColors.brandPink : style.fg,
                tooltip: saved ? 'Saved' : 'Save',
                onTap: (preview || isOwner)
                    ? null
                    : () async {
                        HapticFeedback.lightImpact();
                        try {
                          final now = await ref.read(shop3dRepositoryProvider).toggleSaved(p);
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(now ? 'Saved to your list' : 'Removed from saved')),
                            );
                          }
                        } on StateError catch (e) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
                          }
                        }
                      },
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _StockLine extends StatelessWidget {
  const _StockLine({required this.product, required this.variant, required this.style});
  final ShopProduct product;
  final ProductVariant? variant;
  final StageStyle style;

  @override
  Widget build(BuildContext context) {
    final stock = variant?.stock ?? product.stock;
    final (String text, Color color) = switch (stock) {
      _ when product.soldOut || (variant?.soldOut ?? false) => ('Sold out', AppColors.brandPink),
      final int n when n <= 5 => ('Only $n left', AppColors.brandPink),
      final int n => ('$n in stock', style.fgSecondary),
      null => ('In stock', style.fgSecondary),
    };
    return Row(
      children: [
        Container(width: 6, height: 6, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 6),
        Text(text, style: AppTypography.small(color)),
      ],
    );
  }
}

class _VariantPicker extends StatelessWidget {
  const _VariantPicker({required this.product, required this.selected, required this.style, required this.onPick});
  final ShopProduct product;
  final ProductVariant? selected;
  final StageStyle style;
  final ValueChanged<ProductVariant> onPick;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final v in product.variants)
          Semantics(
            button: true,
            selected: v.id == selected?.id,
            label: v.soldOut ? '${v.name}, sold out' : v.name,
            child: GestureDetector(
              onTap: () {
                HapticFeedback.selectionClick();
                onPick(v);
              },
              child: v.swatch != null ? _swatch(v) : _chip(v),
            ),
          ),
      ],
    );
  }

  Widget _swatch(ProductVariant v) {
    final on = v.id == selected?.id;
    return Tooltip(
      message: v.name,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        width: 26,
        height: 26,
        padding: const EdgeInsets.all(2.5),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: on ? style.accent : style.hairline, width: on ? 2 : 1),
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(color: v.swatch, shape: BoxShape.circle),
          child: v.soldOut ? Icon(Icons.close_rounded, size: 12, color: style.fgMuted) : null,
        ),
      ),
    );
  }

  Widget _chip(ProductVariant v) {
    final on = v.id == selected?.id;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: on ? style.accent : Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: on ? style.accent : style.hairline),
      ),
      child: Text(
        v.name,
        style: AppTypography.small(on ? Colors.white : (v.soldOut ? style.fgMuted : style.fg)).copyWith(
          decoration: v.soldOut ? TextDecoration.lineThrough : null,
        ),
      ),
    );
  }
}

class _SquareButton extends StatelessWidget {
  const _SquareButton({required this.style, required this.icon, required this.color, required this.tooltip, this.onTap});
  final StageStyle style;
  final IconData icon;
  final Color color;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: style.hairline),
          ),
          child: Icon(icon, size: 19, color: color),
        ),
      ),
    );
  }
}
