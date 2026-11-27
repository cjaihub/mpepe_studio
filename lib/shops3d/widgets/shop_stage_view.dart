import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:share_plus/share_plus.dart';

import '../../backend/live_studio/session/studio_session_controller.dart' show studioMyRoleProvider;
import '../../backend/live_studio/social/studio_reactions_controller.dart';
import '../../backend/social/repositories/relationship_repository.dart';
import '../../shared/theme/app_theme.dart';
import '../data/share_ref.dart';
import '../data/shop3d_repository.dart';
import '../data/stage_show.dart';
import '../models/shop_models.dart';
import 'customization_picker.dart';
import 'live_commerce.dart';
import 'product_3d_viewer.dart';
import 'shop_map_card.dart';
import 'stage_buy_card.dart';
import 'stage_carousel.dart';
import 'stage_side_models.dart';
import 'stage_chat.dart';
import 'stage_chrome.dart';
import 'stage_live.dart';
import 'stage_style.dart';
import 'texture_picker.dart';

/// Public link for a storefront.
String shopShareUrl(String shopId) => 'https://oneova.web.app/shops/$shopId';

String productRoute(ShopProduct p, ProductVariant? v) =>
    '/shops/p/${p.id}${v == null ? '' : '?variant=${Uri.encodeQueryComponent(v.id)}'}';

String checkoutRoute(ShopProduct p, ProductVariant? v, {Map<String, String> custom = const {}}) {
  final q = <String, String>{if (v != null) 'variant': v.id, if (custom.isNotEmpty) 'custom': encodeCustomization(custom)};
  return Uri(path: '/biz/checkout/${p.id}', queryParameters: q.isEmpty ? null : q).toString();
}

