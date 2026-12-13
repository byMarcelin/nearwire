import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:flutter/foundation.dart';

import 'block_transfer.dart';
import 'receive_files.dart';
import 'identity.dart';
import 'private_store.dart';
import 'transfer_files.dart';

const _defaultDiscoveryPort = 45837;
const _listenerPort = 45838;
const wireVersion = 2;
const _resumeWindow = Duration(minutes: 4);
const _idle = Duration(seconds: 15);
const _approvalTime = Duration(seconds: 45);
const _connectTime = Duration(seconds: 3);
const _secretPattern = r'^[A-Za-z0-9_-]{32}$';
const _checksumPattern = r'^[a-f0-9]{8}$';
const _pinPattern = r'^[a-f0-9]{64}$';

bool _matches(Object? value, String pattern) =>
    value is String && RegExp(pattern).hasMatch(value);

bool _isAddress(String value) {
  final address = InternetAddress.tryParse(value);
  return address != null &&
      address.type == InternetAddressType.IPv4 &&
      !address.isMulticast &&
      address.rawAddress.first != 0 &&
      !address.rawAddress.every((byte) => byte == 255);
}

String _deviceName(Object? value) {
  if (value is! String ||
      value.trim().isEmpty ||
      value.length > 80 ||
      value.runes.any((rune) => rune < 32 || rune == 127)) {
    throw const FormatException('Invalid device name.');
  }
  return value.trim();
}

class Device {
  const Device(this.name, this.platform, this.addresses, this.port, this.pin);

  final String name;
  final String platform;
  final List<String> addresses;
  final int port;
  final String pin;

  Device at(String address) => Device(name, platform, [address], port, pin);

  Map<String, Object> toJson() => {
    'name': name,
    'os': platform,
    'port': port,
    'pin': pin,
  };

  static Device fromJson(Map<String, dynamic> json, List<String> addresses) {
    final port = json['port'];
    final pin = json['pin'];
    final platform = json['os'];
    if (port is! int ||
        port < 1 ||
        port > 65535 ||
        !_matches(pin, _pinPattern) ||
        !const {'Android', 'Linux', 'Windows'}.contains(platform) ||
        addresses.isEmpty ||
        addresses.length > 12 ||
        !addresses.every(_isAddress)) {
      throw const FormatException('Invalid Nearwire device.');
    }
    return Device(
      _deviceName(json['name']),
      platform as String,
      addresses,
      port,
      pin as String,
    );
  }
}

class Invite {
  const Invite(this.device, this.key);

  final Device device;
  final String key;

  String encode() =>
      'nearwire:'
      '${base64UrlEncode(utf8.encode(jsonEncode({'v': wireVersion, ...device.toJson(), 'ip': device.addresses, 'key': key})))}';

  static Invite parse(String raw) {
    final text = raw.trim();
    if (!text.startsWith('nearwire:') || text.length > 2048) {
      throw const FormatException('Scan or paste a Nearwire invite.');
    }
    final data = _decode(base64Url.decode(text.substring(9)));
    final addresses = data['ip'];
    if (data['v'] != wireVersion ||
        !_matches(data['key'], _secretPattern) ||
        addresses is! List ||
        !addresses.every((ip) => ip is String)) {
      throw const FormatException('Invalid Nearwire invite.');
    }
    return Invite(
      Device.fromJson(data, addresses.cast<String>()),
      data['key'] as String,
    );
  }
}

class Peer {
  Peer(
    this.device,
    this._incomingKey,
    this._outgoingKey, [
    this._trusted = false,
  ]);

  Device device;
  final String _incomingKey;
  final String _outgoingKey;
  bool _trusted;
  bool get trusted => _trusted;

  Map<String, Object> toJson() => {
    ...device.toJson(),
    'addresses': device.addresses,
    'incoming': _incomingKey,
    'outgoing': _outgoingKey,
    'trusted': _trusted,
  };

  static Peer fromJson(Map<String, dynamic> data) {
    final addresses = data['addresses'];
    if (addresses is! List ||
        !addresses.every((item) => item is String) ||
        !_matches(data['incoming'], _secretPattern) ||
        !_matches(data['outgoing'], _secretPattern)) {
      throw const FormatException('Invalid saved device.');
    }
    return Peer(
      Device.fromJson(data, addresses.cast<String>()),
      data['incoming'] as String,
      data['outgoing'] as String,
      data['trusted'] == true,
    );
  }
}

class Approval {
  Approval(this.device, {this.code, this.batch});

  final Device device;
  final String? code;
  final FileBatch? batch;
  final _answer = Completer<bool>();
  Directory? destination;
  ReceiveFolder? receiveTarget;

  void answer(bool accepted) {
    if (!_answer.isCompleted) _answer.complete(accepted);
  }

  Future<bool> get decision =>
      _answer.future.timeout(_approvalTime, onTimeout: () => false);
}

class TransferProgress {
  TransferProgress(this.device, this.batch);

