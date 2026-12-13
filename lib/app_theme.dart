import 'package:material_ui/material_ui.dart';

extension NearwireColors on BuildContext {
  ColorScheme get colors => Theme.of(this).colorScheme;
  TextStyle get secondary =>
      TextStyle(color: colors.onSurfaceVariant, height: 1.4, fontSize: 14);
}

ThemeData nearwireTheme(Brightness brightness, {required bool preview}) {
  final dark = brightness == Brightness.dark;
  final accent = dark ? const Color(0xffa0c6ba) : const Color(0xff386457);
  final canvas = dark ? const Color(0xff111517) : const Color(0xffedf0ee);
  final surface = dark ? const Color(0xff1a2022) : const Color(0xfffafbf9);
  final field = dark ? const Color(0xff242c2e) : const Color(0xffedf0ed);
  final ink = dark ? const Color(0xffe8eae5) : const Color(0xff252e2c);
  final muted = dark ? const Color(0xffa2ada9) : const Color(0xff545f59);
  final line = dark ? const Color(0xff344044) : const Color(0xffd2dad4);
  final selection = dark ? const Color(0xff28413b) : const Color(0xffdcebe3);
  final scheme = ColorScheme.fromSeed(seedColor: accent, brightness: brightness)
      .copyWith(
        primary: accent,
        onPrimary: dark ? const Color(0xff102d29) : Colors.white,
        primaryContainer: selection,
        onPrimaryContainer: ink,
        secondaryContainer: selection,
        onSecondaryContainer: ink,
        surface: surface,
        surfaceContainer: surface,
        surfaceContainerHigh: field,
        surfaceContainerHighest: field,
        onSurface: ink,
        onSurfaceVariant: muted,
        outline: line,
        outlineVariant: line,
      );
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(9));
  final inputShape = OutlineInputBorder(borderRadius: BorderRadius.circular(9));
  final theme = ThemeData(
    fontFamily: preview ? 'Nearwire Preview' : 'Recursive',
    colorScheme: scheme,
    scaffoldBackgroundColor: canvas,
    dividerColor: line,
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: field,
      border: inputShape,
      enabledBorder: inputShape.copyWith(borderSide: BorderSide(color: line)),
      focusedBorder: inputShape.copyWith(borderSide: BorderSide(color: accent)),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        foregroundColor: muted,
        highlightColor: ink.withValues(alpha: .12),
        hoverColor: ink.withValues(alpha: .07),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 42),
        shape: shape,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 42),
        shape: shape,
      ),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: accent,
      linearTrackColor: line,
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: ink,
      contentTextStyle: TextStyle(color: canvas),
    ),
  );
  return theme.copyWith(
    textTheme: theme.textTheme.copyWith(
      headlineSmall: theme.textTheme.headlineSmall!.copyWith(
        fontWeight: FontWeight.w600,
        letterSpacing: -.7,
      ),
      titleLarge: theme.textTheme.titleLarge!.copyWith(
        fontWeight: FontWeight.w600,
        letterSpacing: -.3,
      ),
    ),
  );
}