/// One shop stage, full screen: the seller's live camera fills the screen
/// (the shop's own stage backdrop when nobody is live), the product floats in
/// 3D on a glowing turntable over it, and the live and shopping controls sit
/// around it in frosted glass:
///
/// * top: shop card, seller card, LIVE, viewers, close;
/// * left: 3D, colours, other items, cart;
/// * right: the product card (price, swatches, Buy now, Add to cart);
/// * bottom: chat with rising hearts, the shop's live deal, then the
///   "Say something…" bar with gift, share, like and more.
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

  /// Only the visible page runs the 3D web view and joins the live video.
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
  final _controller = Product3DController();

  /// The viewer is turning the product themselves instead of following the presenter.
  bool _explore = false;
  StageShow _show = StageShow.empty;

  /// The live this seller already opened the show for.
  String? _claimed;

  /// Latest catalog, for Ova's answers.
  List<ShopProduct> _products = const [];

  /// Ova answers while the seller is not live (created on first use).
  ShopAssistant? _ova;
  ShopAssistant get _assistant => _ova ??= ShopAssistant(shop: widget.shop, products: () => _products);

  /// Turns the turntable back on a moment after the buyer lets go.
  Timer? _resumeSpin;

  bool get _liveNow => widget.live != null && widget.active && !widget.preview;

  @override
  void dispose() {
    _resumeSpin?.cancel();
    _ova?.dispose();
    super.dispose();
  }

  ShopProduct? _current(List<ShopProduct> products) {
    if (products.isEmpty) return null;
    // On a live, viewers follow what is on air until they pick something themselves.
    final want = _productId ?? (_liveNow ? _show.activeId : null) ?? widget.shop.featuredProductId;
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

  Future<void> _share() async {
    HapticFeedback.lightImpact();
    final shop = widget.shop;
    // A tracked link: opens the app on this shop, or the store without the app.
    final url = await ShareRef.linkFor('shop', shop.id, fallback: shopShareUrl(shop.id));
    await SharePlus.instance.share(ShareParams(text: '${shop.name} on Oneova 3D Shops\n$url', subject: shop.name));
  }

  /// Reacts to the presenter: a new product on air, a jump to a named view.
  void _onShow(StageShow? prev, StageShow next, bool canPresent) {
    _show = next;
    if (!_liveNow) return;
    if (next.activeId != null && next.activeId != prev?.activeId && next.by != ref.read(shop3dRepositoryProvider).uid) {
      if (_productId != null && _productId != next.activeId) {
        // The viewer chose another product; tell them instead of pulling them away.
        final products = ref.read(shopProductsProvider(widget.shop.ownerId)).value ?? const <ShopProduct>[];
        final p = products.where((x) => x.id == next.activeId).firstOrNull;
        if (p != null) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(
              SnackBar(
                content: Text('Now showing: ${p.name}'),
                action: SnackBarAction(label: 'View', onPressed: () => setState(() => _productId = null)),
              ),
            );
        }
      } else if (mounted) {
        setState(() {});
      }
    }
    if (next.viewAt != (prev?.viewAt ?? 0) && next.view != null && !_explore && !canPresent) {
      final v = ProductView.values.where((x) => x.name == next.view).firstOrNull;
      if (v != null) _controller.show(v);
    }
  }

  /// The presenter picked a product: it goes on air for everyone.
  void _putOnAir(ShopProduct p) {
    setState(() => _productId = p.id);
    ref.read(stageShowRepositoryProvider).present(widget.shop.id, {
      'streamId': widget.live!.streamId,
      'activeId': p.id,
      'cam': null,
      'camProductId': p.id,
      'animation': null,
    });
  }

  /// Products already counted as viewed on this stage.
  final Set<String> _viewed = {};

  void _countView(ShopProduct p) {
    if (!widget.active || widget.preview || !_viewed.add(p.id)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(shop3dRepositoryProvider).trackEvent(widget.shop.id, 'view', productId: p.id);
    });
  }

  Future<void> _addToCart(ShopProduct p, ProductVariant? v) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(shop3dRepositoryProvider).addToCart(p, v);
      ref.read(shop3dRepositoryProvider).trackEvent(widget.shop.id, 'cart', productId: p.id);
      messenger.showSnackBar(
        SnackBar(
          content: Text('${p.name} added to your cart'),
          action: SnackBarAction(label: 'View', onPressed: () => showShopCartSheet(context)),
        ),
      );
    } on StateError catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _save(ShopProduct p) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final now = await ref.read(shop3dRepositoryProvider).toggleSaved(p);
      if (now) ref.read(shop3dRepositoryProvider).trackEvent(widget.shop.id, 'save', productId: p.id);
      messenger.showSnackBar(SnackBar(content: Text(now ? 'Saved to your list' : 'Removed from saved')));
    } on StateError catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  // ── Turning the product by hand ──────────────────────────────────────

  void _dragStart() {
    _resumeSpin?.cancel();
    _controller.spin(false);
    // On a live, turning it yourself stops following the presenter's camera.
    if (_liveNow && !_explore) setState(() => _explore = true);
  }

  void _dragUpdate(double dx) => _controller.turn(-dx * 0.5);

  void _dragEnd() {
    if (_liveNow) return;
    _resumeSpin = Timer(const Duration(seconds: 3), () => _controller.spin(widget.shop.stage.autoRotate));
  }

  void _followPresenter() {
    setState(() {
      _explore = false;
      _productId = null;
    });
    final pose = _show.activeId == null ? null : _show.poseFor(_show.activeId!);
    if (pose != null) _controller.pose(pose);
    _controller.spin(_show.spin ?? widget.shop.stage.autoRotate);
  }

  // ── Sheets ───────────────────────────────────────────────────────────

  /// One place for everything that is not a primary action.
  void _more(ShopProduct p) {
    final live = widget.live;
    final saved = ref.read(productSavedProvider(p.id)).value ?? false;
    final cart = ref.read(cartProvider).value ?? const [];
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: context.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl))),
      builder: (sheet) {
        Widget tile(IconData icon, String label, VoidCallback onTap) => ListTile(
          leading: Icon(icon, color: sheet.textPrimary),
          title: Text(label, style: AppTypography.callout(sheet.textPrimary)),
          onTap: () {
            Navigator.pop(sheet);
            onTap();
          },
        );
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 8),
                if (live != null) ...[
                  tile(
                    saved ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
                    saved ? 'Remove from saved' : 'Save this product',
                    () => _save(p),
                  ),
                  tile(Icons.sensors_rounded, 'Open the full live room', () => context.push('/live/viewer/${live.streamId}')),
                ],
                if (cart.isNotEmpty)
                  tile(Icons.shopping_bag_outlined, 'Your cart (${cart.length})', () => showShopCartSheet(context)),
                if (p.has3d) tile(Icons.view_in_ar_rounded, 'Explore in 3D', () => context.push(productRoute(p, _variantOf(p)))),
                if (!_isOwner)
                  tile(
                    Icons.auto_awesome_rounded,
                    'Ask Ova about this product',
                    () => ProductPreviewScreen.open(context, widget.shop, p),
                  ),
                if (_isOwner) tile(Icons.forum_outlined, 'Shopper questions', () => showSellerChatsSheet(context, widget.shop)),
                if (widget.shop.hasPickup)
                  tile(Icons.near_me_outlined, 'Find the shop', () => showShopMapSheet(context, widget.shop)),
                tile(Icons.storefront_outlined, 'Visit store', () => context.push('/shops/${widget.shop.id}')),
                tile(Icons.bookmarks_outlined, 'Saved products', () => context.push('/shops/saved')),
                if (_isOwner)
                  tile(Icons.local_fire_department_rounded, 'Live deal', () => showLiveDealEditor(context, ref, widget.shop)),
                if (_isOwner && p.has3d)
                  tile(Icons.texture_rounded, 'Show a texture on air', () async {
                    final t = await showTexturePicker(context);
                    if (t == null) return;
                    await ref.read(shop3dRepositoryProvider).setStageTexture(p.id, ProductTexture(material: '', texture: t));
                  }),
                if (_isOwner && widget.shop.stageTexture != null)
                  tile(
                    Icons.format_color_reset_rounded,
                    'Back to the original look',
                    () => ref.read(shop3dRepositoryProvider).setStageTexture(p.id, null),
                  ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        );
      },
    );
  }

  /// All the options of a product, with their colours and what is sold out.
  void _variantsSheet(ShopProduct p) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: context.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl))),
      builder: (sheet) {
        final selected = _variantOf(p);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Colors', style: AppTypography.title3(sheet.textPrimary)),
                const SizedBox(height: 4),
                Text(p.name, style: AppTypography.small(sheet.textSecondary)),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    for (final v in p.variants)
                      Semantics(
                        button: true,
                        selected: v.id == selected?.id,
                        label: v.soldOut ? '${v.name}, sold out' : v.name,
                        excludeSemantics: true,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(AppRadius.md),
                          onTap: () {
                            HapticFeedback.selectionClick();
                            setState(() => _variants[p.id] = v);
                            Navigator.pop(sheet);
                          },
                          child: Container(
                            padding: const EdgeInsets.fromLTRB(8, 8, 12, 8),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(AppRadius.md),
                              border: Border.all(
                                color: v.id == selected?.id ? AppColors.brandBlue : sheet.border,
                                width: v.id == selected?.id ? 1.5 : 1,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (v.swatch != null) ...[
                                  Container(
                                    width: 20,
                                    height: 20,
                                    decoration: BoxDecoration(
                                      color: v.swatch,
                                      shape: BoxShape.circle,
                                      border: Border.all(color: sheet.border),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                ],
                                Text(
                                  v.name,
                                  style: AppTypography.small(v.soldOut ? sheet.textMuted : sheet.textPrimary).copyWith(
                                    fontWeight: FontWeight.w600,
                                    decoration: v.soldOut ? TextDecoration.lineThrough : null,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// The shop's other items, to put one on the stage.
  void _itemsSheet(List<ShopProduct> shelf, ShopProduct current, StageStyle style, void Function(ShopProduct) onPick) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: context.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl))),
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text('In this shop', style: AppTypography.title3(sheet.textPrimary)),
              ),
              const SizedBox(height: 12),
              ShelfCards(
                products: shelf,
                current: current,
                style: StageStyle.of(sheet, widget.shop.stage),
                onAirId: _liveNow ? _show.activeId : null,
                onTap: (x) {
                  Navigator.pop(sheet);
                  onPick(x);
                },
                onInfo: widget.preview ? null : (x) => ProductPreviewScreen.open(context, widget.shop, x),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final liveNow = _liveNow;
    final onVideo = widget.live != null && !widget.preview;
    final stageStyle = StageStyle.of(context, widget.shop.stage);
    final style = onVideo ? StageStyle.onVideo(stageStyle.accent) : stageStyle;
    // On the live's stage (host, co-host, guest) = can steer the 3D for everyone.
    final role = liveNow ? ref.watch(studioMyRoleProvider(widget.live!.streamId)).value : null;
    final canPresent = liveNow && (_isOwner || (role?.canPublish ?? false));
    if (liveNow) {
      _show = ref.watch(stageShowProvider(widget.shop.id)).value ?? _show;
      ref.listen(stageShowProvider(widget.shop.id), (prev, next) {
        if (next.value != null) _onShow(prev?.value, next.value!, canPresent);
      });
    }
    // A new live starts a fresh show: stage guests can steer it, nothing is
    // left over from the last one.
    if (liveNow && _isOwner && _claimed != widget.live!.streamId) {
      _claimed = widget.live!.streamId;
      final streamId = _claimed!;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        final current = await ref.read(stageShowRepositoryProvider).watchShow(widget.shop.id).first;
        if (current.streamId == streamId) return;
        await ref.read(stageShowRepositoryProvider).present(widget.shop.id, {
          'streamId': streamId,
          'activeId': null,
          'cam': null,
          'camProductId': null,
          'animation': null,
          'spin': null,
          'spotlight': null,
          'view': null,
          'viewAt': 0,
        });
      });
    }
    final productsAsync = widget.productsOverride != null
        ? AsyncValue.data(widget.productsOverride!)
        : ref.watch(shopProductsProvider(widget.shop.ownerId));
    final person = ref.watch(stagePersonProvider(widget.shop.ownerId)).value;

    final body = productsAsync.when(
      loading: () => Center(child: CircularProgressIndicator(color: style.accent, strokeWidth: 2)),
      error: (_, _) =>
          _Message(style: style, icon: Icons.wifi_off_rounded, text: "Couldn't load this showroom. Check your connection."),
      data: (products) {
        _products = products;
        final p = _current(products);
        if (p == null) {
          return _Message(
            style: style,
            icon: Icons.inventory_2_outlined,
            text: 'This shop is still setting up its showroom.',
            action: widget.preview ? null : ('Visit store', () => context.push('/shops/${widget.shop.id}')),
          );
        }
        _countView(p);
        final variant = _variantOf(p);
        final shelf = liveNow && _show.shelf.isNotEmpty
            ? [for (final id in _show.shelf) ...products.where((x) => x.id == id)]
            : products;
        void pick(ShopProduct x) {
          if (canPresent) return _putOnAir(x);
          // Watching a live: a card opens the full preview; the live keeps running behind it.
          if (liveNow) return ProductPreviewScreen.open(context, widget.shop, x).ignore();
          setState(() => _productId = x.id);
        }

        return _Stage(
          key: ValueKey(widget.shop.id),
          shop: widget.shop,
          products: products,
          shelf: shelf,
          product: p,
          variant: variant,
          style: style,
          active: widget.active,
          preview: widget.preview,
          isOwner: _isOwner,
          live: widget.live,
          liveNow: liveNow,
          show: liveNow ? _show : StageShow.empty,
          canPresent: canPresent,
          explore: _explore,
          controller: _controller,
          assistant: liveNow || widget.preview ? null : _assistant,
          onDragStart: _dragStart,
          onDragUpdate: _dragUpdate,
          onDragEnd: _dragEnd,
          onFollowPresenter: _followPresenter,
          onCamera: (pose) => ref.read(stageShowRepositoryProvider).present(widget.shop.id, {
            'cam': pose.toMap(),
            'camProductId': p.id,
            'spin': false,
          }),
          onPreview: (x) => ProductPreviewScreen.open(context, widget.shop, x),
          onPick: pick,
          onSwipe: (x) {
            // The presenter's swipe puts it on air; a viewer browses on their own.
            if (canPresent) return _putOnAir(x);
            setState(() {
              _productId = x.id;
              if (liveNow && x.id != _show.activeId) _explore = true;
            });
          },
          onVariant: (v) => setState(() => _variants[p.id] = v),
          onColors: () => _variantsSheet(p),
          onItems: () => _itemsSheet(shelf, p, style, pick),
          onShare: _share,
          onMore: () => _more(p),
          onSave: () => _save(p),
          onAddToCart: () => _addToCart(p, variant),
        );
      },
    );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: style.dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: ColoredBox(
        color: style.base,
        child: Stack(
          fit: StackFit.expand,
          children: [
            StageBackdropLayer(style: style),
            if (liveNow)
              Positioned.fill(
                child: SellerLiveLayer(streamId: widget.live!.streamId, hostId: widget.shop.ownerId, style: style),
              ),
            StageScrims(strong: onVideo || style.dark),
            SafeArea(
              minimum: const EdgeInsets.only(bottom: 8),
              child: BackdropGroup(
                child: Column(
                  children: [
                    _Header(
                      shop: widget.shop,
                      live: widget.live,
                      person: person,
                      style: style,
                      preview: widget.preview,
                      onClose: widget.onClose,
                    ),
                    Expanded(child: body),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The page behind the stages while the feed loads (and behind empty states).
class StageFrameBackdrop extends StatelessWidget {
  const StageFrameBackdrop({super.key, required this.dark});
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final base = dark ? AppColors.darkBackground : AppColors.lightSurface;
    return IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: base,
          gradient: RadialGradient(
            center: const Alignment(0, 0.35),
            radius: 1.1,
            colors: [
              AppColors.brandBlue.withValues(alpha: dark ? 0.20 : 0.08),
              AppColors.brandPink.withValues(alpha: dark ? 0.06 : 0.04),
              base,
            ],
            stops: const [0, 0.45, 1],
          ),
        ),
      ),
    );
  }
}

/// The on-screen keyboard is open. Read from the window: a Scaffold that
/// resizes for the keyboard removes the inset from its body's MediaQuery.
bool _keyboardUp(BuildContext context) => View.of(context).viewInsets.bottom > 0;

/// The product's textures with the one the seller is showing on air on top.
List<ProductTexture>? _onAir(Shop3D shop, ShopProduct p) {
  final st = shop.stageTexture;
  if (st == null || st.productId != p.id) return null;
  return [
    for (final t in p.textures)
      if (st.texture.material.isNotEmpty && t.material != st.texture.material) t,
    st.texture,
  ];
}

// ───────────────────────────── Header ─────────────────────────────

/// Shop and seller cards on the left; LIVE, viewers and close on the right.
class _Header extends ConsumerWidget {
  const _Header({
    required this.shop,
    required this.live,
    required this.person,
    required this.style,
    required this.preview,
    required this.onClose,
  });

  final Shop3D shop;
  final ShopLive? live;
  final StagePerson? person;
  final StageStyle style;
  final bool preview;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 0),
      child: StageTopBar(
        shop: shop,
        style: style,
        person: person,
        live: live,
        onShop: preview ? null : () => context.push('/shops/${shop.id}'),
        onSeller: preview ? null : () => context.push('/profile/${shop.ownerId}'),
        onClose: onClose,
        follow: preview ? null : _FollowBadge(sellerId: shop.ownerId),
      ),
    );
  }
}

/// Tiny Follow pill next to the seller's name: follow in one tap. Gone once following
/// (unfollow lives on their profile).
class _FollowBadge extends ConsumerWidget {
  const _FollowBadge({required this.sellerId});
  final String sellerId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final me = ref.watch(shop3dRepositoryProvider).uid;
    if (me == null || me == sellerId) return const SizedBox.shrink();
    final repo = ref.read(relationshipRepositoryProvider);
    return StreamBuilder<bool>(
      stream: repo.watchIsFollowing(me, sellerId),
      builder: (context, snap) {
        if (snap.data ?? true) return const SizedBox.shrink();
        return Semantics(
          button: true,
          label: 'Follow seller',
          excludeSemantics: true,
          child: GestureDetector(
            onTap: () {
              HapticFeedback.lightImpact();
              repo.followUser(me, sellerId);
            },
            child: Text.rich(
              TextSpan(children: [
                TextSpan(text: '  ·  ', style: AppTypography.caption(AppColors.textMuted).copyWith(fontSize: 10.5)),
                TextSpan(
                  text: 'Follow',
                  style: AppTypography.caption(AppColors.brandPink).copyWith(fontSize: 10.5, fontWeight: FontWeight.w800),
                ),
              ]),
            ),
          ),
        );
      },
    );
  }
}

// ───────────────────────────── Stage ─────────────────────────────

class _Stage extends ConsumerWidget {
  const _Stage({
    super.key,
    required this.shop,
    required this.products,
    required this.shelf,
    required this.product,
    required this.variant,
    required this.style,
    required this.active,
    required this.preview,
    required this.isOwner,
    required this.live,
    required this.liveNow,
    required this.show,
    required this.canPresent,
    required this.explore,
    required this.controller,
    required this.assistant,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
    required this.onFollowPresenter,
    required this.onCamera,
    required this.onPreview,
    required this.onPick,
    required this.onSwipe,
    required this.onVariant,
    required this.onColors,
    required this.onItems,
    required this.onShare,
    required this.onMore,
    required this.onSave,
    required this.onAddToCart,
  });

  final Shop3D shop;
  final List<ShopProduct> products;
  final List<ShopProduct> shelf;
  final ShopProduct product;
  final ProductVariant? variant;
  final StageStyle style;
  final bool active;
  final bool preview;
  final bool isOwner;
  final ShopLive? live;
  final bool liveNow;
  final StageShow show;
  final bool canPresent;
  final bool explore;
  final Product3DController controller;
  final ShopAssistant? assistant;
  final VoidCallback onDragStart;
  final ValueChanged<double> onDragUpdate;
  final VoidCallback onDragEnd;
  final VoidCallback onFollowPresenter;
  final ValueChanged<CameraPose> onCamera;
  final ValueChanged<ShopProduct> onPreview;
  final ValueChanged<ShopProduct> onPick;

  /// The buyer swiped another product into the centre.
  final ValueChanged<ShopProduct> onSwipe;
  final ValueChanged<ProductVariant> onVariant;
  final VoidCallback onColors;
  final VoidCallback onItems;
  final VoidCallback onShare;
  final VoidCallback onMore;
  final VoidCallback onSave;
  final VoidCallback onAddToCart;

  void _open(BuildContext context) {
    if (preview) return;
    HapticFeedback.lightImpact();
    context.push(productRoute(product, variant));
  }

  /// Deal banner: show what the deal is on.
  void _openDeal(BuildContext context) {
    final deal = shop.liveDeal!;
    if (deal.appliesTo(product.id)) return liveNow ? onPreview(product) : _open(context);
    final first = products.where((x) => deal.productIds.contains(x.id)).firstOrNull;
    if (first != null) onPick(first);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final streamId = liveNow ? live!.streamId : null;
    final keyboard = _keyboardUp(context);
    final requiresChoice = product.customization.any((o) => o.required);
    final saved = preview ? false : (ref.watch(productSavedProvider(product.id)).value ?? false);

    return Column(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) => _StageArea(
              stage: this,
              width: box.maxWidth,
              height: box.maxHeight,
              streamId: streamId,
              onOpen: () => _open(context),
              onBuy: () =>
                  requiresChoice ? context.push(productRoute(product, variant)) : context.push(checkoutRoute(product, variant)),
              // Required choices (size, engraving…) are made on the product page.
              onAddToCart: requiresChoice ? () => context.push(productRoute(product, variant)) : onAddToCart,
              onDeal: () => _openDeal(context),
            ),
          ),
        ),
        if (canPresent && !keyboard) ...[
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: PresenterBar(shop: shop, product: product, show: show, style: style, controller: controller, isOwner: isOwner),
          ),
          if (shelf.length > 1)
            ShelfCards(products: shelf, current: product, style: style, onAirId: show.activeId, onTap: onPick, onInfo: onPreview),
        ],
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 6, 10, 0),
          child: StageBottomBar(
            style: style,
            streamId: streamId,
            assistant: assistant,
            onShare: onShare,
            onMore: onMore,
            onSave: liveNow ? null : onSave,
            saved: saved,
            enabled: !preview,
          ),
        ),
      ],
    );
  }
}

