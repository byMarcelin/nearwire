import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../app_theme.dart';
import '../window_bar.dart';

class HomeShell extends StatelessWidget {
  const HomeShell({
    super.key,
    required this.customChrome,
    required this.showHeader,
    required this.title,
    required this.back,
    required this.backLabel,
    required this.actions,
    required this.content,
    required this.transferDrawer,
    required this.canPop,
    required this.onBackRequested,
    required this.onCloseTransfers,
  });

  final bool customChrome;
  final bool showHeader;
  final String? title;
  final VoidCallback? back;
  final String backLabel;
  final List<Widget> actions;
  final Widget content;
  final Widget? transferDrawer;
  final bool canPop;
  final VoidCallback onBackRequested;
  final VoidCallback onCloseTransfers;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: canPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) onBackRequested();
      },
      child: Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              if (customChrome)
                NearwireWindowBar(
                  pageTitle: title,
                  onBack: back,
                  backLabel: backLabel,
                  actions: actions,
                )
              else if (showHeader)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  child: Row(
                    children: [
                      if (back != null)
                        IconButton(
                          tooltip: backLabel,
                          onPressed: back,
                          icon: const Icon(Icons.arrow_back_rounded),
                        )
                      else ...[
                        const SizedBox(width: 8),
                        const NearwireMark(),
                        const SizedBox(width: 10),
                      ],
                      Expanded(
                        child: Text(
                          title ?? 'Nearwire',
                          style: Theme.of(context).textTheme.titleLarge,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      ...actions,
                    ],
                  ),
                ),
              if (showHeader) const Divider(height: 1, thickness: 1),
              Expanded(
                child: transferDrawer != null
                    ? LayoutBuilder(
                        builder: (context, size) {
                          final drawer = SizedBox(
                            width: min(360.0, max(0.0, size.maxWidth - 36)),
                            child: ClipRect(
                              child: TweenAnimationBuilder<double>(
                                tween: Tween(begin: 1, end: 0),
                                duration:
                                    MediaQuery.disableAnimationsOf(context)
                                    ? Duration.zero
                                    : const Duration(milliseconds: 180),
                                curve: Curves.easeOutCubic,
                                child: transferDrawer,
                                builder: (context, offset, child) =>
                                    FractionalTranslation(
                                      translation: Offset(offset, 0),
                                      child: child,
                                    ),
                              ),
                            ),
                          );
                          if (size.maxWidth >= 800) {
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(child: content),
                                drawer,
                              ],
                            );
                          }
                          return Stack(
                            fit: StackFit.expand,
                            children: [
                              content,
                              GestureDetector(
                                onTap: onCloseTransfers,
                                child: ColoredBox(
                                  color: context.colors.scrim.withValues(
                                    alpha: .28,
                                  ),
                                ),
                              ),
                              Align(
                                alignment: Alignment.centerRight,
                                child: drawer,
                              ),
                            ],
                          );
                        },
                      )
                    : content,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
