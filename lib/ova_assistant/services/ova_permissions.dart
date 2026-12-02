import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../shared/permissions/oneova_permissions.dart';

/// Asks for a runtime permission with a short, plain explanation first.
/// Returns true when the permission is granted (or limited).
class OvaPermissions {
  static Future<bool> ensure(
    BuildContext? context,
    Permission permission, {
    required String title,
    required String why,
  }) {
    // One shared memory of what was asked (see OneovaPermissions).
    final known = <Permission, AppPermission>{
      Permission.microphone: AppPermission.microphone,
      Permission.camera: AppPermission.camera,
      Permission.photos: AppPermission.photos,
      Permission.contacts: AppPermission.contacts,
      Permission.locationWhenInUse: AppPermission.location,
      Permission.location: AppPermission.location,
      Permission.notification: AppPermission.notifications,
      Permission.bluetoothConnect: AppPermission.bluetooth,
    };
    final key = known[permission]?.name ?? permission.toString();
    return OneovaPermissions.instance.ensureRaw(context, permission, key: key, title: title, why: why);
  }
}