/// Everything between the top bar and the bottom bar, sized from the space
/// available (320×568 phones up to tablets): the 360° stage in the centre,
/// a slim rail on the left, chat in the lower left, the deal pill and the
/// small product card in the lower right with hearts rising above them.
class _StageArea extends ConsumerWidget {
  const _StageArea({
    required this.stage,
    required this.width,
    required this.height,
    required this.streamId,
    required this.onOpen,
    required this.onBuy,
    required this.onAddToCart,
    required this.onDeal,
  });

  final _Stage stage;
  final double width;
  final double height;
  final String? streamId;
  final VoidCallback onOpen;
  final VoidCallback onBuy;
  final VoidCallback onAddToCart;
  final VoidCallback onDeal;

  static const double _gap = 8;

  void _details(BuildContext context) {
    final st = stage;
    showStageBuySheet(
      context,
      builder: (sheet) {
        var v = st.variant;
        return StatefulBuilder(
          builder: (sheet, setSheet) {
            return StageBuyCard(
              product: st.product,
              style: StageStyle.onVideo(st.style.accent),
              variant: v,
              onVariant: (x) {
                st.onVariant(x);
                setSheet(() => v = x);
              },
              onBuy: () {
                Navigator.pop(sheet);
                onBuy();
              },
              onAddToCart: () {
                Navigator.pop(sheet);
                onAddToCart();
              },
              onOpen: st.preview
                  ? null
                  : () {
                      Navigator.pop(sheet);
                      onOpen();
                    },
              deal: st.shop.liveDeal,
              shopRating: st.shop.rating,
              isOwner: st.isOwner,
              preview: st.preview,
            );
          },
        );
      },
    );
  }

