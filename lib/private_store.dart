import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'identity.dart';

class PrivateStore {
  PrivateStore(this.directory);

  final Directory directory;
  Future<void> _tail = Future<void>.value();

  Future<Map<String, dynamic>?> read(String name) async {
    final file = File(p.join(directory.path, name));
    if (!await file.exists()) return null;
    final data = jsonDecode(await file.readAsString());
    if (data is! Map<String, dynamic>) {
      throw const FormatException('Nearwire settings could not be read.');
    }
    return data;
  }

  Future<void> write(String name, Map<String, Object> data) {
    final json = jsonEncode(data);
    final pending = _tail.then((_) async {
      await directory.create(recursive: true);
      if (Platform.isLinux) {
        final result = await Process.run('chmod', ['700', directory.path]);
        if (result.exitCode != 0) {
          throw const FileSystemException('Cannot protect device keys.');
        }
      }
      final temporary = File(p.join(directory.path, '.${secret()}.tmp'));
      try {
        await temporary.writeAsString(json, flush: true);
        if (Platform.isLinux) {
          final result = await Process.run('chmod', ['600', temporary.path]);
          if (result.exitCode != 0) {
            throw const FileSystemException('Cannot protect device keys.');
          }
        }
        await temporary.rename(p.join(directory.path, name));
      } finally {
        if (await temporary.exists()) await temporary.delete();
      }
    });
    _tail = pending.then<void>((_) {}, onError: (Object _) {});
    return pending;
  }
}
