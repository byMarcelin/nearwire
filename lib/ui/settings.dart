import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../app_theme.dart';
import '../platform_files.dart' show supportsBackground;
import '../window_bar.dart' show NearwireMark;
import 'components.dart';

class DeviceNameInput extends StatelessWidget {
  const DeviceNameInput({
    super.key,
    required this.controller,
    required this.enabled,
  });

  final TextEditingController controller;
  final bool enabled;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    enabled: enabled,
    maxLength: 80,
    textInputAction: TextInputAction.done,
    decoration: const InputDecoration(
      labelText: 'Device name',
      counterText: '',
      prefixIcon: Icon(Icons.devices_outlined),
    ),
  );
}

class ReceiveFolderControl extends StatelessWidget {
  const ReceiveFolderControl({
    super.key,
    required this.onboarding,
    required this.location,
    required this.hasFolder,
    required this.onChoose,
    required this.onClear,
  });

  final bool onboarding;
  final String location;
  final bool hasFolder;
  final VoidCallback? onChoose;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (onboarding) ...[
        const Text('Receive folder', style: emphasis),
        const SizedBox(height: 5),
      ],
      if (onboarding)
        Text(location, style: context.secondary)
      else
        Tooltip(
          message: location,
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            decoration: BoxDecoration(
              color: context.colors.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(location, maxLines: 2, overflow: TextOverflow.ellipsis),
          ),
        ),
      const SizedBox(height: 6),
      Text(
        Platform.isAndroid
            ? 'Allow access to one folder to save incoming files there automatically. You can create a Nearwire folder in the picker.'
            : 'Choose where Nearwire saves incoming files.',
        style: context.secondary,
      ),
      const SizedBox(height: 10),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(
            onPressed: onChoose,
            icon: const Icon(Icons.folder_open_outlined, size: 18),
            label: Text(!hasFolder ? 'Choose folder' : 'Change folder'),
          ),
          if (Platform.isAndroid && hasFolder)
            TextButton(
              onPressed: onClear,
              child: const Text('Use Nearwire inbox'),
            ),
        ],
      ),
    ],
  );
}

class OnboardingView extends StatelessWidget {
  const OnboardingView({
    super.key,
    required this.nameInput,
    required this.receiveFolder,
    required this.onStart,
  });

  final Widget nameInput;
  final Widget receiveFolder;
  final VoidCallback? onStart;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      const Align(
        alignment: Alignment.centerLeft,
        child: NearwireMark(size: 47),
      ),
      const SizedBox(height: 18),
      Text('Set up Nearwire', style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 6),
      Text(
        'Pick a name other devices will see and where incoming files go.',
        style: context.secondary,
      ),
      const SizedBox(height: 24),
      nameInput,
      const SizedBox(height: 22),
      receiveFolder,
      const SizedBox(height: 26),
      Align(
        alignment: Alignment.centerRight,
        child: FilledButton.icon(
          onPressed: onStart,
          icon: const Icon(Icons.arrow_forward_rounded, size: 18),
          label: const Text('Start sharing'),
        ),
      ),
    ],
  );
}

class SettingsView extends StatelessWidget {
  const SettingsView({
    super.key,
    required this.nameInput,
    required this.receiveFolder,
    required this.fingerprint,
    required this.themeMode,
    required this.backgroundEnabled,
    required this.launchAtSignIn,
    required this.onSaveName,
    required this.onCopyFingerprint,
    required this.onThemeChanged,
    required this.onBackgroundChanged,
    required this.onStartupChanged,
    required this.onCheckForUpdates,
  });