  final Device device;
  final FileBatch batch;
  final _clock = Stopwatch()..start();
  bool _cancelled = false;
  int bytes = 0;
  int _lastBytes = 0;
  int _lastSample = 0;
  double bytesPerSecond = 0;
  String status = 'Waiting for approval…';
  String? savedTo;
  String? publishedTo;
  ReceiveFolder? receiveTarget;
  String? receiveDirectory;
  int renamedItems = 0;
  int skippedItems = 0;
  bool publishFailed = false;
  bool done = false;
  bool successful = false;
  bool retryable = false;
  VoidCallback? _abort;

  bool get cancelled => _cancelled;

  void cancel() {
    if (done || cancelled) return;
    _cancelled = true;
    _abort?.call();
  }

  void checkCancelled() {
    if (cancelled) throw const WireError('Transfer cancelled.');
  }

  bool _advance(int count) {
    bytes += count;
    final now = _clock.elapsedMilliseconds;
    final elapsed = now - _lastSample;
    if (elapsed < 275) return false;
    final sample = (bytes - _lastBytes) * 1000 / elapsed;
    bytesPerSecond = bytesPerSecond == 0
        ? sample
        : bytesPerSecond * .6 + sample * .4;
    _lastBytes = bytes;
    _lastSample = now;
    return true;
  }
}

class WireError implements Exception {
  const WireError(this.message, {this.httpStatus});
  final String message;
  final int? httpStatus;
  @override
  String toString() => message;
}

class _Rejected implements Exception {
  const _Rejected(this.status, this.message);
  final int status;
  final String message;
}

class _Incoming {
  _Incoming(this.id, this.peer, this.progress, this.writer, this.manifest);
  final String id;
  final Peer peer;
  final TransferProgress progress;
  final StagedBatch writer;
  final String manifest;
  int next = 0;
  String? lastDigest;
  bool writing = false;
  Timer? expiry;
}

class QueuedTransfer {
  QueuedTransfer(this.peer, this.batch);

  final Peer peer;
  final FileBatch batch;
  final String id = secret();
}

class _PairChallenge {
  _PairChallenge(this.device, this.returnKey, this.commitment);

  final Device device;
  final String returnKey;
  final String commitment;
  final String id = secret();
  final String nonce = secret();
  final Stopwatch age = Stopwatch()..start();

  bool get expired => age.elapsed > const Duration(seconds: 8);
}

class Wire extends ChangeNotifier {
  Wire({
    required String name,
    required this.platform,
    required this.destination,
    Directory? privateDirectory,
    this.dropAcknowledgement,
    this.deferDelivery = false,
    this.discoveryPort = _defaultDiscoveryPort,
  }) : _name = _deviceName(name),
       _store = privateDirectory == null
           ? null
           : PrivateStore(privateDirectory);

  @visibleForTesting
  final bool Function(int block)? dropAcknowledgement;

  @visibleForTesting
  final int discoveryPort;
  final bool deferDelivery;
  final PrivateStore? _store;

  String _name;
  String get name => _name;

  set name(String value) {
    _name = _deviceName(value);
    _changed();
  }

  final String platform;
  Directory destination;
  ReceiveFolder? receiveTarget;
  final Map<String, Peer> _peers = {};
  final Map<String, ({Device device, DateTime seen})> _nearby = {};
  _Incoming? _incoming;
  final Map<String, ({Peer peer, DateTime until})> _completed = {};
  final Queue<QueuedTransfer> _queue = Queue();
  QueuedTransfer? _retry;
  HttpServer? _server;
  late String _pin;
  RawDatagramSocket? _discovery;
  Timer? _beacons;
  Invite? _invite;
  _PairChallenge? _challenge;
  bool _disposed = false;
  bool available = true;

  Approval? approval;
  TransferProgress? sending;
  TransferProgress? receiving;
  String? outgoingCode;
  String? pairingWith;

  List<Peer> get peers => _peers.values.toList();
  List<Device> get nearby => [
    for (final item in _nearby.values)
      if (!_peers.containsKey(item.device.pin)) item.device,
  ];
  List<QueuedTransfer> get queued => List.unmodifiable(_queue);
  String get keyFingerprint => _pin;

  bool get discoverable => _discovery != null;
  bool get ready => _server != null;
  bool get busy => sending?.done == false || receiving?.done == false;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> start({InternetAddress? bindAddress, int? port}) async {
    final saved = await _store?.read('identity.json');
    final identity = saved == null
        ? await compute((_) => createIdentity(), null)
        : (
            certificate: base64Decode(saved['certificate'] as String),
            privateKey: base64Decode(saved['privateKey'] as String),
          );
    if (saved == null) {
      await _store?.write('identity.json', {
        'certificate': base64Encode(identity.certificate),
        'privateKey': base64Encode(identity.privateKey),
      });
    }
    _pin = fingerprint(identity.certificate);
    final peers = await _store?.read('devices.json');
    if (peers?['peers'] case final List savedPeers) {
      for (final record in savedPeers.whereType<Map<String, dynamic>>()) {
        final peer = Peer.fromJson(record);
        _peers[peer.device.pin] = peer;
      }
    }
    final context = serverContext(identity.certificate, identity.privateKey);
    final address = bindAddress ?? InternetAddress.anyIPv4;
    HttpServer server;
    try {
      server = await HttpServer.bindSecure(
        address,
        port ?? (bindAddress == null ? _listenerPort : 0),
        context,
      );
    } on SocketException {
      if (bindAddress != null || port != null) rethrow;
      server = await HttpServer.bindSecure(address, 0, context);
    }
    if (_disposed) {
      await server.close(force: true);
      return;
    }
    _server = server;
    server.idleTimeout = const Duration(seconds: 30);
    server.listen(
      (request) => unawaited(_handle(request)),
      onError: (Object _) {},
    );
    if (peers?['discoverable'] == true) {
      try {
        await setDiscovery(true);
      } on SocketException {
        // QR pairing stays available when UDP discovery cannot start.
      }
    }
    _changed();
  }

