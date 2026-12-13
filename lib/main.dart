import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

import 'app.dart';
import 'app_preferences.dart';
import 'platform_files.dart';
import 'private_store.dart';

export 'app.dart' show NearwireApp;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows) {
    await windowManager.ensureInitialized();
    await windowManager.setTitleBarStyle(
      TitleBarStyle.hidden,
      windowButtonVisibility: false,
    );
    await windowManager.setMinimumSize(const Size(380, 520));
  }

  final preferences = AppPreferences(PrivateStore(await privateDirectory()));
  try {
    await preferences.load();
  } on FormatException {
    // A malformed preference file can be replaced by completing setup.
  } on FileSystemException {
    // Let setup surface any persistent storage failure when saving.
  }
  runApp(
    NearwireApp(preferences: preferences, customChrome: Platform.isWindows),
  );
}
