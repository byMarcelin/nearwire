import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../app_theme.dart';
import '../wire.dart';
import 'components.dart';
import 'transfer_labels.dart';

class DevicePicker extends StatelessWidget {
  const DevicePicker({
    super.key,
    required this.wire,
    required this.invite,
    required this.onChoosePeer,
    required this.onPair,
    required this.onToggleQr,
    required this.onCopyInvite,
    required this.onDiscoveryChanged,
    required this.onScan,
    required this.onPaste,
  });

  final Wire wire;
  final Invite? invite;
  final ValueChanged<Peer> onChoosePeer;
  final ValueChanged<Device> onPair;
  final VoidCallback onToggleQr;
  final ValueChanged<Invite> onCopyInvite;
  final ValueChanged<bool>? onDiscoveryChanged;
  final VoidCallback onScan;
  final VoidCallback onPaste;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (invite case final current?) ...[
        Text(
          'Scan this QR code',
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 6),
        Text(
          'Open Nearwire on the other device and scan to pair.',
          style: context.secondary,
        ),
        const SizedBox(height: 20),
        Center(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: QrImageView(
              data: current.encode(),
              size: 220,
              backgroundColor: Colors.white,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          children: [
            TextButton(
              onPressed: onToggleQr,
              child: const Text('Back to devices'),
            ),
            TextButton.icon(
              onPressed: () => onCopyInvite(current),
              icon: const Icon(Icons.copy_rounded, size: 17),
              label: const Text('Copy invite'),
            ),
          ],
        ),
      ] else ...[
        Text(
          'Choose a device',
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 6),
        Text('This device · ${wire.name}', style: context.secondary),
        const SizedBox(height: 18),
        for (final peer in wire.peers)
          _deviceRow(
            context,
            peer.device,
            peer.trusted ? 'Trusted' : 'Paired',
            () => onChoosePeer(peer),
            Icons.chevron_right_rounded,
          ),
        for (final device in wire.nearby)
          _deviceRow(
            context,
            device,
            device.platform,
            () => onPair(device),
            Icons.link_rounded,
          ),
        if (wire.peers.isEmpty && wire.nearby.isEmpty)
          NearwirePanel(
            child: Row(
              children: [
                Icon(
                  Icons.devices_outlined,
                  size: 24,
                  color: context.colors.primary,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    wire.discoverable
                        ? 'Looking for nearby devices…'
                        : 'No devices paired yet',
                    style: context.secondary,
                  ),
                ),
              ],
            ),
          ),
        const Divider(height: 24),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Nearby discovery'),
          value: wire.discoverable,
          onChanged: onDiscoveryChanged,
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonalIcon(
              onPressed: onToggleQr,
              icon: const Icon(Icons.qr_code_rounded),
              label: const Text('Show QR'),
            ),
            if (Platform.isAndroid)
              OutlinedButton.icon(
                onPressed: onScan,
                icon: const Icon(Icons.qr_code_scanner_rounded),
                label: const Text('Scan QR'),
              ),
            TextButton(onPressed: onPaste, child: const Text('Paste invite')),
          ],
        ),
      ],
    ],
  );

  Widget _deviceRow(
    BuildContext context,
    Device device,
    String detail,
    VoidCallback onTap,
    IconData trailing,
  ) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 6),
    leading: Icon(
      device.platform == 'Android'
          ? Icons.smartphone_rounded
          : Icons.computer_rounded,
      color: context.colors.primary,
    ),
    title: Text(device.name, maxLines: 1, overflow: TextOverflow.ellipsis),
    subtitle: Text(detail, style: context.secondary),
    trailing: Icon(trailing, color: context.colors.onSurfaceVariant),
    onTap: onTap,
  );
}

class ApprovalPanel extends StatelessWidget {
  const ApprovalPanel({
    super.key,
    required this.prompt,
    required this.onApprove,
    required this.onApproveTo,
    required this.onDecline,
  });

  final Approval prompt;
  final VoidCallback onApprove;
  final VoidCallback? onApproveTo;
  final VoidCallback onDecline;