  Future<void> _savePeers() async {
    await _store?.write('devices.json', {
      'peers': _peers.values.map((peer) => peer.toJson()).toList(),
      'discoverable': discoverable,
    });
  }

  Future<void> setTrusted(Peer peer, bool enabled) async {
    if (!identical(_peers[peer.device.pin], peer)) {
      throw const WireError('Pair the device again.');
    }
    final previous = peer._trusted;
    peer._trusted = enabled;
    try {
      await _savePeers();
    } catch (_) {
      peer._trusted = previous;
      rethrow;
    } finally {
      _changed();
    }
  }

  Map<String, Object> get _info => {
    'name': name,
    'os': platform,
    'port': _server!.port,
    'pin': _pin,
  };

  Future<Invite> openInvite() async {
    final server = _server;
    if (server == null) throw const WireError('Nearwire is still starting.');
    final addresses = <String>{};
    if (server.address.isLoopback) {
      addresses.add(server.address.address);
    } else {
      for (final interface in await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      )) {
        addresses.addAll(interface.addresses.map((address) => address.address));
      }
    }
    if (addresses.isEmpty) {
      throw const WireError('Join a local network, then try again.');
    }
    return _invite = Invite(
      Device.fromJson(_info, addresses.take(12).toList()),
      secret(),
    );
  }

  void closeInvite(Invite invite) {
    if (identical(_invite, invite)) _invite = null;
  }

  Future<void> setDiscovery(bool enabled) async {
    if (!enabled) {
      _beacons?.cancel();
      _discovery?.close();
      _discovery = null;
      _challenge = null;
      _nearby.clear();
      await _savePeers();
      _changed();
      return;
    }
    if (!ready || discoverable) return;
    final socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      discoveryPort,
      reuseAddress: true,
    );
    if (_disposed || discoverable) {
      socket.close();
      return;
    }
    _discovery = socket;
    socket.broadcastEnabled = true;
    socket.writeEventsEnabled = false;
    socket.listen(
      (event) {
        if (event != RawSocketEvent.read) return;
        Datagram? packet;
        while ((packet = socket.receive()) != null) {
          _readBeacon(packet!);
        }
      },
      onError: (Object _) {
        if (identical(_discovery, socket)) unawaited(setDiscovery(false));
      },
    );
    _broadcast();
    _beacons = Timer.periodic(const Duration(seconds: 2), (_) => _broadcast());
    await _savePeers();
    _changed();
  }

  void _readBeacon(Datagram packet) {
    if (packet.data.length > 1000) return;
    try {
      final map = _decode(packet.data);
      if (map['nearwire'] != wireVersion || map['pin'] == _pin) return;
      final device = Device.fromJson(map, [packet.address.address]);
      final old = _nearby[device.pin]?.device;
      if (old == null && _nearby.length >= 64) return;
      _nearby[device.pin] = (device: device, seen: DateTime.now());
      if (old?.addresses.single != device.addresses.single ||
          old?.name != device.name ||
          old?.port != device.port) {
        _changed();
      }
    } on FormatException {
      // Other apps can use this UDP port. Ignore unknown packets.
    }
  }

  void _broadcast() {
    if (!available) return;
    final payload = utf8.encode(
      jsonEncode({'nearwire': wireVersion, ..._info}),
    );
    try {
      _discovery?.send(
        payload,
        InternetAddress('255.255.255.255'),
        discoveryPort,
      );
    } on SocketException {
      // A network interface may disappear while the app is open.
    }
    final cutoff = DateTime.now().subtract(const Duration(seconds: 7));
    final count = _nearby.length;
    _nearby.removeWhere((_, item) => item.seen.isBefore(cutoff));
    if (_nearby.length != count) _changed();
  }

  Future<Peer> pair(Device device, {String? inviteKey}) async {
    if (!ready || device.pin == _pin) {
      throw const WireError('Choose another device.');
    }
    if (pairingWith != null) {
      throw const WireError('Pairing is already in progress.');
    }
    final existing = _peers[device.pin];
    if (existing != null) return existing;
    final client = _client(device);
    final inboundKey = secret();
    pairingWith = device.name;
    _changed();
    try {
      if (inviteKey == null) {
        return await _pairDiscovered(client, device, inboundKey);
      }
      final (request, address) = await _connect(client, device, '/pair');
      final response = await _postJson(request, {
        ..._info,
        'v': wireVersion,
        'returnKey': inboundKey,
        'invite': inviteKey,
      });
      return await _registerPeer(device.at(address), inboundKey, response);
    } on SocketException {
      throw const WireError(
        'Could not reach that device. Check the Wi-Fi and firewall.',
      );
    } on HandshakeException {
      throw const WireError(
        'The device identity changed. Get a new invite and try again.',
      );
    } on TimeoutException {
      throw const WireError(
        'Pairing timed out. Keep both apps open and try again.',
      );
    } finally {
      client.close(force: true);
      pairingWith = null;
      outgoingCode = null;
      _changed();
    }
  }

  Future<Peer> _pairDiscovered(
    HttpClient client,
    Device device,
    String inboundKey,
  ) async {
    // Commit to the sender nonce before learning the receiver nonce. The pins
    // bind the comparison code to both TLS identities.
    final nonce = secret();
    final (start, address) = await _connect(client, device, '/pair/start');
    final challenge = await _postJson(start, {
      ..._info,
      'v': wireVersion,
      'returnKey': inboundKey,
      'commitment': fingerprint(utf8.encode(nonce)),
    });
    final id = challenge['id'];
    final remoteNonce = challenge['nonce'];
    if (!_matches(id, _secretPattern) ||
        !_matches(remoteNonce, _secretPattern)) {
      throw const WireError('Invalid pairing challenge.');
    }
    final remote = device.at(address);
    outgoingCode = pairingCode(_pin, remote.pin, nonce, remoteNonce as String);
    _changed();
    final (finish, _) = await _connect(client, remote, '/pair/finish');
    final response = await _postJson(finish, {
      'id': id as String,
      'nonce': nonce,
    });
    return _registerPeer(remote, inboundKey, response);
  }

  Future<Peer> _registerPeer(
    Device device,
    String inboundKey,
    Map<String, dynamic> response,
  ) async {
    final key = response['key'];
    if (!_matches(key, _secretPattern)) {
      throw const WireError('Invalid pairing reply.');
    }
    final peer = _peers[device.pin] = Peer(device, inboundKey, key as String);
    await _savePeers();
    return peer;
  }

  void disconnect(Peer peer) {
    _forget(peer);
    unawaited(_notifyDisconnect(peer));
  }

  void _forget(Peer peer) {
    _peers.remove(peer.device.pin);
    _queue.removeWhere((job) => identical(job.peer, peer));
    unawaited(_savePeers().catchError((Object _) {}));
    if (approval?.device.pin == peer.device.pin) approval?.answer(false);
    if (sending?.device.pin == peer.device.pin) sending?.cancel();
    if (receiving?.device.pin == peer.device.pin) receiving?.cancel();
    _changed();
  }

  Future<void> _notifyDisconnect(Peer peer) async {
    final client = _client(peer.device);
    try {
      final (request, _) = await _connect(client, peer.device, '/disconnect');
      _authorize(request, peer);
      request.contentLength = 0;
      await (await request.close().timeout(_connectTime))
          .drain<void>()
          .timeout(_connectTime);
    } catch (_) {
      // Disconnecting locally also revokes this peer's access when it is offline.
    } finally {
      client.close(force: true);
    }
  }

  Future<void> send(Peer peer, FileBatch batch) async {
    if (!identical(_peers[peer.device.pin], peer)) {
      throw const WireError('Pair the device again.');
    }
    final job = QueuedTransfer(peer, batch);
    if (sending?.done == false || _queue.isNotEmpty) {
      if (_queue.length >= 12) throw const WireError('The send queue is full.');
      _queue.add(job);
      _changed();
      return;
    }
    await _sendJob(job);
  }

  void removeQueued(QueuedTransfer job) {
    _queue.remove(job);
    _changed();
  }

  Future<void> resumeQueue() async {
    if (_queue.isEmpty || sending?.done == false || _disposed) return;
    final job = _queue.removeFirst();
    await _sendJob(job);
  }

  Future<void> retrySending() async {
    final job = _retry;
    if (job == null || sending?.done == false || _disposed) return;
    await _sendJob(job);
  }

  Future<void> _sendJob(QueuedTransfer job) async {
    final peer = job.peer;
    if (!identical(_peers[peer.device.pin], peer)) return;
    final batch = job.batch;
    final state = sending = TransferProgress(peer.device, batch);
    _retry = null;
    HttpClient? client;
    state._abort = () => client?.close(force: true);
    _changed();
    var offered = false;

    Future<Map<String, dynamic>> request(
      String path,
      List<int> body, {
      String? digest,
      bool offer = false,
    }) async {
      for (var attempt = 0; ; attempt++) {
        state.checkCancelled();
        try {
          final endpoint = _nearby[peer.device.pin]?.device ?? peer.device;
          final activeClient = client ??= _client(endpoint);
          final (outgoing, _) = await _connect(activeClient, endpoint, path);
          _authorize(outgoing, peer);
          outgoing.contentLength = body.length;
          outgoing.headers.contentType = digest == null
              ? ContentType.json
              : ContentType.binary;
          if (digest != null) {
            outgoing.headers.set('x-nearwire-checksum', digest);
          }
          if (body.isNotEmpty) {
            await outgoing.addStream(Stream.value(body)).timeout(blockIdle);
          }
          final response = await outgoing.close().timeout(
            offer ? _approvalTime + const Duration(seconds: 8) : blockIdle,
          );
          return await _checkResponse(response);
        } catch (error) {
          if (state.cancelled || attempt >= 4 || !_retryable(error)) rethrow;
          client?.close(force: true);
          client = null;
          state.status = digest == null
              ? 'Reconnecting…'
              : 'Retrying the current block…';
          _changed();
          await Future<void>.delayed(Duration(milliseconds: 350 << attempt));
        }
      }
    }

    try {
      final manifest = utf8.encode(
        jsonEncode({
          'id': job.id,
          'entries': batch.entries.map((entry) => entry.toJson()).toList(),
        }),
      );
      if (manifest.length > maxManifestBytes) {
        throw const WireError('This folder has too many long paths.');
      }
      final offer = await request('/offer', manifest, offer: true);
      offered = true;
      final first = offer['next'];
      final totalBlocks = (batch.bytes + blockSize - 1) ~/ blockSize;
      if (offer['saved'] == true) {
        state.bytes = batch.bytes;
      } else {
        if (first is! int || first < 0 || first > totalBlocks) {
          throw const WireError(
            'Invalid resume position from the other device.',
          );
        }
        var index = first;
        state.bytes = index < totalBlocks ? index * blockSize : batch.bytes;
        state._lastBytes = state.bytes;
        state._clock.reset();
        state.status = index == 0 ? 'Sending…' : 'Resuming…';
        _changed();
        if (index < totalBlocks) {
          await for (final block in readBlocks(batch, index)) {
            state.checkCancelled();
            final digest = blockChecksum(block);
            final reply = await request(
              '/transfer/${job.id}/$index',
              block,
              digest: digest,
            );
            if (reply['next'] != index + 1) {
              throw const WireError(
                'The other device returned an invalid block acknowledgement.',
              );
            }
            index++;
            state._advance(block.length);
            state.status = 'Sending…';
            _changed();
          }
        }
        if (index != totalBlocks) {
          throw const WireError('A source file changed. Select it again.');
        }
        state.status = 'Saving on the other device…';
        _changed();
        final result = await request('/transfer/${job.id}/finish', const []);
        if (result['saved'] != true) {
          throw const WireError('The other device did not confirm the save.');
        }
      }
      state.successful = true;
      state.status = 'Sent';
    } catch (error) {
      state.retryable = !state.cancelled && _retryable(error);
      if (state.retryable) _retry = job;
      state.status = state.retryable
          ? 'Connection interrupted. Retry to resume.'
          : _transferError(error, state);
      if (offered && !state.retryable) unawaited(_notifyCancel(job));
    } finally {
      client?.close(force: true);
      state.done = true;
      state._abort = null;
      _changed();
      if (state.successful) unawaited(Future<void>(resumeQueue));
    }
  }

  Future<void> _notifyCancel(QueuedTransfer job) async {
    final device = _nearby[job.peer.device.pin]?.device ?? job.peer.device;
    final client = _client(device);
    try {
      final (request, _) = await _connect(
        client,
        device,
        '/transfer/${job.id}/cancel',
      );
      _authorize(request, job.peer);
      request.contentLength = 0;
      await (await request.close().timeout(_connectTime))
          .drain<void>()
          .timeout(_connectTime);
    } catch (_) {
      // An unreachable receiver cleans up the partial batch after the resume window.
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      if (request.method != 'POST' || request.uri.hasQuery) {
        throw const _Rejected(404, 'Unknown request.');
      }
      final path = request.uri.path;
      if (path == '/pair' || path == '/pair/start' || path == '/pair/finish') {
        final data = await _readJson(request, 2048);
        final address = request.connectionInfo!.remoteAddress.address;
        final reply = switch (path) {
          '/pair' => await _acceptQr(data, address),
          '/pair/start' => _startChallenge(data, address),
          _ => await _finishChallenge(data, address),
        };
        await _reply(response, reply);
        return;
      }
      final peer = _authenticate(request);
      if (path == '/disconnect') {
        _forget(peer);
        await _reply(response, {'disconnected': true});
      } else if (path == '/offer') {
        await _reply(response, await _acceptOffer(request, peer));
      } else if (request.uri.pathSegments case [
        'transfer',
        final id,
        final action,
      ]) {
        if (!_matches(id, _secretPattern)) {
          throw const _Rejected(404, 'Unknown transfer.');
        }
        if (action == 'finish') {
          await _reply(response, await _finishTransfer(peer, id));
        } else if (action == 'cancel') {
          await _cancelTransfer(peer, id);
          await _reply(response, {'cancelled': true});
        } else {
          final block = int.tryParse(action);
          if (block == null || block < 0) {
            throw const _Rejected(404, 'Unknown transfer block.');
          }
          final next = await _acceptBlock(request, peer, id, block);
          if (dropAcknowledgement?.call(block) == true) {
            final socket = await response.detachSocket(writeHeaders: false);
            socket.destroy();
            return;
          }
          await _reply(response, {'next': next});
        }
      } else {
        throw const _Rejected(404, 'Unknown request.');
      }
    } on _Rejected catch (error) {
      await _reply(response, {'error': error.message}, status: error.status);
    } on FormatException catch (error) {
      await _reply(response, {'error': error.message}, status: 400);
    } on TimeoutException {
      await _reply(response, {'error': 'The request timed out.'}, status: 408);
    } on WireError catch (error) {
      await _reply(response, {'error': error.message}, status: 409);
    } catch (_) {
      await _reply(response, {
        'error': 'Nearwire could not complete the request.',
      }, status: 500);
    }
  }

  Device _pairDevice(Map<String, dynamic> map, String address) {
    if (map['v'] != wireVersion ||
        !_matches(map['returnKey'], _secretPattern)) {
      throw const _Rejected(400, 'Invalid pairing request.');
    }
    final device = Device.fromJson(map, [address]);
    if (device.pin == _pin) {
      throw const _Rejected(400, 'Choose another device.');
    }
    return device;
  }

  Future<Map<String, Object>> _acceptQr(
    Map<String, dynamic> map,
    String address,
  ) async {
    _ensurePairAvailable();
    final invite = _invite;
    final offeredKey = map['invite'];
    if (invite == null ||
        offeredKey is! String ||
        !sameSecret(invite.key, offeredKey)) {
      throw const _Rejected(
        403,
        'The invite expired. Open a new QR code and try again.',
      );
    }
    final device = _pairDevice(map, address);
    final keys = await _approvePeer(
      Approval(device),
      map['returnKey'] as String,
    );
    if (identical(_invite, invite)) _invite = null;
    return keys;
  }

  void _ensurePairAvailable() {
    if (!available) {
      throw const _Rejected(403, 'Open Nearwire on the other device.');
    }

    if (approval != null || pairingWith != null) {
      throw const _Rejected(409, 'The device is busy.');
    }
  }

  Map<String, Object> _startChallenge(
    Map<String, dynamic> map,
    String address,
  ) {
    _ensurePairAvailable();
    if (!discoverable) {
      throw const _Rejected(403, 'The other device turned off discovery.');
    }
    if (_challenge?.expired == false) {
      throw const _Rejected(409, 'The device is busy.');
    }
    final device = _pairDevice(map, address);
    final commitment = map['commitment'];
    if (!_matches(commitment, _pinPattern)) {
      throw const _Rejected(400, 'Invalid pairing challenge.');
    }
    final challenge = _challenge = _PairChallenge(
      device,
      map['returnKey'] as String,
      commitment as String,
    );
    return {'id': challenge.id, 'nonce': challenge.nonce};
  }

  Future<Map<String, Object>> _finishChallenge(
    Map<String, dynamic> map,
    String address,
  ) async {
    _ensurePairAvailable();
    final challenge = _challenge;
    final id = map['id'];
    if (!discoverable ||
        challenge == null ||
        challenge.expired ||
        id is! String ||
        !sameSecret(challenge.id, id) ||
        challenge.device.addresses.single != address) {
      throw const _Rejected(403, 'Pairing expired. Select the device again.');
    }
    _challenge = null;
    final nonce = map['nonce'];
    if (!_matches(nonce, _secretPattern) ||
        !sameSecret(
          challenge.commitment,
          fingerprint(utf8.encode(nonce as String)),
        )) {
      throw const _Rejected(400, 'The pairing challenge changed.');
    }
    final code = pairingCode(
      challenge.device.pin,
      _pin,
      nonce,
      challenge.nonce,
    );
    return _approvePeer(
      Approval(challenge.device, code: code),
      challenge.returnKey,
    );
  }

  Future<Map<String, Object>> _approvePeer(
    Approval prompt,
    String returnKey,
  ) async {
    await _approve(prompt);
    final localKey = secret();
    _peers[prompt.device.pin] = Peer(prompt.device, localKey, returnKey);
    await _savePeers();
    _changed();
    return {'key': localKey};
  }

  Future<void> _approve(Approval prompt) async {
    if (approval != null) throw const _Rejected(409, 'The device is busy.');
    approval = prompt;
    _changed();
    try {
      if (!await prompt.decision) {
        throw const _Rejected(
          403,
          'The other device declined or approval expired.',
        );
      }
    } finally {
      approval = null;
      _changed();
    }
  }

  Peer _authenticate(HttpRequest request) {
    final peer = _peers[request.headers.value('x-nearwire-peer')];
    final authorization = request.headers.value(
      HttpHeaders.authorizationHeader,
    );
    if (peer == null ||
        authorization == null ||
        !sameSecret('Bearer ${peer._incomingKey}', authorization)) {
      throw const _Rejected(401, 'This device needs to pair again.');
    }
    final connection = request.connectionInfo;
    final port = int.tryParse(
      request.headers.value('x-nearwire-listener') ?? '',
    );
    if (connection != null && port != null && port > 0 && port <= 65535) {
      final address = connection.remoteAddress.address;
      final device = peer.device;
      if (device.port != port || device.addresses.first != address) {
        peer.device = Device(
          device.name,
          device.platform,
          [address],
          port,
          device.pin,
        );
        unawaited(_savePeers().catchError((Object _) {}));
        _changed();
      }
    }
    return peer;
  }

  void _authorize(HttpClientRequest request, Peer peer) {
    request.headers.set('x-nearwire-peer', _pin);
    request.headers.set('x-nearwire-listener', _server!.port);
    request.headers.set(
      HttpHeaders.authorizationHeader,
      'Bearer ${peer._outgoingKey}',
    );
  }

  Future<Map<String, Object>> _acceptOffer(
    HttpRequest request,
    Peer peer,
  ) async {
    final parsed = await _readJson(request, maxManifestBytes);
    final id = parsed['id'];
    final entries = parsed['entries'];
    if (id is! String ||
        !_matches(id, _secretPattern) ||
        entries is! List ||
        entries.isEmpty ||
        entries.length > maxEntries) {
      throw const FormatException('Invalid transfer manifest.');
    }
    _completed.removeWhere(
      (_, receipt) => receipt.until.isBefore(DateTime.now()),
    );
    if (identical(_completed[id]?.peer, peer)) return {'saved': true};
    final manifest = fingerprint(utf8.encode(jsonEncode(entries)));
    final previous = _incoming;
    if (previous != null) {
      if (previous.id != id ||
          !identical(previous.peer, peer) ||
          previous.manifest != manifest) {
        throw const _Rejected(
          409,
          'The other device is already receiving a transfer.',
        );
      }
      if (previous.writing) {
        throw const _Rejected(425, 'The last block is being saved.');
      }
      _renew(previous);
      return {'next': previous.next};
    }

    if (!available) {
      throw const _Rejected(403, 'Open Nearwire on the other device.');
    }
    final batch = FileBatch(entries.map(FileEntry.fromJson));
    final prompt = Approval(peer.device, batch: batch);
    if (!peer.trusted) await _approve(prompt);
    if (!identical(_peers[peer.device.pin], peer)) {
      throw const _Rejected(401, 'This device needs to pair again.');
    }
    if (_incoming != null) {
      throw const _Rejected(
        409,
        'The other device is already receiving a transfer.',
      );
    }
    final folder = prompt.destination ?? destination;
    final state = receiving = TransferProgress(peer.device, batch)
      ..receiveTarget = prompt.receiveTarget ?? receiveTarget
      ..receiveDirectory = folder.path
      ..status = 'Receiving…';
    final incoming = _incoming = _Incoming(
      id,
      peer,
      state,
      StagedBatch(folder, batch),
      manifest,
    );
    state._abort = () => unawaited(_discard(incoming, 'Transfer cancelled.'));
    _renew(incoming);
    _changed();
    return {'next': 0};
  }

  _Incoming _active(Peer peer, String id) {
    final incoming = _incoming;
    if (incoming == null ||
        incoming.id != id ||
        !identical(incoming.peer, peer) ||
        incoming.progress.cancelled) {
      throw const _Rejected(
        410,
        'This transfer expired. Send the selection again.',
      );
    }
    if (incoming.writing) {
      throw const _Rejected(425, 'The last block is being saved.');
    }
    return incoming;
  }

  void _renew(_Incoming incoming) {
    incoming.expiry?.cancel();
    incoming.expiry = Timer(_resumeWindow, () {
      if (incoming.writing) {
        _renew(incoming);
      } else {
        unawaited(
          _discard(incoming, 'Transfer expired before it could resume.'),
        );
      }
    });
  }

  Future<int> _acceptBlock(
    HttpRequest request,
    Peer peer,
    String id,
    int index,
  ) async {
    final incoming = _active(peer, id);
    final state = incoming.progress;
    final length = blockLength(state.batch.bytes, index);
    final digest = request.headers.value('x-nearwire-checksum');
    if (length == 0 ||
        request.contentLength != length ||
        !_matches(digest, _checksumPattern) ||
        index > incoming.next ||
        index < incoming.next - 1) {
      throw const _Rejected(400, 'Invalid transfer block.');
    }
    incoming.writing = true;
    _renew(incoming);
    try {
      final bytes = await _readBytes(request, length, timeout: blockIdle);
      state.checkCancelled();
      if (bytes.length != length ||
          !sameSecret(blockChecksum(bytes), digest!)) {
        throw const _Rejected(
          422,
          'The block did not pass verification. Retry it.',
        );
      }
      state.checkCancelled();
      if (index < incoming.next) {
        if (!sameSecret(incoming.lastDigest!, digest)) {
          throw const _Rejected(400, 'A confirmed block changed.');
        }
        return incoming.next;
      }

      try {
        await incoming.writer.append(bytes);
      } on FileSystemException {
        incoming.writing = false;
        await _discard(
          incoming,
          'Could not save the transfer. Check available storage.',
        );
        throw const _Rejected(
          507,
          'The receiving device could not save the block. Check its storage.',
        );
      }
      state.checkCancelled();
      incoming.lastDigest = digest;
      incoming.next++;
      state._advance(length);
      _changed();
      return incoming.next;
    } finally {
      incoming.writing = false;
      if (state.cancelled) await _discard(incoming, 'Transfer cancelled.');
    }
  }

  Future<Map<String, Object>> _finishTransfer(Peer peer, String id) async {
    if (identical(_completed[id]?.peer, peer)) return {'saved': true};
    final incoming = _active(peer, id);
    final state = incoming.progress;
    if (state.bytes != state.batch.bytes) {
      throw const _Rejected(400, 'The transfer is missing one or more blocks.');
    }
    incoming.writing = true;
    try {
      state.savedTo = await incoming.writer.finish(
        deferDelivery: deferDelivery,
      );
      state.successful = true;
      state.done = true;
      state.status = 'Received';
      state._abort = null;
      incoming.expiry?.cancel();
      _incoming = null;
      _completed[id] = (peer: peer, until: DateTime.now().add(_resumeWindow));
      _changed();
      return {'saved': true};
    } on FileSystemException {
      incoming.writing = false;
      await _discard(
        incoming,
        'Could not save the transfer. Check available storage.',
      );
      throw const _Rejected(
        507,
        'The receiving device could not finish saving the files.',
      );
    } finally {
      incoming.writing = false;
    }
  }

  Future<void> _cancelTransfer(Peer peer, String id) async {
    final incoming = _incoming;
    if (incoming != null &&
        incoming.id == id &&
        identical(incoming.peer, peer)) {
      incoming.progress.cancel();
    }
  }

  Future<void> _discard(_Incoming incoming, String status) async {
    if (incoming.writing || !identical(_incoming, incoming)) return;
    _incoming = null;
    incoming.expiry?.cancel();
    final state = incoming.progress;
    try {
      await incoming.writer.discard();
      state.status = status;
    } on FileSystemException {
      state.status = '$status A partial folder could not be cleaned up.';
    } finally {
      state.done = true;
      state._abort = null;
      _changed();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    approval?.answer(false);
    sending?.cancel();
    receiving?.cancel();
    _incoming?.expiry?.cancel();
    _beacons?.cancel();
    _discovery?.close();
    unawaited(_server?.close(force: true));
    super.dispose();
  }
}

