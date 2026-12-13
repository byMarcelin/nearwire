import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'receive_files.dart';
import 'transfer_files.dart';

const blockSize = 8 * 1024 * 1024;
const blockIdle = Duration(seconds: 40);

final _crcTable = Uint32List.fromList(
  List.generate(256, (index) {
    var value = index;
    for (var bit = 0; bit < 8; bit++) {
      value = (value >>> 1) ^ ((value & 1) == 0 ? 0 : 0xedb88320);
    }
    return value;
  }),
);

/// TLS authenticates the wire data. CRC-32 verifies the complete block
/// before committing it and identifies duplicate acknowledgements cheaply.
String blockChecksum(Uint8List bytes) {
  var crc = 0xffffffff;
  for (var i = 0; i < bytes.length; i++) {
    crc = _crcTable[(crc ^ bytes[i]) & 0xff] ^ (crc >>> 8);
  }
  return (crc ^ 0xffffffff).toRadixString(16).padLeft(8, '0');
}

int blockLength(int bytes, int index) =>
    min(blockSize, max(0, bytes - index * blockSize));

/// The sender retains each block until the receiver acknowledges it. Sources
/// are streamed and can provide a seek function when opened after a retry.
Stream<Uint8List> readBlocks(FileBatch batch, int firstBlock) async* {
  var skip = firstBlock * blockSize;
  var block = Uint8List(blockSize);
  var cursor = 0;
  for (final entry in batch.entries) {
    if (entry.directory) continue;
    if (skip >= entry.size && entry.size != 0) {
      skip -= entry.size;
      continue;
    }
    final start = min(skip, entry.size);
    skip -= start;
    var remaining = entry.size - start;
    var discard = entry.seek == null ? start : 0;
    final source = entry.seek?.call(start) ?? entry.read!();
    await for (final bytes in source.timeout(blockIdle)) {
      final ignored = min(bytes.length, discard);
      discard -= ignored;
      var offset = ignored;
      remaining -= bytes.length - ignored;
      if (remaining < 0) {
        throw const FileSystemException(
          'A source file grew during the transfer.',
        );
      }
      while (offset < bytes.length) {
        final count = min(block.length - cursor, bytes.length - offset);
        block.setRange(cursor, cursor + count, bytes, offset);
        cursor += count;
        offset += count;
        if (cursor == block.length) {
          yield block;
          block = Uint8List(blockSize);
          cursor = 0;
        }
      }
    }
    if (remaining != 0 || discard != 0) {
      throw const FileSystemException(
        'A source file changed during the transfer.',
      );
    }
  }
  if (cursor > 0) yield Uint8List.sublistView(block, 0, cursor);
}

/// A block is validated before any write. A failed disk write discards the
/// staged batch so the receiver never acknowledges partially written data.
class StagedBatch {
  StagedBatch(this.destination, this.batch);

  final Directory destination;
  final FileBatch batch;
  Directory? _staging;
  int _entry = 0;
  int _written = 0;

  Future<void> _open() async {
    if (_staging != null) return;
    await destination.create(recursive: true);
    _staging = await destination.createTemp('.nearwire-part-');
  }

  String _path(FileEntry entry) =>
      p.joinAll([_staging!.path, ...pathSegments(entry.path)]);

  Future<void> _prepareEntry() async {
    while (_entry < batch.entries.length) {
      final entry = batch.entries[_entry];
      if (!entry.directory && entry.size > 0) return;
      final path = _path(entry);
      if (entry.directory) {
        await Directory(path).create(recursive: true);
      } else {
        await File(path).create(recursive: true);
      }
      _entry++;
    }
  }

  Future<void> append(Uint8List bytes) async {
    await _open();
    var offset = 0;
    while (offset < bytes.length) {
      await _prepareEntry();
      if (_entry == batch.entries.length) {
        throw StateError('Unexpected block length.');
      }
      final entry = batch.entries[_entry];
      final file = File(_path(entry));
      if (_written == 0) await file.parent.create(recursive: true);
      final count = min(bytes.length - offset, entry.size - _written);
      final output = await file.open(mode: FileMode.append);
      try {
        await output.writeFrom(bytes, offset, offset + count);
      } finally {
        await output.close();
      }
      offset += count;
      _written += count;
      if (_written == entry.size) {
        _entry++;
        _written = 0;
      }
    }
  }

  Future<String> finish({bool deferDelivery = false}) async {
    await _open();
    await _prepareEntry();
    if (_entry != batch.entries.length) {
      throw StateError('The batch is incomplete.');
    }
    final staging = _staging!;
    final ready = await staging.rename(
      p.join(
        destination.path,
        p
            .basename(staging.path)
            .replaceFirst('.nearwire-part-', '.nearwire-ready-'),
      ),
    );
    _staging = null;
    if (deferDelivery) return ready.path;
    await deliverFiles(ready, LocalReceiveFolder(destination));
    return destination.path;
  }

  Future<void> discard() async {
    final staging = _staging;
    _staging = null;
    if (staging != null && await staging.exists()) {
      await staging.delete(recursive: true);
    }
  }
}
