import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nearwire/block_transfer.dart';
import 'package:nearwire/transfer_files.dart';
import 'package:nearwire/wire.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory temp;
  late Wire pc;
  late Wire phone;
  late int discoveryPort;
  late bool Function(int)? dropAcknowledgement;

  test('block checksum matches the published CRC-32 vector', () {
    expect(
      blockChecksum(Uint8List.fromList(utf8.encode('123456789'))),
      'cbf43926',
    );
  });

  setUp(() async {
    dropAcknowledgement = null;
    temp = await Directory.systemTemp.createTemp('nearwire-test-');
    final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    discoveryPort = socket.port;
    socket.close();
    pc = Wire(
      name: 'Test PC',
      discoveryPort: discoveryPort,
      platform: 'Windows',
      destination: Directory(p.join(temp.path, 'pc')),
      dropAcknowledgement: (block) => dropAcknowledgement?.call(block) ?? false,
    );
    phone = Wire(
      name: 'Test phone',
      discoveryPort: discoveryPort,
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
          utf8.encode(
            jsonEncode({'nearwire': wireVersion, ...phoneDevice.toJson()}),
          ),
          InternetAddress.loopbackIPv4,
          discoveryPort,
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

  test(
    'approve to uses the alternate directory only for that transfer',
    () async {
      final invite = await pc.openInvite();
      final alternate = Directory(p.join(temp.path, 'picked'));
      var chooseAlternate = true;
      pc.addListener(() {
        final prompt = pc.approval;
        if (prompt == null) return;
        if (prompt.batch != null && chooseAlternate) {
          prompt.destination = alternate;
        }
        prompt.answer(true);
      });
      final peer = await phone.pair(invite.device, inviteKey: invite.key);
      final source = await File(p.join(temp.path, 'archive.rar'))
          .writeAsString('archive');
      final batch = FileBatch(await entriesForLocalPaths([source.path]));

      await phone.send(peer, batch);
      expect(
        await File(p.join(alternate.path, 'archive.rar')).readAsString(),
        'archive',
      );
      expect(await pc.destination.exists(), isFalse);
      chooseAlternate = false;
      await phone.send(peer, batch);
      expect(
        await File(p.join(pc.destination.path, 'archive.rar')).readAsString(),
        'archive',
      );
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
        blockSize * 2,
        read: () async* {
          yield Uint8List(blockSize);
          await Future<void>.delayed(const Duration(seconds: 1));
          throw const FileSystemException('Simulated source error');
        },
      );
      await phone.send(peer, FileBatch([entry]));
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(phone.sending?.successful, isFalse);
      expect(pc.receiving?.successful, isFalse);
      expect(pc.receiving?.done, isTrue);
      if (await pc.destination.exists()) {
        expect(await pc.destination.list().toList(), isEmpty);
      }
    },
  );

  test(
    'acknowledgement loss retransmits one block without duplicating bytes',
    () async {
      final seen = <int>[];
      dropAcknowledgement = (block) {
        seen.add(block);
        return block == 1 && seen.where((value) => value == 1).length == 1;
      };
      pc.addListener(() => pc.approval?.answer(true));
      final invite = await pc.openInvite();
      final peer = await phone.pair(invite.device, inviteKey: invite.key);
      final bytes = Uint8List.fromList(
        List.generate(blockSize * 2 + 173, (index) => index % 239),
      );
      final file = File(p.join(temp.path, 'archive.rar'));
      await file.writeAsBytes(bytes);
      await phone.send(
        peer,
        FileBatch(await entriesForLocalPaths([file.path])),
      );
      expect(phone.sending?.successful, isTrue, reason: phone.sending?.status);
      expect(seen, [0, 1, 1, 2]);
      final received = File(p.join(pc.receiving!.savedTo!, 'archive.rar'));
      expect(await received.length(), bytes.length);
      expect(
        await sha256.bind(received.openRead()).first,
        sha256.convert(bytes),
      );
    },
  );

  test(
    'trust survives a new engine and only the approved peer skips prompts',
    () async {
      final directory = Directory(p.join(temp.path, 'trusted-identity'));
      final destination = Directory(p.join(temp.path, 'trusted-received'));
      Wire create() => Wire(
        name: 'Trusted PC',
        platform: 'Windows',
        destination: destination,
        privateDirectory: directory,
      );
      var receiver = create();
      await receiver.start(bindAddress: InternetAddress.loopbackIPv4);
      final invite = await receiver.openInvite();
      receiver.addListener(() => receiver.approval?.answer(true));
      final peer = await phone.pair(invite.device, inviteKey: invite.key);
      await receiver.setTrusted(receiver.peers.single, true);
      receiver.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      receiver = create();
      addTearDown(receiver.dispose);
      await receiver.start(
        bindAddress: InternetAddress.loopbackIPv4,
        port: invite.device.port,
      );
      expect(receiver.keyFingerprint, invite.device.pin);
      expect(receiver.peers.single.trusted, isTrue);
      var prompted = false;
      receiver.addListener(() {
        if (receiver.approval != null) {
          prompted = true;
          receiver.approval?.answer(false);
        }
      });
      final file = File(p.join(temp.path, 'trust.txt'));
      await file.writeAsString('trusted transfer');
      await phone.send(
        peer,
        FileBatch(await entriesForLocalPaths([file.path])),
      );
      expect(phone.sending?.successful, isTrue, reason: phone.sending?.status);
      expect(prompted, isFalse);
      await receiver.setTrusted(receiver.peers.single, false);
      await phone.send(
        peer,
        FileBatch(await entriesForLocalPaths([file.path])),
      );
      expect(phone.sending?.successful, isFalse);
      expect(prompted, isTrue);
    },
  );

  test('the sender drains its queue in order', () async {
    pc.addListener(() => pc.approval?.answer(true));
    final invite = await pc.openInvite();
    final peer = await phone.pair(invite.device, inviteKey: invite.key);
    final gate = Completer<void>();
    final first = FileBatch([
      FileEntry(
        'first.bin',
        1,
        read: () async* {
          await gate.future;
          yield [1];
        },
      ),
    ]);
    final second = FileBatch([
      FileEntry('second.bin', 1, read: () => Stream.value([2])),
    ]);
    final outgoing = phone.send(peer, first);
    await phone.send(peer, second);
    expect(phone.queued.single.batch, same(second));
    gate.complete();
    await outgoing;
    for (
      var i = 0;
      i < 100 &&
          !(phone.sending?.batch == second && phone.sending?.done == true);
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(phone.queued, isEmpty);
    expect(phone.sending?.batch, same(second));
    expect(phone.sending?.successful, isTrue, reason: phone.sending?.status);
  });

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
