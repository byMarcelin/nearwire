import 'package:desktop_drop/desktop_drop.dart';
import 'package:material_ui/material_ui.dart';

import '../app_theme.dart';
import '../platform_files.dart';
import '../transfer_files.dart';
import 'components.dart';
import 'transfer_labels.dart';

class SendView extends StatefulWidget {
  const SendView({
    super.key,
    required this.batch,
    required this.deviceName,
    required this.picking,
    required this.sending,
    required this.onChooseFiles,
    required this.onChooseFolder,
    required this.onSend,
    required this.onClear,
    required this.onDrop,
  });

  final FileBatch? batch;
  final String deviceName;
  final bool picking;
  final bool sending;
  final VoidCallback onChooseFiles;
  final VoidCallback onChooseFolder;
  final VoidCallback onSend;
  final VoidCallback onClear;
  final ValueChanged<Iterable<String>> onDrop;

  @override
  State<SendView> createState() => _SendViewState();
}

class _SendViewState extends State<SendView> {
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final selected = widget.batch;
    final area = Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: _dragging
            ? context.colors.primaryContainer
            : context.colors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: _dragging ? context.colors.primary : context.colors.outline,
        ),
      ),
      child: FocusedContent(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 60,
              height: 60,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                color: context.colors.primaryContainer,
              ),
              child: Icon(
                selected == null
                    ? Icons.upload_file_outlined
                    : Icons.folder_copy_outlined,
                size: 28,
                color: context.colors.primary,
              ),
            ),
            const SizedBox(height: 15),
            Text(
              widget.picking
                  ? 'Reading selection…'
                  : selected?.caption ??
                        (isDesktop
                            ? 'Drop files or folders here'
                            : 'Choose what to send'),
              textAlign: TextAlign.center,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 5),
            Text(
              selected == null
                  ? 'To ${widget.deviceName}'
                  : formatBatchSize(selected),
              textAlign: TextAlign.center,
              style: context.secondary,
            ),
            const SizedBox(height: 18),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                if (selected == null) ...[
                  FilledButton(
                    onPressed: widget.picking ? null : widget.onChooseFiles,
                    child: const Text('Choose files'),
                  ),
                  TextButton(
                    onPressed: widget.picking ? null : widget.onChooseFolder,
                    child: const Text('Choose folder'),
                  ),
                ] else ...[
                  FilledButton.icon(
                    onPressed: widget.picking ? null : widget.onSend,
                    icon: const Icon(Icons.send_rounded, size: 17),
                    label: Text(widget.sending ? 'Add to queue' : 'Send'),
                  ),
                  TextButton(
                    onPressed: widget.picking ? null : widget.onClear,
                    child: const Text('Clear selection'),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 8),
      child: !isDesktop
          ? area
          : DropTarget(
              onDragEntered: (_) {
                if (!widget.picking) setState(() => _dragging = true);
              },
              onDragExited: (_) => setState(() => _dragging = false),
              onDragDone: (details) {
                setState(() => _dragging = false);
                widget.onDrop(details.files.map((file) => file.path));
              },
              child: area,
            ),
    );
  }
}
