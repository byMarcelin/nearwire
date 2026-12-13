import 'dart:io';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../app_theme.dart';
import '../wire.dart';
import 'components.dart';
import 'transfer_labels.dart';

class TransferDrawer extends StatelessWidget {
  const TransferDrawer({
    super.key,
    required this.wire,
    required this.saving,
    required this.isPublishing,
    required this.onClose,
    required this.onCancel,
    required this.onRetry,
    required this.onResumeQueue,
    required this.onShowReceived,
  });

  final Wire wire;
  final bool saving;
  final bool Function(TransferProgress) isPublishing;
  final VoidCallback onClose;
  final ValueChanged<TransferProgress> onCancel;
  final VoidCallback onRetry;
  final VoidCallback onResumeQueue;
  final ValueChanged<String> onShowReceived;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    key: const ValueKey('transfer-drawer'),
    decoration: BoxDecoration(
      color: context.colors.surface,
      border: Border(left: BorderSide(color: context.colors.outline)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 6, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Transfers',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              IconButton(
                tooltip: 'Close transfer drawer',
                onPressed: onClose,
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
        ),
        const Divider(height: 1, thickness: 1),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(12),
            children: [
              if (wire.receiving case final transfer?)
                _transfer(context, transfer, true),
              if (wire.sending case final transfer?) ...[
                if (wire.receiving != null) const SizedBox(height: 10),
                _transfer(context, transfer, false),
              ],
              if (wire.queued.isNotEmpty) ...[
                const SizedBox(height: 10),
                _queuePanel(context),
              ],
              if (wire.receiving == null &&
                  wire.sending == null &&
                  wire.queued.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(4),
                  child: Text('No transfers yet.', style: context.secondary),
                ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _transfer(
    BuildContext context,
    TransferProgress transfer,
    bool incoming,
  ) {
    final total = transfer.batch.bytes;

    final amount = total == 0
        ? (transfer.done && transfer.successful ? 1.0 : 0.0)
        : min(1.0, transfer.bytes / total);

    final working =
        !transfer.done &&
        (transfer.status == 'Sending…' || transfer.status == 'Receiving…');

    final speed = transfer.bytesPerSecond;

    final seconds = speed > 0 ? (total - transfer.bytes) / speed : 0.0;

    final details = [
      if (total > 0)
        '${(amount * 100).floor()}% · ${formatBytes(transfer.bytes)} / ${formatBytes(total)}',

      if (working && speed > 0) '${formatBytes(speed)}/s',

      if (working && seconds > 1) '${_duration(seconds.ceil())} left',
    ].join(' · ');

    return NearwirePanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,

        children: [
          SectionTitle(
            transfer.successful
                ? Icons.check_circle_outline_rounded
                : incoming
                ? Icons.south_west_rounded
                : Icons.north_east_rounded,

            '${incoming ? 'From' : 'To'} ${transfer.device.name}',
          ),

          const SizedBox(height: 7),

          Text(
            transfer.batch.caption,

            style: emphasis,

            maxLines: 2,

            overflow: TextOverflow.ellipsis,
          ),

          const SizedBox(height: 4),

          Text(transfer.status, style: context.secondary),

          if (!transfer.done) ...[
            const SizedBox(height: 10),

            LinearProgressIndicator(
              value: total > 0 && (working || transfer.bytes > 0)
                  ? amount
                  : null,

              borderRadius: BorderRadius.circular(8),
            ),
          ],

          if (details.isNotEmpty) ...[
            const SizedBox(height: 8),

            Text(details, style: context.secondary),
          ],

          if (!transfer.done)
            TextButton(
              onPressed: transfer.cancelled ? null : () => onCancel(transfer),

              child: Text(
                transfer.cancelled ? 'Cancelling…' : 'Cancel transfer',
              ),
            ),

          if (!incoming && transfer.retryable && transfer.done)
            FilledButton.tonalIcon(
              onPressed: onRetry,

              icon: const Icon(Icons.replay_rounded, size: 18),

              label: const Text('Resume transfer'),
            ),

          if (transfer.publishedTo case final folder?)
            Text(
              folder == transfer.receiveDirectory && Platform.isAndroid
                  ? 'Saved in Nearwire'
                  : 'Saved to $folder',
              style: context.secondary,
            ),
          if (transfer.renamedItems > 0 || transfer.skippedItems > 0)
            Text(
              [
                if (transfer.renamedItems > 0)
                  '${transfer.renamedItems} renamed',
                if (transfer.skippedItems > 0)
                  '${transfer.skippedItems} skipped',
              ].join(' · '),
              style: context.secondary,
            ),
          if (isPublishing(transfer))
            Text('Saving to your receive folder…', style: context.secondary),
          if (transfer.publishFailed)
            Text(
              'Some files could not be saved. The remaining files are available for recovery.',
              style: context.secondary,
            ),
          if (!isPublishing(transfer) && transfer.savedTo != null)
            TextButton.icon(
              onPressed: saving
                  ? null
                  : () => onShowReceived(transfer.savedTo!),

              icon: const Icon(Icons.folder_open_outlined, size: 19),

              label: Text(
                Platform.isAndroid
                    ? (saving ? 'Saving…' : 'Save to folder')
                    : 'Open saved folder',
              ),
            ),
        ],
      ),
    );
  }

  Widget _queuePanel(BuildContext context) => NearwirePanel(
    child: Column(
      children: [
        Row(
          children: [
            Expanded(
              child: SectionTitle(
                Icons.layers_outlined,
                'Send queue · ${wire.queued.length}',
              ),
            ),
            if (wire.sending?.done != false)
              TextButton(
                onPressed: onResumeQueue,
                child: const Text('Resume queue'),
              ),
          ],
        ),
        for (final job in wire.queued)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(
              job.batch.caption,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              'To ${job.peer.device.name} · ${formatBytes(job.batch.bytes)}',
              style: context.secondary,
            ),
            trailing: IconButton(
              tooltip: 'Remove ${job.batch.caption} from queue',
              onPressed: () => wire.removeQueued(job),
              icon: const Icon(Icons.close_rounded, size: 18),
            ),
          ),
      ],
    ),
  );
}

String _duration(int seconds) =>
    seconds < 60 ? '${seconds}s' : '${seconds ~/ 60}m ${seconds % 60}s';
