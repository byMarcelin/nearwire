import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

const maxManifestBytes = 2 * 1024 * 1024;
const maxEntries = 10000;

final _invalidName = RegExp(r'[\x00-\x1f\x7f<>:"\\|?*]|[. ]$');
final _reservedName = RegExp(
  r'^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³]|CONIN\$|CONOUT\$)$',
  caseSensitive: false,
);

List<String> pathSegments(String path) {
  final parts = path.split('/');
  if (path.length > 1024 ||
      parts.length > 64 ||
      parts.any(
        (part) =>
            part.isEmpty ||
            utf8.encode(part).length > 255 ||
            _invalidName.hasMatch(part) ||
            _reservedName.hasMatch(part.split('.').first.trimRight()),
      )) {
    throw FormatException('This name cannot be saved across devices: $path');
  }
  return parts;
}

class FileEntry {
  const FileEntry(
    this.path,
    this.size, {
    this.directory = false,
    this.read,
    this.seek,
  });

  final String path;
  final int size;
  final bool directory;
  final Stream<List<int>> Function()? read;
  final Stream<List<int>> Function(int offset)? seek;

  Map<String, Object> toJson() => {
    'path': path,
    'size': size,
    'directory': directory,
  };

  static FileEntry fromJson(Object? value) {
    if (value
        case {'path': String path, 'size': int size, 'directory': bool dir}
        when size >= 0 && size <= 1 << 50 && (!dir || size == 0)) {
      return FileEntry(path, size, directory: dir);
    }
    throw const FormatException('Invalid file information.');
  }
}

class FileBatch {
  FileBatch(Iterable<FileEntry> source) : entries = List.unmodifiable(source) {
    if (entries.isEmpty || entries.length > maxEntries) {
      throw const FormatException(
        'Choose between 1 and 10,000 files and folders.',
      );
    }
    if (bytes < 0 || bytes > 16 * (1 << 40)) {
      throw const FormatException('A batch supports up to 16 TiB.');
    }
    final directories = <String, String>{};
    final files = <String>{};
    final listed = <String>{};
    for (final entry in entries) {
      final parts = pathSegments(entry.path);
      if (!listed.add(entry.path.toLowerCase())) {
        throw FormatException('Two items use the same name: ${entry.path}');
      }
      var parent = '';
      for (var i = 0; i < parts.length; i++) {
        parent = i == 0 ? parts[i] : '$parent/${parts[i]}';
        final key = parent.toLowerCase();
        if (files.contains(key)) {
          throw FormatException('Conflicting path: $parent');
        }
        if (i == parts.length - 1 && !entry.directory) {
          if (directories.containsKey(key)) {
            throw FormatException('Conflicting path: $parent');
          }
          files.add(key);
        } else if (directories.putIfAbsent(key, () => parent) != parent) {
          throw FormatException(
            'Folder names differ only by capitalization: $parent',
          );
        }
      }
    }
  }

  final List<FileEntry> entries;
  late final int bytes = entries.fold(0, (sum, entry) => sum + entry.size);
  late final int fileCount = entries.where((entry) => !entry.directory).length;

  String get caption {
    final roots = entries.map((entry) => entry.path.split('/').first).toSet();
    return roots.length == 1 ? roots.single : '${roots.length} items';
  }
}

Future<List<FileEntry>> entriesForLocalPaths(Iterable<String> paths) async {
  final entries = <FileEntry>[];
  void add(FileEntry entry) {
    if (entries.length == maxEntries) {
      throw const FormatException(
        'A transfer supports up to 10,000 files and folders.',
      );
    }
    entries.add(entry);
  }

  for (final path in paths) {
    final root = p.basename(p.normalize(path));
    switch (await FileSystemEntity.type(path, followLinks: false)) {
      case FileSystemEntityType.file:
        final file = File(path);
        add(
          FileEntry(
            root,
            await file.length(),
            read: file.openRead,
            seek: file.openRead,
          ),
        );
      case FileSystemEntityType.directory:
        add(FileEntry(root, 0, directory: true));
        await for (final child in Directory(
          path,
        ).list(recursive: true, followLinks: false)) {
          final relative = p
              .split(p.relative(child.path, from: path))
              .join('/');
          if (child is Directory) {
            add(FileEntry('$root/$relative', 0, directory: true));
          } else if (child is File) {
            add(
              FileEntry(
                '$root/$relative',
                await child.length(),
                read: child.openRead,
                seek: child.openRead,
              ),
            );
          }
        }
      default:
        throw const FormatException('Choose a regular file or folder.');
    }
  }
  return entries;
}