  @override
  Widget build(BuildContext context) {
    final sender = prompt.device.name;

    final batch = prompt.batch;

    return NearwirePanel(
      highlighted: true,

      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,

        children: [
          SectionTitle(
            batch == null
                ? Icons.phonelink_lock_rounded
                : Icons.move_to_inbox_outlined,

            batch == null ? 'Pair with $sender?' : 'Receive from $sender?',
          ),

          const SizedBox(height: 8),

          if (prompt.code case final code?) ...[
            Text(
              'Approve when this code matches the code on the other device.',

              style: context.secondary,
            ),

            const SizedBox(height: 4),

            _Code(code),
          ] else if (batch != null)
            Text(
              '${batch.caption} · ${formatBatchSize(batch)}',
              style: context.secondary,
            )
          else
            Text(
              'This device scanned your Nearwire QR code.',

              style: context.secondary,
            ),

          const SizedBox(height: 10),

          Wrap(
            spacing: 8,

            runSpacing: 8,

            children: [
              FilledButton(
                onPressed: onApprove,

                child: Text(batch == null ? 'Approve pairing' : 'Approve'),
              ),

              if (batch != null)
                OutlinedButton.icon(
                  onPressed: onApproveTo,
                  icon: const Icon(Icons.folder_open_outlined, size: 18),
                  label: const Text('Approve to…'),
                ),
              TextButton(onPressed: onDecline, child: const Text('Decline')),
            ],
          ),
        ],
      ),
    );
  }
}

class PairingProgress extends StatelessWidget {
  const PairingProgress({super.key, required this.name, this.code});

  final String name;
  final String? code;

  @override
  Widget build(BuildContext context) => NearwirePanel(
    highlighted: true,

    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,

      children: [
        SectionTitle(Icons.link_rounded, 'Pairing with $name'),

        const SizedBox(height: 6),

        Text(
          code == null ? 'Approve pairing on the other device.' : 'Check that this code matches on the other device, then approve there.',

          style: context.secondary,
        ),

        if (code case final value?) _Code(value),
      ],
    ),
  );
}

Future<String?> scanInvite(BuildContext context) =>
    Navigator.of(context)
        .push<String>(MaterialPageRoute(builder: (_) => const _ScanPage()));

Future<String?> pasteInvite(BuildContext context) =>
    showDialog<String>(context: context, builder: (_) => const _PasteDialog());

class _Code extends StatelessWidget {
  const _Code(this.code);

  final String code;

  @override
  Widget build(BuildContext context) => Text(
    '${code.substring(0, 3)} ${code.substring(3)}',

    style: TextStyle(
      color: context.colors.primary,

      fontSize: 30,

      fontWeight: FontWeight.w700,

      letterSpacing: 3,
    ),
  );
}

class _PasteDialog extends StatefulWidget {
  const _PasteDialog();

  @override
  State<_PasteDialog> createState() => _PasteDialogState();
}

class _PasteDialogState extends State<_PasteDialog> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();

    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Paste a Nearwire invite'),

    content: TextField(
      controller: _text,

      autofocus: true,

      decoration: const InputDecoration(hintText: 'Invite link'),

      onSubmitted: (_) => Navigator.pop(context, _text.text),
    ),

    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),

        child: const Text('Cancel'),
      ),

      FilledButton(
        onPressed: () => Navigator.pop(context, _text.text),

        child: const Text('Pair'),
      ),
    ],
  );
}

class _ScanPage extends StatefulWidget {
  const _ScanPage();

  @override
  State<_ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<_ScanPage> {
  final _controller = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],

    detectionSpeed: DetectionSpeed.noDuplicates,
  );

  bool _finished = false;

  @override
  void dispose() {
    unawaited(_controller.dispose());

    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Scan a Nearwire QR')),

    body: Stack(
      fit: StackFit.expand,

      children: [
        MobileScanner(
          controller: _controller,

          onDetect: (capture) {
            if (_finished) return;

            for (final barcode in capture.barcodes) {
              final raw = barcode.rawValue;

              if (raw == null || !raw.startsWith('nearwire:')) continue;

              _finished = true;

              Navigator.pop(context, raw);

              break;
            }
          },

          errorBuilder: (context, error) => const Center(
            child: Padding(
              padding: EdgeInsets.all(24),

              child: Text(
                'Camera unavailable. Allow camera access in Settings, or paste an invite from the other device.',

                textAlign: TextAlign.center,
              ),
            ),
          ),
        ),

        IgnorePointer(
          child: Center(
            child: Container(
              width: 244,

              height: 244,

              decoration: BoxDecoration(
                border: Border.all(
                  color: context.colors.primary.withValues(alpha: .86),

                  width: 2,
                ),

                borderRadius: BorderRadius.circular(16),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}