  void _dealSheet(BuildContext context) {
    final deal = stage.shop.liveDeal!;
    showStageBuySheet(
      context,
      builder: (sheet) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          StageDealBanner(deal: deal, style: StageStyle.onVideo(stage.style.accent)),
          const SizedBox(height: 12),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.brandBlue,
              foregroundColor: AppColors.brandWhite,
              minimumSize: const Size.fromHeight(40),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
            ),
            onPressed: stage.preview
                ? null
                : () {
                    Navigator.pop(sheet);
                    onDeal();
                  },
            child: Text(deal.productIds.isEmpty ? 'Shop the deal' : 'See the deal items'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final st = stage;
    final p = st.product;
    final s = st.style;
    final onLive = streamId != null;
    // One scale from the screen: 1.0 on a 393 pt wide phone.
    final k = (width / 393).clamp(0.82, 1.2);
    final edge = 10.0 * k;
    // Typing (keyboard up) or a very short screen: just the conversation.
    final tight = height < 240 || _keyboardUp(context);

    final rail = 40.0 * k;
    final cardW = (width * 0.29).clamp(112.0, 156.0);
    final deal = st.shop.liveDeal;
    final hasDeal = deal != null && deal.active;
    // Right column: deal pill over the small card.
    // Right column: the small card, with the deal pill tucked on its top edge.
    final rightCol = 88.0 + (hasDeal ? 22.0 : 0.0);
    final chatH = tight ? height : (onLive ? (height * 0.22).clamp(84.0, 140.0) : (height * 0.1).clamp(60.0, 84.0)).toDouble();
    final chatW = math.min(width - edge * 2 - cardW - _gap, width * 0.62);

    // The carousel stands directly on the chat: no empty band between the
    // comments and the product floating over the seller's camera.
    final avail = math.max(0.0, height - chatH);
    const hintH = 30.0;
    final tableW = math.min(width * 0.6, (avail - hintH) / 1.28).clamp(130.0, 320.0).toDouble();
    final tableH = StageTurntable.heightFor(tableW);
    final carouselH = math.min(avail + tableH * 0.18, StageCarousel.heightFor(tableW) + hintH);
    // The platform's floor glow runs into the chat's faded top edge.
    // Side items stand a little higher (further back), so the centre
    // platform can sit right on the chat while the right-hand item clears
    // the product card.
    final sideLift = math.max(0.0, rightCol - chatH) + 10;
    final carouselBottom = math.max(0.0, chatH - tableH * 0.18);
    final carouselTop = math.max(0.0, height - carouselBottom - carouselH);
    final items = st.shelf.any((x) => x.id == p.id) ? st.shelf : st.products;
    final index = math.max(0, items.indexWhere((x) => x.id == p.id));

    final swatches = [
      for (final v in p.variants)
        if (v.swatch != null) v.swatch!,
    ];
    final cart = st.preview ? 0 : (ref.watch(cartProvider).value?.length ?? 0);
    final loves = onLive ? ref.watch(studioReactionsProvider(streamId!).select((r) => r.loves)) : 0;
    final handsOn = st.canPresent;
    final following = onLive && !handsOn && !st.explore;
    final hint = onLive && !handsOn && p.has3d;

    Widget viewerFor(ShopProduct x) => IgnorePointer(
          ignoring: !handsOn,
          child: Product3DViewer(
            key: ValueKey(x.id),
            product: x,
            variant: x.id == p.id ? st.variant : null,
            textures: _onAir(st.shop, x),
            style: s,
            live: st.active,
            interactive: handsOn,
            autoRotate: st.shop.stage.autoRotate,
            controller: st.controller,
            onUserCamera: st.canPresent ? st.onCamera : null,
            followPose: following ? st.show.poseFor(x.id) : null,
            spin: following ? (st.show.spin ?? st.shop.stage.autoRotate) : null,
            animation: onLive && x.modelAnimations.contains(st.show.animation) ? st.show.animation : null,
          ),
        );

    // Photos for side items until their small 3D is on screen, and the centre while it moves.
    Widget sideFor(ShopProduct x) => Product3DViewer(key: ValueKey('side_${x.id}'), product: x, style: s, live: false, autoRotate: false);

    Widget railItem(Widget b) => Padding(
      padding: EdgeInsets.symmetric(vertical: 5 * k),
      child: b,
    );

    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (!tight) ...[
          // Products carousel: the current one big in the centre, the others small at the sides.
          Positioned(
            left: 0,
            right: 0,
            bottom: carouselBottom,
            height: carouselH,
            child: StageCarousel(
              key: ValueKey('carousel_${st.shop.id}'),
              products: items,
              index: index,
              onIndex: (i) => st.onSwipe(items[i]),
              style: s,
              tableWidth: tableW,
              topInset: hintH,
              sideLift: sideLift,
              // Small spinning 3D at the sides on the page on screen only.
              sideModels: st.active && sideModelsSupported,
              centre: viewerFor,
              side: sideFor,
              onTapCentre: st.preview ? null : (onLive ? () => st.onPreview(p) : onOpen),
              onTurnStart: handsOn ? null : st.onDragStart,
              onTurnUpdate: handsOn ? null : st.onDragUpdate,
              onTurnEnd: handsOn ? null : st.onDragEnd,
            ),
          ),
          // Following the seller, or browsing / turning it yourself.
          if (hint || (onLive && !handsOn && st.explore))
            Positioned(
              left: 0,
              right: 0,
              top: carouselTop,
              child: Center(
                child: _FollowHint(style: s, exploring: st.explore, onBack: st.onFollowPresenter),
              ),
            ),
          if (onLive && st.show.spotlight != null)
            Positioned(
              left: edge + rail + _gap,
              right: edge,
              top: 8,
              child: SpotlightCard(show: st.show, style: s),
            ),
          // Slim rail, top left, clear of the carousel.
          Positioned(
            left: edge,
            top: 4,
            bottom: carouselBottom + carouselH * 0.55,
            width: rail + 8,
            child: Align(
              alignment: Alignment.topCenter,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (p.has3d)
                      railItem(
                        StageRailButton(
                          label: '3D',
                          semanticLabel: 'Open in 3D and AR',
                          style: s,
                          size: rail,
                          visual: Icon(
                            Icons.view_in_ar_rounded,
                            size: 18 * k,
                            color: Color.lerp(s.accent, AppColors.brandWhite, s.dark ? 0.45 : 0),
                          ),
                          onTap: st.preview ? null : onOpen,
                        ),
                      ),
                    if (swatches.isNotEmpty)
                      railItem(
                        StageRailButton(
                          label: 'Colors',
                          semanticLabel: 'Choose a color, ${swatches.length} options',
                          style: s,
                          size: rail,
                          visual: SwatchCluster(colors: swatches, size: 8 * k),
                          onTap: st.onColors,
                        ),
                      ),
                    if (st.shelf.length > 1 && !st.canPresent)
                      railItem(
                        StageRailButton(
                          label: 'Items',
                          semanticLabel: '${st.shelf.length} items in this shop',
                          style: s,
                          size: rail,
                          visual: Icon(Icons.grid_view_rounded, size: 16 * k, color: s.fg),
                          badge: st.shelf.length,
                          onTap: st.onItems,
                        ),
                      ),
                    if (cart > 0)
                      railItem(
                        StageRailButton(
                          label: 'Cart',
                          semanticLabel: 'Your cart, $cart items',
                          style: s,
                          size: rail,
                          visual: Icon(Icons.shopping_bag_outlined, size: 16 * k, color: s.fg),
                          badge: cart,
                          onTap: () => showShopCartSheet(context),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          // Deal pill over the small product card, lower right.
          Positioned(
            right: edge,
            bottom: 0,
            width: cardW,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Padding(
                  padding: EdgeInsets.only(top: hasDeal ? 22 : 0),
                  child: StageMiniBuyCard(
                        product: p,
                        style: s,
                        variant: st.variant,
                        onBuy: onBuy,
                        onAddToCart: onAddToCart,
                        onExpand: () => _details(context),
                        deal: st.shop.liveDeal,
                        isOwner: st.isOwner,
                        preview: st.preview,
                      )
                      .animate(key: ValueKey('card_${p.id}'))
                      .fadeIn(duration: 240.ms)
                      .slideY(begin: 0.1, end: 0, curve: Curves.easeOutCubic),
                ),
                if (hasDeal)
                  Positioned(
                    top: 0,
                    right: 8,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: StageDealPill(
                        key: ValueKey('deal_${deal.endsAt.millisecondsSinceEpoch}'),
                        deal: deal,
                        onTap: st.preview ? null : () => _dealSheet(context),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          // Hearts rise above the card on the right edge, with the like count.
          if (onLive)
            Positioned(
              right: 0,
              bottom: rightCol + 6,
              width: 52,
              height: math.min(170.0, math.max(60.0, avail * 0.45)),
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.bottomCenter,
                children: [
                  Positioned.fill(
                    child: LiveHearts(streamId: streamId!, rise: math.min(150.0, avail * 0.4)),
                  ),
                  if (loves > 0) StageLikeCount(count: loves, style: s),
                ],
              ),
            ),
        ],
        // Chat, lower left (the whole width while typing).
        if (!st.preview && st.active)
          Positioned(
            left: edge,
            width: tight ? width - edge * 2 : chatW,
            bottom: 0,
            height: tight ? height : chatH,
            child: onLive
                ? StageLiveChat(streamId: streamId!, shop: st.shop, style: s)
                : (st.assistant != null ? StageOvaChat(assistant: st.assistant!, style: s) : const SizedBox.shrink()),
          ),
      ],
    );
  }
}

/// Live viewers: who is turning the product — the presenter, or you.
class _FollowHint extends StatelessWidget {
  const _FollowHint({required this.style, required this.exploring, required this.onBack});
  final StageStyle style;
  final bool exploring;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: exploring,
      label: exploring ? 'Browsing on your own. Tap to go back to the live item' : 'Following the seller',
      excludeSemantics: true,
      child: GestureDetector(
        onTap: exploring
            ? () {
                HapticFeedback.selectionClick();
                onBack();
              }
            : null,
        child: StageGlass(
          style: style,
          radius: AppRadius.full,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(exploring ? Icons.podcasts_rounded : Icons.threesixty_rounded, size: 13, color: style.fg),
              const SizedBox(width: 5),
              Text(
                exploring ? 'Back to live item' : 'Drag the platform to turn it',
                style: AppTypography.caption(style.fg).copyWith(fontWeight: FontWeight.w600),
              ),
            ],
          ),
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