bool _retryable(Object error) => switch (error) {
  SocketException() || HttpException() || TimeoutException() => true,
  WireError(:final httpStatus) => const {
    408,
    422,
    425,
    429,
    500,
    502,
    503,
    504,
  }.contains(httpStatus),
  _ => false,
};

String _transferError(Object error, TransferProgress progress) {
  if (progress.cancelled) return 'Transfer cancelled.';
  return switch (error) {
    WireError(:final message) => message,
    TimeoutException() =>
      'The connection timed out. Check both devices and try again.',
    FileSystemException() =>
      'A file could not be read or saved. Check storage and try again.',
    SocketException() || HttpException() =>
      'The connection dropped. Check both devices and try again.',
    _ => 'Transfer failed. Check the selected files and connections.',
  };
}

HttpClient _client(Device device) =>
    HttpClient(
        context: SecurityContext(withTrustedRoots: false)
          ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_2,
      )
      ..connectionTimeout = _connectTime
      ..findProxy = ((_) => 'DIRECT')
      ..badCertificateCallback = (certificate, _, _) =>
          sameSecret(fingerprint(certificate.der), device.pin);

Future<(HttpClientRequest, String)> _connect(
  HttpClient client,
  Device device,
  String path,
) async {
  Object? last;
  for (final address in device.addresses) {
    try {
      final request = await client
          .postUrl(
            Uri(scheme: 'https', host: address, port: device.port, path: path),
          )
          .timeout(_connectTime);
      request.followRedirects = false;
      return (request, address);
    } catch (error) {
      last = error;
    }
  }
  throw last ?? const WireError('The device has no network address.');
}

