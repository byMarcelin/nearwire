import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

import 'app_theme.dart';

class NearwireMark extends StatelessWidget {
  const NearwireMark({super.key, this.size = 29});
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: context.colors.primaryContainer,
      borderRadius: BorderRadius.circular(size * .27),
    ),
    child: Icon(
      Icons.compare_arrows_rounded,
      color: context.colors.primary,
      size: size * .68,
    ),
  );
}

class NearwireWindowBar extends StatefulWidget {
  const NearwireWindowBar({
    super.key,
    this.pageTitle,
    this.onBack,
    this.backLabel = 'Back to sharing',
    this.actions = const [],
  });

  final String? pageTitle;
  final VoidCallback? onBack;
  final String backLabel;
  final List<Widget> actions;

  @override
  State<NearwireWindowBar> createState() => _NearwireWindowBarState();
}

class _NearwireWindowBarState extends State<NearwireWindowBar>
    with WindowListener {
  bool _maximized = false;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    windowManager.isMaximized().then((value) {
      if (mounted) setState(() => _maximized = value);
    });
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    super.dispose();
  }

  @override
  void onWindowMaximize() => setState(() => _maximized = true);

  @override
  void onWindowUnmaximize() => setState(() => _maximized = false);

  Future<void> _toggleMaximize() =>
      _maximized ? windowManager.unmaximize() : windowManager.maximize();

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).scaffoldBackgroundColor,
    child: SizedBox(
      height: 42,
      child: Row(
        children: [
          if (widget.onBack case final back?)
            _Caption(
              label: widget.backLabel,
              icon: Icons.arrow_back_rounded,
              onPressed: back,
            ),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (_) => windowManager.startDragging(),
              onDoubleTap: _toggleMaximize,
              child: Padding(
                padding: EdgeInsets.only(left: widget.onBack == null ? 14 : 3),
                child: LayoutBuilder(
                  builder: (context, size) {
                    final title = widget.pageTitle;
                    final showBrand = title == null || size.maxWidth >= 220;
                    return Row(
                      children: [
                        const NearwireMark(size: 23),
                        const SizedBox(width: 9),
                        if (showBrand)
                          const Text(
                            'Nearwire',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                        if (title != null) ...[
                          if (showBrand)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                              child: Icon(
                                Icons.chevron_right_rounded,
                                size: 15,
                                color: context.colors.onSurfaceVariant,
                              ),
                            ),
                          Flexible(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
          if (widget.actions.isNotEmpty)
            IconTheme(
              data: const IconThemeData(size: 19),
              child: Row(
                children: [
                  for (final action in widget.actions)
                    SizedBox.square(dimension: 36, child: action),
                ],
              ),
            ),
          _Caption(
            label: 'Minimize',
            icon: Icons.remove_rounded,
            onPressed: windowManager.minimize,
          ),
          _Caption(
            label: _maximized ? 'Restore' : 'Maximize',
            icon: _maximized ? Icons.filter_none : Icons.crop_square_rounded,
            onPressed: _toggleMaximize,
          ),
          _Caption(
            label: 'Close',
            icon: Icons.close_rounded,
            onPressed: windowManager.close,
            close: true,
          ),
        ],
      ),
    ),
  );
}

class _Caption extends StatelessWidget {
  const _Caption({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.close = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback onPressed;
  final bool close;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 45,
    height: 42,
    child: IconButton(
      tooltip: label,
      onPressed: onPressed,
      style: IconButton.styleFrom(
        shape: const RoundedRectangleBorder(),
        foregroundColor: context.colors.onSurfaceVariant,
        hoverColor: close
            ? context.colors.error.withValues(alpha: .22)
            : context.colors.onSurface.withValues(alpha: .08),
      ),
      icon: Icon(icon, size: 16),
    ),
  );
}
