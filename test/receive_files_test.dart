import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nearwire/receive_files.dart';
import 'package:path/path.dart' as p;

class _CannotReplace implements ReceiveFolder {
  _CannotReplace(this.local);
  final LocalReceiveFolder local;

  @override
  String get label => local.label;

  @override
  Future<Map<String, ReceiveItem>> children() => local.children();

  @override
  Future<ReceiveFolder> directory(String name) => local.directory(name);

  @override
  Future<void> putFile(File source, String name, {required bool replace}) {
    if (replace) throw FileSystemException('The original file is locked.');
    return local.putFile(source, name, replace: false);
  }
}

void main() {
  late Directory root;
  late Directory incoming;
  late Directory destination;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('nearwire-delivery-');
    incoming = await Directory(p.join(root.path, 'staged')).create();
    destination = await Directory(p.join(root.path, 'destination')).create();
  });
  tearDown(() => root.delete(recursive: true));

  Future<void> write(Directory directory, String path, String contents) async {
    final file = await File(p.join(directory.path, path))
        .create(recursive: true);
    await file.writeAsString(contents);
  }

  Future<String> saved(String name) =>
      File(p.join(destination.path, name)).readAsString();

  test(
    'preserves names and merges incoming folders without an outer wrapper',
    () async {
      await write(incoming, 'clip.mov', 'clip');
      await write(incoming, 'photos/trip.jpg', 'photo');
      await Directory(p.join(incoming.path, 'photos', 'empty')).create();
      await write(destination, 'photos/local.jpg', 'local');

      await deliverFiles(incoming, LocalReceiveFolder(destination));
      expect(await saved('clip.mov'), 'clip');
      expect(await saved('photos/trip.jpg'), 'photo');
      expect(await saved('photos/local.jpg'), 'local');
      expect(
        await Directory(p.join(destination.path, 'photos', 'empty')).exists(),
        isTrue,
      );
      expect(await incoming.exists(), isFalse);
    },
  );

  test(
    'applies rename to all conflicts and reserves incoming original names',
    () async {
      await write(destination, 'report.pdf', 'original');
      await write(destination, 'notes.txt', 'original notes');
      await write(incoming, 'report.pdf', 'new report');
      await write(incoming, 'report (1).pdf', 'other report');
      await write(incoming, 'notes.txt', 'new notes');
      var prompts = 0;

      final result = await deliverFiles(
        incoming,
        LocalReceiveFolder(destination),
        resolve: (_) async {
          prompts++;
          return (action: ConflictAction.rename, applyToAll: true);
        },
      );
      expect(prompts, 1);
      expect(result.renamed, 2);
      expect(await saved('report.pdf'), 'original');
      expect(await saved('report (1).pdf'), 'other report');
      expect(await saved('report (2).pdf'), 'new report');
      expect(await saved('notes (1).txt'), 'new notes');
    },
  );

  test(
    'replaces one file and skips another without altering the original',
    () async {
      for (final name in ['replace.txt', 'keep.txt']) {
        await write(incoming, name, 'new');
        await write(destination, name, 'old');
      }

      final result = await deliverFiles(
        incoming,
        LocalReceiveFolder(destination),
        resolve: (name) async => (
          action: name == 'replace.txt'
              ? ConflictAction.replace
              : ConflictAction.skip,
          applyToAll: false,
        ),
      );
      expect(result.skipped, 1);
      expect(await saved('replace.txt'), 'new');
      expect(await saved('keep.txt'), 'old');
    },
  );

  test(
    'falls back to a numbered sibling if the original cannot be replaced',
    () async {
      await write(incoming, 'locked.rar', 'incoming archive');
      await write(destination, 'locked.rar', 'original archive');
      final result = await deliverFiles(
        incoming,
        _CannotReplace(LocalReceiveFolder(destination)),
        resolve: (_) async =>
            (action: ConflictAction.replace, applyToAll: false),
      );
      expect(result.renamed, 1);
      expect(await saved('locked.rar'), 'original archive');
      expect(await saved('locked (1).rar'), 'incoming archive');
    },
  );
}
