import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nearwire/transfer_files.dart';
import 'package:nearwire/wire.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory temp;
  late Wire pc;
  late Wire phone;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('nearwire-test-');
    pc = Wire(
      name: 'Test PC',
      platform: 'Windows',
      destination: Directory(p.join(temp.path, 'pc')),
    );
    phone = Wire(
      name: 'Test phone',
      platform: 'Android',
      destination: Directory(p.join(temp.path, 'phone')),
    );
    await Future.wait([
      pc.start(bindAddress: InternetAddress.loopbackIPv4),
      phone.start(bindAddress: InternetAddress.loopbackIPv4),
    ]);
  });

  tearDown(() async {
    pc.dispose();
    phone.dispose();
    await temp.delete(recursive: true);
  });

  test('QR pairing, explicit receive approval, and a streamed folder round trip', () async {
    final invite = Invite.parse((await pc.openInvite()).encode());
    pc.addListener(() => pc.approval?.answer(true));
    final peer = await phone.pair(invite.device, inviteKey: invite.key);
    expect(pc.peers.single.device.name, 'Test phone');
    expect(peer.device.name, 'Test PC');

    const mib = 1024 * 1024;
    final size =
        (int.tryParse(Platform.environment['NEARWIRE_BENCH_MIB'] ?? '') ?? 8) *
        mib;
    final folder = Directory(p.join(temp.path, 'photos'));
    await Directory(p.join(folder.path, 'empty')).create(recursive: true);
    final nested = await Directory(p.join(folder.path, 'trip')).create();
    final source = File(p.join(nested.path, 'video.bin'));
    final bytes = Uint8List.fromList(
      List.generate(mib, (index) => (index * 31 + index ~/ 8191) % 256),
    );
    final output = source.openWrite();
    for (var offset = 0; offset < size; offset += bytes.length) {
      output.add(bytes);
      if (offset % (8 * mib) == 0) await output.flush();
    }
    await output.close();
    await File(p.join(nested.path, 'empty.txt')).create();
    await File(p.join(nested.path, 'notes.txt')).writeAsString('LAN only.');

    final batch = FileBatch(await entriesForLocalPaths([folder.path]));
    final clock = Stopwatch()..start();
    await phone.send(peer, batch);
    clock.stop();
    expect(phone.sending?.status, 'Sent');
    expect(pc.receiving?.status, 'Received');
    expect(pc.receiving?.bytes, batch.bytes);
    final received = p.join(pc.receiving!.savedTo!, 'photos');
    expect(await Directory(p.join(received, 'empty')).exists(), isTrue);
    expect(await File(p.join(received, 'trip', 'empty.txt')).length(), 0);
    expect(
      await File(p.join(received, 'trip', 'notes.txt')).readAsString(),
      'LAN only.',
    );
    final copy = File(p.join(received, 'trip', 'video.bin'));
    expect(await copy.length(), size);
    expect(
      await sha256.bind(copy.openRead()).first,
      await sha256.bind(source.openRead()).first,
    );
    // ignore: avoid_print
    print(
      'Streamed ${size ~/ mib} MiB in ${clock.elapsedMilliseconds} ms over TLS loopback.',
    );

    phone.addListener(() => phone.approval?.answer(true));
    final reply = FileBatch(
      await entriesForLocalPaths([p.join(received, 'trip', 'notes.txt')]),
    );
    await pc.send(pc.peers.single, reply);
    expect(phone.receiving?.successful, isTrue);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test(
    'optional discovery pairing presents the same confirmation code',
    () async {
      await pc.setDiscovery(true);
      final device = (await pc.openInvite()).device;
      final phoneDevice = (await phone.openInvite()).device;
      final broadcaster = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      try {
        broadcaster.send(
          utf8.encode(jsonEncode({'nearwire': 1, ...phoneDevice.toJson()})),
          InternetAddress.loopbackIPv4,
          45837,
        );
        for (var i = 0; i < 30 && pc.nearby.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(pc.nearby.single.pin, phoneDevice.pin);
      } finally {
        broadcaster.close();
      }
      pc.addListener(() {
        final approval = pc.approval;
        if (approval == null) return;
        expect(approval.code, phone.outgoingCode);
        expect(approval.code, matches(RegExp(r'^\d{6}$')));
        approval.answer(true);
      });
      expect((await phone.pair(device)).device.name, 'Test PC');
      await pc.setDiscovery(false);
      expect(pc.discoverable, isFalse);
      expect(pc.nearby, isEmpty);
    },
  );

  test(
    'rejects a mismatched TLS pin before showing a pairing prompt',
    () async {
      final invite = await pc.openInvite();
      final device = invite.device;
      final impersonator = Device(
        device.name,
        device.platform,
        device.addresses,
        device.port,
        '0' * 64,
      );
      await expectLater(
        phone.pair(impersonator, inviteKey: invite.key),
        throwsA(isA<WireError>()),
      );
      expect(pc.approval, isNull);
      expect(pc.peers, isEmpty);
    },
  );

  test('declined uploads leave the destination untouched', () async {
    final invite = await pc.openInvite();
    pc.addListener(() {
      final prompt = pc.approval;
      if (prompt != null) prompt.answer(prompt.batch == null);
    });
    final peer = await phone.pair(invite.device, inviteKey: invite.key);
    final entry = FileEntry('hello.txt', 1, read: () => Stream.value([42]));
    await phone.send(peer, FileBatch([entry]));
    expect(phone.sending?.successful, isFalse);
    expect(await pc.destination.exists(), isFalse);
  });

  test(
    'an interrupted upload removes staging and leaves no received folder',
    () async {
      final invite = await pc.openInvite();
      pc.addListener(() => pc.approval?.answer(true));
      final peer = await phone.pair(invite.device, inviteKey: invite.key);
      final entry = FileEntry(
        'video.bin',
        8 * 1024 * 1024,
        read: () async* {
          yield Uint8List(1024 * 1024);
          await Future<void>.delayed(const Duration(seconds: 1));
          throw const FileSystemException('Simulated source error');
        },
      );
      await phone.send(peer, FileBatch([entry]));
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(phone.sending?.successful, isFalse);
      expect(pc.receiving?.successful, isFalse);
      expect(pc.receiving?.done, isTrue);
      expect(await pc.destination.list().toList(), isEmpty);
    },
  );

  test(
    'blocks traversal, Windows special names, and case-insensitive collisions',
    () {
      expect(
        () => FileBatch([const FileEntry('../escape', 0)]),
        throwsFormatException,
      );
      expect(
        () => FileBatch([const FileEntry('a/NUL.txt', 0)]),
        throwsFormatException,
      );
      expect(
        () => FileBatch([const FileEntry('a/hello.txt:stream', 0)]),
        throwsFormatException,
      );
      expect(
        () => FileBatch([
          const FileEntry('photos/a.jpg', 0),
          const FileEntry('Photos/b.jpg', 0),
        ]),
        throwsFormatException,
      );
      expect(
        () =>
            FileBatch([const FileEntry('a/b.txt', 0), const FileEntry('a', 0)]),
        throwsFormatException,
      );
    },
  );
}
