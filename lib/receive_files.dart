import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

enum ConflictAction { replace, rename, skip }

typedef ConflictChoice = ({ConflictAction action, bool applyToAll});
typedef ResolveConflict = Future<ConflictChoice> Function(String path);

enum ReceiveItem { file, directory, other }

abstract interface class ReceiveFolder {
  String get label;
  Future<Map<String, ReceiveItem>> children();
  Future<ReceiveFolder> directory(String name);
  Future<void> putFile(File source, String name, {required bool replace});
}

class LocalReceiveFolder implements ReceiveFolder {
  LocalReceiveFolder(this.root);
  final Directory root;

  @override
  String get label => root.path;

  @override
  Future<Map<String, ReceiveItem>> children() async => {
    await for (final child in root.list(followLinks: false))
      p.basename(child.path): switch (child) {
        File() => ReceiveItem.file,
        Directory() => ReceiveItem.directory,
        _ => ReceiveItem.other,
      },
  };

  @override
  Future<ReceiveFolder> directory(String name) async {
    final path = p.join(root.path, name);
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.directory) {
      throw FileSystemException('The folder name is in use.', path);
    }
    return LocalReceiveFolder(await Directory(path).create());
  }

  @override
  Future<void> putFile(
    File source,
    String name, {
    required bool replace,
  }) async {
    final destination = File(p.join(root.path, name));
    if (replace) {
      if (await FileSystemEntity.type(destination.path, followLinks: false) !=
          FileSystemEntityType.file) {
        throw FileSystemException(
          'The file could not be replaced.',
          destination.path,
        );
      }
      await source.rename(destination.path);
      return;
    }

    await destination.create(exclusive: true);
    try {
      await source.rename(destination.path);
    } catch (_) {
      await destination.delete();
      rethrow;
    }
  }
}

class ReceiveResult {
  int files = 0;
  int renamed = 0;
  int skipped = 0;
}

/// Walks the completed staging tree. Each successful write removes just that
/// staged file, so a later error leaves anything unsaved available for recovery.
Future<ReceiveResult> deliverFiles(
  Directory staged,
  ReceiveFolder folder, {
  ResolveConflict? resolve,
  bool removeSource = true,
  Set<String>? onlyNames,
}) async {
  final result = ReceiveResult();
  ConflictAction? repeated;

  Future<void> deliverDirectory(
    Directory source,
    ReceiveFolder destination,
    String prefix,
  ) async {
    final incoming = await source
        .list(followLinks: false)
        .where(
          (item) =>
              prefix.isNotEmpty ||
              onlyNames == null ||
              onlyNames.contains(p.basename(item.path)),
        )
        .toList();
    final existing = <String, (String, ReceiveItem)>{};
    Future<void> refresh() async {
      existing
        ..clear()
        ..addEntries(
          (await destination.children()).entries.map(
            (entry) =>
                MapEntry(entry.key.toLowerCase(), (entry.key, entry.value)),
          ),
        );
    }

    await refresh();
    final reserved = incoming
        .map((item) => p.basename(item.path).toLowerCase())
        .toSet();

    String rename(String name, bool directory) {
      for (var index = 1; ; index++) {
        final candidate = _numbered(name, index, directory);
        final key = candidate.toLowerCase();
        if (!existing.containsKey(key) && !reserved.contains(key)) {
          return candidate;
        }
      }
    }

    for (final item in incoming) {
      final name = p.basename(item.path);
      final prior = existing[name.toLowerCase()];
      final isFolder = item is Directory;
      if (item is! File && !isFolder) {
        throw FileSystemException('Unexpected staged item.', item.path);
      }
      var target = prior?.$1 ?? name;
      var replace = false;
      if (prior != null && !(isFolder && prior.$2 == ReceiveItem.directory)) {
        final path = '$prefix$name';
        final choice = repeated ?? ConflictAction.rename;
        var action = choice;
        if (repeated == null && resolve != null) {
          final decision = await resolve(path);
          action = decision.action;
          if (decision.applyToAll) repeated = decision.action;
        }
        if (action == ConflictAction.skip) {
          result.skipped++;
          if (removeSource) await item.delete(recursive: isFolder);
          continue;
        }
        replace =
            action == ConflictAction.replace &&
            !isFolder &&
            prior.$2 == ReceiveItem.file;
        if (!replace) target = rename(name, isFolder);
      }

      if (item is Directory) {
        final next = await destination.directory(target);
        await deliverDirectory(item, next, '$prefix$name/');
        if (removeSource) await item.delete();
      } else if (item is File) {
        try {
          await destination.putFile(item, target, replace: replace);
        } catch (_) {
          if (!replace) rethrow;
          await refresh();
          target = rename(name, false);
          await destination.putFile(item, target, replace: false);
        }
        if (removeSource && await item.exists()) await item.delete();
        result.files++;
      }

      if (target != name && target != prior?.$1) result.renamed++;
      existing[target.toLowerCase()] = (
        target,
        isFolder ? ReceiveItem.directory : ReceiveItem.file,
      );
    }
  }

  await deliverDirectory(staged, folder, '');
  if (removeSource && onlyNames == null) await staged.delete();
  return result;
}

String _numbered(String name, int index, bool directory) {
  final extension = directory ? '' : p.extension(name);
  var base = extension.isEmpty
      ? name
      : name.substring(0, name.length - extension.length);
  final suffix = ' ($index)';
  final safeExtension = utf8.encode('$suffix$extension').length >= 255
      ? ''
      : extension;
  while (utf8.encode('$base$suffix$safeExtension').length > 255) {
    final letters = base.runes.toList();
    base = String.fromCharCodes(letters.take(letters.length - 1));
  }
  return '$base$suffix$safeExtension';
}
