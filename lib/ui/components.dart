import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../app_theme.dart';

const emphasis = TextStyle(fontWeight: FontWeight.w600, fontSize: 15);

String formatFingerprint(String pin) =>
    RegExp(r'.{4}')
        .allMatches(pin)
        .map((group) => group[0]!.toUpperCase())
        .join(' ');

class NearwirePanel extends StatelessWidget {
  const NearwirePanel({
    super.key,
    required this.child,
    this.highlighted = false,
  });

  final Widget child;

  final bool highlighted;

  @override
  Widget build(BuildContext context) => Material(
    color: context.colors.surface,
    shape: RoundedRectangleBorder(
      side: BorderSide(
        color: highlighted
            ? context.colors.primary.withValues(alpha: .65)
            : context.colors.outline,
      ),
      borderRadius: BorderRadius.circular(17),
    ),
    clipBehavior: Clip.antiAlias,
    child: Padding(padding: const EdgeInsets.all(16), child: child),
  );
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.icon, this.title, {super.key});

  final IconData icon;

  final String title;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(icon, color: context.colors.primary, size: 21),

      const SizedBox(width: 8),

      Expanded(
        child: Text(
          title,

          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
        ),
      ),
    ],
  );
}

class FocusedContent extends StatelessWidget {
  const FocusedContent({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, size) => SingleChildScrollView(
      padding: const EdgeInsets.all(22),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: max(0.0, size.maxHeight - 44)),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 490),
            child: child,
          ),
        ),
      ),
    ),
  );
}
