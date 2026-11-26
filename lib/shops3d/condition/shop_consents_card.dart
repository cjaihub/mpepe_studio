import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../shared/theme/app_theme.dart';
import '../models/scan_models.dart';

/// The seller's two separate permissions (both off until they turn them on).
/// Used in the shop setup step and again whenever the seller reopens shop setup.
class ShopConsentsCard extends StatelessWidget {
  const ShopConsentsCard({super.key, required this.value, required this.onChanged, this.enabled = true});

  final ShopConsents value;
  final ValueChanged<ShopConsents> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    Widget tile({
      required Key key,
      required String title,
      required String body,
      required bool on,
      required ValueChanged<bool> set,
    }) =>
        SwitchListTile.adaptive(
          key: key,
          contentPadding: EdgeInsets.zero,
          value: on,
          activeTrackColor: AppColors.brandBlue,
          title: Text(title, style: AppTypography.callout(context.textPrimary)),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(body, style: AppTypography.caption(context.textSecondary)),
          ),
          onChanged: enabled
              ? (v) {
                  HapticFeedback.selectionClick();
                  set(v);
                }
              : null,
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        tile(
          key: const ValueKey('consent-train'),
          title: 'Help improve Oneova 3D',
          body: "Oneova may use your listing photos and 3D scans to train its own 3D models, so 3D gets "
              'better for every shop.',
          on: value.trainModels,
          set: (v) => onChanged(ShopConsents(trainModels: v, shareScans: value.shareScans)),
        ),
        Divider(height: 12, color: context.border),
        tile(
          key: const ValueKey('consent-share'),
          title: 'Share scans of new items',
          body: 'When you scan a new, unused item, other sellers of the same item can reuse the 3D model '
              'instead of scanning again. Used or second-hand items are never shared. You stay the owner. '
              'Models already shared stay in the library, even if you later delete the listing or your shop; '
              'turning this off stops new ones from being shared.',
          on: value.shareScans,
          set: (v) => onChanged(ShopConsents(trainModels: value.trainModels, shareScans: v)),
        ),
        const SizedBox(height: 6),
        Text('Both are optional and you can change them any time in shop setup.',
            style: AppTypography.caption(context.textMuted)),
      ],
    );
  }
}
