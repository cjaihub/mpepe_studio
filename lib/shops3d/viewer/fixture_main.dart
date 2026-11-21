import 'package:flutter/material.dart';

import '../../shared/theme/app_theme.dart';
import 'viewer_fixture.dart';

/// Stand-alone entry for the buyer viewer test page (no Firebase, no server):
///
///     flutter run -t lib/shops3d/viewer/fixture_main.dart
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    MaterialApp(
      title: 'Oneova viewer test page',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      home: const ViewerFixtureScreen(),
    ),
  );
}
