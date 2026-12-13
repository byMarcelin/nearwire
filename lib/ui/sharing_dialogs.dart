import 'dart:io';
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../app_theme.dart';
import '../receive_files.dart';
import '../wire.dart';
import 'components.dart';

Future<ConflictChoice?> showConflictDialog(
  BuildContext context,
  String path, {
  required bool multiple,
}) {
  var applyToAll = false;
  return showDialog<ConflictChoice>(
    context: context,
    barrierDismissible: false,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        title: const Text('An item already has this name'),
        content: SizedBox(
          width: 430,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(path, style: emphasis),
              const SizedBox(height: 8),
              Text(
                'Rename keeps both items. If the existing item cannot be replaced, Nearwire will rename the incoming one.',
                style: context.secondary,
              ),
              if (multiple)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Apply to remaining conflicts'),
                  value: applyToAll,
                  onChanged: (value) =>
                      update(() => applyToAll = value ?? false),
                ),
            ],
          ),
        ),
        actions: [
          for (final (action, label) in const [
            (ConflictAction.skip, 'Skip'),
            (ConflictAction.replace, 'Replace'),
            (ConflictAction.rename, 'Rename'),
          ])
            if (action == ConflictAction.rename)
              FilledButton(
                onPressed: () => Navigator.pop(context, (
                  action: action,
                  applyToAll: applyToAll,
                )),
                child: Text(label),
              )
            else
              TextButton(
                onPressed: () => Navigator.pop(context, (
                  action: action,
                  applyToAll: applyToAll,
                )),
                child: Text(label),
              ),
        ],
      ),
    ),
  );
}

enum PeerAction { trust, forget }

Future<PeerAction?> showPeerDialog(BuildContext context, Peer peer) {
  return showDialog<PeerAction>(
    context: context,
    builder: (context) => AlertDialog(
      icon: Icon(
        peer.trusted
            ? Icons.verified_user_outlined
            : Icons.phonelink_lock_rounded,
        color: context.colors.primary,
      ),
      title: Text(peer.device.name),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            peer.trusted
                ? 'Files from this device are accepted automatically. Turn off trust to approve transfers again.'
                : 'Trust this device to accept its files automatically. Only enable this for a device you control.',
          ),
          const SizedBox(height: 14),
          const Text('Paired key fingerprint', style: emphasis),
          const SizedBox(height: 5),
          SelectableText(
            formatFingerprint(peer.device.pin),
            style: TextStyle(
              fontFamily: 'monospace',
              color: context.colors.onSurfaceVariant,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, PeerAction.forget),
          child: const Text('Forget device'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, PeerAction.trust),
          child: Text(peer.trusted ? 'Turn off trust' : 'Trust this device'),
        ),
      ],
    ),
  );
}

Future<String?> showReceivedDialog(
  BuildContext context,
  List<FileSystemEntity> recent,
  String? receiveFolder,
) {
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Received'),
      content: SizedBox(
        width: 420,
        child: recent.isEmpty
            ? Text(
                receiveFolder == null
                    ? 'Files saved in Nearwire will appear here.'
                    : 'Transfers are saved to $receiveFolder. Files that still need to be saved appear here.',
              )
            : SizedBox(
                height: min(440.0, recent.length * 66.0),
                child: ListView(
                  children: [
                    for (final item in recent)
                      ListTile(
                        leading: Icon(
                          item is Directory
                              ? Icons.folder_open_outlined
                              : Icons.insert_drive_file_outlined,
                        ),
                        title: Text(
                          p.basename(item.path).startsWith('.nearwire-ready-')
                              ? 'Transfer to recover'
                              : p.basename(item.path),
                        ),
                        subtitle: const Text('Save to a folder'),
                        onTap: () => Navigator.pop(context, item.path),
                      ),
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Done'),
        ),
      ],
    ),
  );
}