  final Widget nameInput;
  final Widget receiveFolder;
  final String fingerprint;
  final ThemeMode themeMode;
  final bool backgroundEnabled;
  final bool launchAtSignIn;
  final VoidCallback? onSaveName;
  final VoidCallback onCopyFingerprint;
  final ValueChanged<ThemeMode>? onThemeChanged;
  final ValueChanged<bool>? onBackgroundChanged;
  final ValueChanged<bool>? onStartupChanged;
  final VoidCallback onCheckForUpdates;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: LayoutBuilder(
          builder: (context, size) {
            final identity = _SettingsGroup(
              title: 'Device identity',
              icon: Icons.verified_user_outlined,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Key fingerprint', style: context.secondary),
                        const SizedBox(height: 5),
                        SelectableText(
                          formatFingerprint(fingerprint),
                          style: context.secondary,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Copy fingerprint',
                    onPressed: onCopyFingerprint,
                    icon: const Icon(Icons.copy_rounded, size: 18),
                  ),
                ],
              ),
            );
            final device = _SettingsGroup(
              title: 'This device',
              icon: Icons.devices_outlined,
              child: Row(
                children: [
                  Expanded(child: nameInput),
                  const SizedBox(width: 10),
                  FilledButton.tonal(
                    onPressed: onSaveName,
                    child: const Text('Save name'),
                  ),
                ],
              ),
            );
            final receiving = _SettingsGroup(
              title: 'Receive folder',
              icon: Icons.folder_open_outlined,
              child: receiveFolder,
            );
            final appearance = _SettingsGroup(
              title: 'Theme',
              icon: Icons.palette_outlined,
              child: _appearance(context),
            );
            final background = supportsBackground
                ? _SettingsGroup(
                    title: 'Background & startup',
                    icon: Icons.power_settings_new_rounded,
                    child: _backgroundSettings(context),
                  )
                : null;
            const gap = SizedBox(height: 12);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (size.maxWidth >= 690)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [device, gap, receiving, gap, identity],
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            appearance,
                            if (background != null) ...[gap, background],
                          ],
                        ),
                      ),
                    ],
                  )
                else ...[
                  appearance,
                  gap,
                  device,
                  gap,
                  receiving,
                  if (background != null) ...[gap, background],
                  gap,
                  identity,
                ],
                const SizedBox(height: 18),
                Wrap(
                  spacing: 16,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'Made with love by Marcline',
                      style: context.secondary,
                    ),
                    if (Platform.isWindows)
                      TextButton.icon(
                        onPressed: onCheckForUpdates,
                        icon: const Icon(
                          Icons.system_update_alt_rounded,
                          size: 17,
                        ),
                        label: const Text('Check for updates'),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    ),
  );

  Widget _appearance(BuildContext context) => Row(
    children: [
      for (final (mode, label, icon) in const [
        (ThemeMode.system, 'System', Icons.brightness_auto_outlined),
        (ThemeMode.light, 'Light', Icons.light_mode_outlined),
        (ThemeMode.dark, 'Dark', Icons.dark_mode_outlined),
      ]) ...[
        if (mode != ThemeMode.system) const SizedBox(width: 8),
        Expanded(child: _themeOption(context, mode, label, icon)),
      ],
    ],
  );

  Widget _themeOption(
    BuildContext context,
    ThemeMode mode,
    String label,
    IconData icon,
  ) {
    final colors = context.colors;
    final selected = themeMode == mode;
    final system = mode == ThemeMode.system;
    final light = mode == ThemeMode.light;
    const lightPreview = Color(0xffedf2ef);
    const darkPreview = Color(0xff202b2c);
    return Semantics(
      selected: selected,
      child: OutlinedButton(
        style:
            OutlinedButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              foregroundColor: colors.onSurface,
              backgroundColor: selected
                  ? colors.primaryContainer
                  : colors.surface,
            ).copyWith(
              side: WidgetStateProperty.resolveWith(
                (states) => BorderSide(
                  color: selected || states.contains(WidgetState.focused)
                      ? colors.primary
                      : states.contains(WidgetState.hovered)
                      ? colors.onSurfaceVariant
                      : colors.outline,
                ),
              ),
              overlayColor: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.pressed)) {
                  return colors.onSurface.withValues(alpha: .11);
                }
                if (states.contains(WidgetState.hovered) ||
                    states.contains(WidgetState.focused)) {
                  return colors.onSurface.withValues(alpha: .05);
                }
                return null;
              }),
            ),
        onPressed: onThemeChanged == null ? null : () => onThemeChanged!(mode),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(7, 7, 7, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: double.infinity,
                height: 48,
                decoration: BoxDecoration(
                  color: light ? lightPreview : darkPreview,
                  gradient: system
                      ? const LinearGradient(
                          colors: [lightPreview, darkPreview],
                          stops: [.5, .5],
                        )
                      : null,
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Center(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: system
                              ? const Color(0xff536661)
                              : Colors.transparent,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(5),
                          child: Icon(
                            icon,
                            color: light
                                ? const Color(0xff31564d)
                                : lightPreview,
                            size: 20,
                          ),
                        ),
                      ),
                    ),
                    if (selected)
                      Positioned(
                        top: 4,
                        right: 4,
                        child: CircleAvatar(
                          radius: 8,
                          backgroundColor: colors.primary,
                          child: Icon(
                            Icons.check_rounded,
                            size: 12,
                            color: colors.onPrimary,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _backgroundSettings(BuildContext context) => Column(
    children: [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Keep running in background'),
        subtitle: Text(
          Platform.isWindows
              ? 'Close Nearwire to the system tray.'
              : 'Keep receiving while using other apps.',
          style: context.secondary,
        ),
        value: backgroundEnabled,
        onChanged: onBackgroundChanged,
      ),
      if (Platform.isWindows) ...[
        const Divider(height: 10),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Launch at Windows sign-in'),
          value: launchAtSignIn,
          onChanged: onStartupChanged,
        ),
      ],
    ],
  );
}

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({
    required this.title,
    required this.icon,
    required this.child,
  });

  final String title;
  final IconData icon;
  final Widget child;

  @override
  Widget build(BuildContext context) => NearwirePanel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(icon, color: context.colors.primary, size: 19),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                title,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          ],
        ),
        const SizedBox(height: 13),
        child,
      ],
    ),
  );
}
