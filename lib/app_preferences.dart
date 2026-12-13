import 'package:material_ui/material_ui.dart';

import 'private_store.dart';

class AppPreferences {
  AppPreferences(this.store);

  final PrivateStore? store;
  static const _file = 'appearance-and-setup.json';

  ThemeMode theme = ThemeMode.system;
  String? deviceName;
  bool setupComplete = false;

  Future<void> load() async {
    final data = await store?.read(_file);
    theme =
        ThemeMode.values
            .where((mode) => mode.name == data?['theme'])
            .firstOrNull ??
        ThemeMode.system;
    final name = data?['deviceName'];
    if (name is String && validDeviceName(name)) deviceName = name;
    setupComplete = data?['setupComplete'] == true;
  }

  Future<void> save({
    ThemeMode? theme,
    String? deviceName,
    bool? setupComplete,
  }) async {
    final nextTheme = theme ?? this.theme;
    final nextName = deviceName ?? this.deviceName;
    final nextSetup = setupComplete ?? this.setupComplete;
    await store?.write(_file, {
      'theme': nextTheme.name,
      'deviceName': ?nextName,
      'setupComplete': nextSetup,
    });
    this.theme = nextTheme;
    this.deviceName = nextName;
    this.setupComplete = nextSetup;
  }
}

bool validDeviceName(String name) =>
    name.trim().isNotEmpty &&
    name.trim().length <= 80 &&
    !name.runes.any((rune) => rune < 32 || rune == 127);
