import 'dart:io';

import 'package:path/path.dart' as p;

import 'receive_files.dart';
import 'wire.dart';

/// Serializes publishing so files from separate transfers resolve conflicts
/// against the results of the previous transfer.
class ReceiveDelivery {
  final _pending = <TransferProgress>{};
  TransferProgress? _lastQueued;
  Future<void> _tail = Future<void>.value();

  bool get busy => _pending.isNotEmpty;

  bool isPublishing(TransferProgress transfer) => _pending.contains(transfer);

  void queueCompletedTransfer(
    Wire wire, {
    required Future<ConflictChoice> Function(String, bool) resolve,
    required void Function() onFinished,
  }) {
    final transfer = wire.receiving;
    if (!wire.deferDelivery ||
        transfer == null ||
        !transfer.successful ||
        transfer.savedTo == null ||
        identical(_lastQueued, transfer)) {
      return;
    }

    _lastQueued = transfer;
    final path = transfer.savedTo!;
    _pending.add(transfer);
    _tail = _tail.then((_) async {
      try {
        await _publish(
          transfer,
          path,
          (name) => resolve(name, transfer.batch.entries.length > 1),
        );
      } finally {
        _pending.remove(transfer);
        onFinished();
      }
    });
  }

  Future<void> _publish(
    TransferProgress transfer,
    String path,
    ResolveConflict resolve,
  ) async {
    try {
      final folder =
          transfer.receiveTarget ??
          LocalReceiveFolder(Directory(transfer.receiveDirectory!));
      final result = await deliverFiles(
        Directory(path),
        folder,
        resolve: resolve,
      );
      transfer.renamedItems = result.renamed;
      transfer.skippedItems = result.skipped;
      transfer.publishedTo = folder.label;
      transfer.savedTo = folder is LocalReceiveFolder ? folder.root.path : null;
      transfer.status = result.skipped > 0 && result.files == 0
          ? 'Incoming files skipped'
          : 'Received';
    } catch (_) {
      transfer.publishFailed = true;
      transfer.status = 'Some files need recovery';
    }
  }

  Future<List<FileSystemEntity>> inbox(Directory source) async {
    if (!await source.exists()) return [];
    final items = await source.list(followLinks: false).where((item) {
      final name = p.basename(item.path);
      return item is! Link &&
          !name.startsWith('.nearwire-part-') &&
          !_pending.any((transfer) => transfer.savedTo == item.path);
    }).toList();
    return items..sort((a, b) => a.path.compareTo(b.path));
  }

  Future<ReceiveResult> exportInboxItem(
    String path,
    ReceiveFolder folder,
    Future<ConflictChoice> Function(String, bool) resolve,
  ) async {
    final name = p.basename(path);
    final recovery = name.startsWith('.nearwire-ready-');
    final unpack =
        recovery ||
        name.startsWith('Nearwire ') && await Directory(path).exists();
    return deliverFiles(
      Directory(unpack ? path : p.dirname(path)),
      folder,
      onlyNames: unpack ? null : {name},
      removeSource: recovery,
      resolve: (name) => resolve(name, unpack || Directory(path).existsSync()),
    );
  }
}
