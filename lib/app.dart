import 'package:material_ui/material_ui.dart';

import 'app_preferences.dart';
import 'app_theme.dart';
import 'ui/home.dart';
import 'wire.dart';

class NearwireApp extends StatefulWidget {
  const NearwireApp({
    super.key,
    this.preferences,
    this.customChrome = false,
    this.preview,
  });

  final AppPreferences? preferences;
  final bool customChrome;
  @visibleForTesting
  final Wire? preview;

  @override
  State<NearwireApp> createState() => _NearwireAppState();
}

class _NearwireAppState extends State<NearwireApp> {
  late final _preferences = widget.preferences ?? AppPreferences(null);

  Future<void> _changeTheme(ThemeMode mode) async {
    await _preferences.save(theme: mode);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Nearwire',
    debugShowCheckedModeBanner: false,
    theme: nearwireTheme(Brightness.light, preview: widget.preview != null),
    darkTheme: nearwireTheme(Brightness.dark, preview: widget.preview != null),
    themeMode: _preferences.theme,
    home: NearwireHome(
      preferences: _preferences,
      onThemeChanged: _changeTheme,
      customChrome: widget.customChrome,
      preview: widget.preview,
    ),
  );
}
