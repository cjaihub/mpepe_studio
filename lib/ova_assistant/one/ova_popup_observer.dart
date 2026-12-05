import 'package:flutter/widgets.dart';

/// Counts dialogs and sheets on a navigator, so the bottom bar can step aside.
class OvaPopupObserver extends NavigatorObserver {
  static final ValueNotifier<int> depth = ValueNotifier<int>(0);

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PopupRoute) depth.value++;
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PopupRoute && depth.value > 0) depth.value--;
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PopupRoute && depth.value > 0) depth.value--;
  }
}
