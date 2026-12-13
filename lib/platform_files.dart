import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'transfer_files.dart';

const _android = MethodChannel('nearwire/storage');
const _runtime = MethodChannel('nearwire/runtime');

bool get supportsBackground => Platform.isAndroid || Platform.isWindows;

Future<Directory> privateDirectory() async => Directory(
  p.join((await getApplicationSupportDirectory()).path, 'Protocol'),
);

Future<bool> backgroundEnabled() async =>
    supportsBackground &&
    (await _runtime.invokeMethod<bool>('background') ?? false);

Future<bool> setBackground(bool enabled) async =>
    await _runtime.invokeMethod<bool>('setBackground', enabled) ?? false;

Future<bool> startupEnabled() async =>
    Platform.isWindows &&
    (await _runtime.invokeMethod<bool>('startup') ?? false);

Future<bool> setStartup(bool enabled) async =>
    await _runtime.invokeMethod<bool>('setStartup', enabled) ?? false;

Future<void> notifyRequest(String message) async {
  if (supportsBackground) await _runtime.invokeMethod<void>('notify', message);
}

void onBackgroundStopped(void Function()? callback) {
  if (!Platform.isAndroid) return;
  _runtime.setMethodCallHandler(
    callback == null
        ? null
        : (message) async {
            if (message.method == 'backgroundStopped') callback();
          },
  );
}

Future<void> updateRuntime({
  required bool discovery,
  required bool busy,
}) async {
  if (!Platform.isAndroid) return;
  await _runtime.invokeMethod<void>('discovery', discovery);
  await _runtime.invokeMethod<void>('busy', busy);
}

bool get isDesktop => Platform.isWindows || Platform.isLinux;

String get platformLabel => switch (Platform.operatingSystem) {
  'windows' => 'Windows',
  'linux' => 'Linux',
  'android' => 'Android',
  _ => throw UnsupportedError(
    'Nearwire is available on Android, Linux, and Windows.',
  ),
};

Future<String> platformName() async {
  if (Platform.isAndroid) {
    return (await _android.invokeMethod<String>('deviceName')) ?? 'Android';
  }
  return Platform.environment['COMPUTERNAME'] ?? Platform.localHostname;
}

Future<Directory> receiveDirectory() async {
  final support = await getApplicationSupportDirectory();
  if (Platform.isAndroid) return Directory(p.join(support.path, 'Received'));
  final settings = File(p.join(support.path, 'receive-folder.txt'));
  if (await settings.exists()) {
    final stored = (await settings.readAsString()).trim();
    if (stored.isNotEmpty && await Directory(stored).exists()) {
      return Directory(stored);
    }
  }
  final downloads = await getDownloadsDirectory() ?? support;
  return Directory(p.join(downloads.path, 'Nearwire'));
}

Future<Directory?> changeReceiveDirectory() async {
  final path = await getDirectoryPath(confirmButtonText: 'Save here');
  if (path == null) return null;
  final support = await getApplicationSupportDirectory();
  await support.create(recursive: true);
  await File(p.join(support.path, 'receive-folder.txt'))
      .writeAsString(path, flush: true);
  return Directory(path);
}

Future<List<FileEntry>> pickEntries({required bool folder}) async {
  if (Platform.isAndroid) {
    final files = await _android.invokeListMethod<Object?>(
      folder ? 'pickFolder' : 'pickFiles',
    );
    if (files == null) return [];
    return files.map((file) {
      final fields = file as Map<Object?, Object?>;
      final isDirectory = fields['directory'] as bool;
      return FileEntry(
        fields['path'] as String,
        fields['size'] as int,
        directory: isDirectory,
        read: isDirectory
            ? null
            : () => _readAndroid(fields['uri'] as String, 0),
        seek: isDirectory
            ? null
            : (offset) => _readAndroid(fields['uri'] as String, offset),
      );
    }).toList();
  }

  if (folder) {
    final path = await getDirectoryPath(confirmButtonText: 'Select folder');
    return path == null ? [] : entriesForLocalPaths([path]);
  }
  final files = await openFiles(confirmButtonText: 'Select files');
  return entriesForLocalPaths(files.map((file) => file.path));
}

Stream<List<int>> _readAndroid(String uri, int offset) async* {
  final id = await _android.invokeMethod<int>('openRead', {
    'uri': uri,
    'offset': offset,
  });
  if (id == null) {
    throw const FileSystemException('Android could not open this file.');
  }
  try {
    Uint8List? bytes;
    while ((bytes = await _android.invokeMethod<Uint8List>('read', {
          'id': id,
        })) !=
        null) {
      yield bytes!;
    }
  } finally {
    await _android.invokeMethod<void>('closeRead', {'id': id});
  }
}

Future<void> keepAwake(bool enabled) async {
  if (Platform.isAndroid) {
    await _android.invokeMethod<void>('keepAwake', {'enabled': enabled});
  }
}

Future<bool> showReceived(String path) async {
  if (Platform.isAndroid) {
    return await _android.invokeMethod<bool>('export', {'source': path}) ??
        false;
  }
  if (Platform.isLinux) {
    final result = await Process.run('xdg-open', [path]);
    if (result.exitCode != 0) {
      throw FileSystemException('Could not open the saved folder.', path);
    }
  } else {
    await Process.start('explorer.exe', [
      path,
    ], mode: ProcessStartMode.detached);
  }
  return true;
}