Map<String, dynamic> _decode(List<int> bytes) {
  final value = jsonDecode(utf8.decode(bytes));
  if (value is! Map<String, dynamic>) {
    throw const FormatException('Invalid message.');
  }
  return value;
}

Future<Map<String, dynamic>> _readJson(
  Stream<List<int>> input,
  int limit,
) async {
  return _decode(await _readBytes(input, limit));
}

Future<Uint8List> _readBytes(
  Stream<List<int>> input,
  int limit, {
  Duration timeout = _idle,
}) async {
  final buffer = BytesBuilder(copy: false);
  await for (final chunk in input.timeout(timeout)) {
    if (buffer.length + chunk.length > limit) {
      throw const FormatException('The request is too large.');
    }
    buffer.add(chunk);
  }
  return buffer.takeBytes();
}

Future<Map<String, dynamic>> _postJson(
  HttpClientRequest request,
  Map<String, Object> data,
) => _postBytes(request, utf8.encode(jsonEncode(data)));

Future<Map<String, dynamic>> _postBytes(
  HttpClientRequest request,
  List<int> bytes,
) async {
  request.headers.contentType = ContentType.json;
  request.contentLength = bytes.length;
  request.add(bytes);
  final response = await request.close().timeout(
    _approvalTime + const Duration(seconds: 5),
  );
  return _checkResponse(response);
}

Future<Map<String, dynamic>> _checkResponse(HttpClientResponse response) async {
  Map<String, dynamic> body;
  try {
    body = await _readJson(response, 4096);
  } on FormatException {
    throw WireError(
      'The device returned an incomplete reply.',
      httpStatus: response.statusCode == 200 ? 502 : response.statusCode,
    );
  }
  if (response.statusCode != 200) {
    throw WireError(
      body['error']?.toString() ?? 'The device declined.',
      httpStatus: response.statusCode,
    );
  }
  return body;
}

Future<void> _reply(
  HttpResponse response,
  Map<String, Object> body, {
  int status = 200,
}) async {
  try {
    response.statusCode = status;
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(body));
    await response.close();
  } catch (_) {
    // The peer may have left while an approval was open.
  }
}
