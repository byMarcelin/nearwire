import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'identity.dart';
import 'transfer_files.dart';

const _discoveryPort = 45837;
const _wireVersion = 1;
const _idle = Duration(seconds: 15);
const _approvalTime = Duration(seconds: 45);
const _connectTime = Duration(seconds: 3);
const _bufferSize = 512 * 1024;
const _secretPattern = r'^[A-Za-z0-9_-]{32}$';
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
      '${base64UrlEncode(utf8.encode(jsonEncode({'v': _wireVersion, ...device.toJson(), 'ip': device.addresses, 'key': key})))}';

  static Invite parse(String raw) {
    final text = raw.trim();
    if (!text.startsWith('nearwire:') || text.length > 2048) {
      throw const FormatException('Scan or paste a Nearwire invite.');
    }
    final data = _decode(base64Url.decode(text.substring(9)));
    final addresses = data['ip'];
    if (data['v'] != _wireVersion ||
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
  const Peer(this.device, this._incomingKey, this._outgoingKey);

  final Device device;
  final String _incomingKey;
  final String _outgoingKey;
}

class Approval {
  Approval(this.device, {this.code, this.batch});

  final Device device;
  final String? code;
  final FileBatch? batch;
  final _answer = Completer<bool>();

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
  bool done = false;
  bool successful = false;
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
  const WireError(this.message);
  final String message;
  @override
  String toString() => message;
}

class _Rejected implements Exception {
  const _Rejected(this.status, this.message);
  final int status;
  final String message;
}

class _Ticket {
  _Ticket(this.peer, this.batch);
  final Peer peer;
  final FileBatch batch;
  Timer? expiry;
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
  Wire({required this.name, required this.platform, required this.destination});

  final String name;
  final String platform;
  Directory destination;
  final Map<String, Peer> _peers = {};
  final Map<String, ({Device device, DateTime seen})> _nearby = {};
  final Map<String, _Ticket> _tickets = {};
  HttpServer? _server;
  late String _pin;
  RawDatagramSocket? _discovery;
  Timer? _beacons;
  Invite? _invite;
  _PairChallenge? _challenge;
  bool _disposed = false;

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
  bool get discoverable => _discovery != null;
  bool get ready => _server != null;
  bool get busy => sending?.done == false || receiving?.done == false;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> start({InternetAddress? bindAddress}) async {
    final identity = await compute((_) => createIdentity(), null);
    _pin = fingerprint(identity.certificate);
    final server = await HttpServer.bindSecure(
      bindAddress ?? InternetAddress.anyIPv4,
      0,
      serverContext(identity.certificate, identity.privateKey),
    );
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
    _changed();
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
      _changed();
      return;
    }
    if (!ready || discoverable) return;
    final socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      _discoveryPort,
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
    _changed();
  }

  void _readBeacon(Datagram packet) {
    if (packet.data.length > 1000) return;
    try {
      final map = _decode(packet.data);
      if (map['nearwire'] != _wireVersion || map['pin'] == _pin) return;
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
    final payload = utf8.encode(
      jsonEncode({'nearwire': _wireVersion, ..._info}),
    );
    try {
      _discovery?.send(
        payload,
        InternetAddress('255.255.255.255'),
        _discoveryPort,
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
        'v': _wireVersion,
        'returnKey': inboundKey,
        'invite': inviteKey,
      });
      return _registerPeer(device.at(address), inboundKey, response);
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
      'v': _wireVersion,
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

  Peer _registerPeer(
    Device device,
    String inboundKey,
    Map<String, dynamic> response,
  ) {
    final key = response['key'];
    if (!_matches(key, _secretPattern)) {
      throw const WireError('Invalid pairing reply.');
    }
    return _peers[device.pin] = Peer(device, inboundKey, key as String);
  }

  void disconnect(Peer peer) {
    _forget(peer);
    unawaited(_notifyDisconnect(peer));
  }

  void _forget(Peer peer) {
    _peers.remove(peer.device.pin);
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
    if (sending?.done == false) {
      throw const WireError('A transfer is already sending.');
    }
    if (!identical(_peers[peer.device.pin], peer)) {
      throw const WireError('Pair the device again.');
    }
    final state = sending = TransferProgress(peer.device, batch);
    final client = _client(peer.device);
    state._abort = () => client.close(force: true);
    Timer? watchdog;
    var stalled = false;
    _changed();
    try {
      final (offer, _) = await _connect(client, peer.device, '/offer');
      _authorize(offer, peer);
      final manifest = utf8.encode(
        jsonEncode({'entries': batch.entries.map((e) => e.toJson()).toList()}),
      );
      if (manifest.length > maxManifestBytes) {
        throw const WireError('This folder has too many long paths.');
      }
      final approved = await _postBytes(offer, manifest);
      state.checkCancelled();
      final ticket = approved['ticket'];
      if (!_matches(ticket, _secretPattern)) {
        throw const WireError('Invalid transfer reply.');
      }
      final (upload, _) = await _connect(
        client,
        peer.device,
        '/upload/$ticket',
      );
      _authorize(upload, peer);
      upload.contentLength = batch.bytes;
      upload.headers.contentType = ContentType.binary;
      state._clock.reset();
      state.status = 'Sending…';
      _changed();

      watchdog = Timer.periodic(const Duration(seconds: 1), (_) {
        if (state._clock.elapsedMilliseconds - state._lastSample >=
            _idle.inMilliseconds) {
          stalled = true;
          client.close(force: true);
        }
      });
      await upload.addStream(_uploadBytes(state));
      watchdog.cancel();

      state.checkCancelled();
      state.status = 'Waiting for the other device to save…';
      _changed();
      final response = await upload.close().timeout(_idle);
      await _checkResponse(response);
      state.successful = true;
      state.status = 'Sent';
    } catch (error) {
      state.status = _transferError(
        stalled ? TimeoutException('Upload stalled') : error,
        state,
      );
    } finally {
      watchdog?.cancel();
      client.close(force: true);
      state.done = true;
      state._abort = null;
      _changed();
    }
  }

  Stream<List<int>> _uploadBytes(TransferProgress state) async* {
    for (final entry in state.batch.entries) {
      state.checkCancelled();
      if (entry.directory) continue;
      var remaining = entry.size;
      await for (final bytes in entry.read!().timeout(_idle)) {
        state.checkCancelled();
        remaining -= bytes.length;
        if (remaining < 0) {
          throw const WireError(
            'A file grew during the transfer. Select it again.',
          );
        }
        if (state._advance(bytes.length)) _changed();
        yield bytes;
      }
      if (remaining != 0) {
        throw const WireError(
          'A file changed during the transfer. Select it again.',
        );
      }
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
      } else if (path.startsWith('/upload/')) {
        await _receive(request, peer, path.substring(8));
        await _reply(response, {'saved': true});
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
    if (map['v'] != _wireVersion ||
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
    return peer;
  }

  void _authorize(HttpClientRequest request, Peer peer) {
    request.headers.set('x-nearwire-peer', _pin);
    request.headers.set(
      HttpHeaders.authorizationHeader,
      'Bearer ${peer._outgoingKey}',
    );
  }

  Future<Map<String, Object>> _acceptOffer(
    HttpRequest request,
    Peer peer,
  ) async {
    if (receiving?.done == false || _tickets.isNotEmpty) {
      throw const _Rejected(409, 'The device is already receiving a transfer.');
    }
    final parsed = await _readJson(request, maxManifestBytes);
    final entries = parsed['entries'];
    if (entries is! List || entries.isEmpty || entries.length > maxEntries) {
      throw const FormatException('Invalid transfer manifest.');
    }
    final batch = FileBatch(entries.map(FileEntry.fromJson));
    if (receiving?.done == false || _tickets.isNotEmpty) {
      throw const _Rejected(409, 'The device is already receiving a transfer.');
    }
    await _approve(Approval(peer.device, batch: batch));
    final id = secret();
    final ticket = _tickets[id] = _Ticket(peer, batch);
    ticket.expiry = Timer(
      const Duration(seconds: 15),
      () => _tickets.remove(id),
    );
    return {'ticket': id};
  }

  Future<void> _receive(HttpRequest request, Peer peer, String id) async {
    final ticket = _tickets[id];
    if (ticket == null || !identical(ticket.peer, peer)) {
      throw const _Rejected(403, 'This transfer approval expired.');
    }
    if (request.contentLength != ticket.batch.bytes) {
      throw const _Rejected(400, 'The transfer size changed.');
    }
    _tickets.remove(id);
    ticket.expiry?.cancel();
    final state = receiving = TransferProgress(peer.device, ticket.batch)
      ..status = 'Receiving…';
    _changed();
    final target = destination;
    Directory? staging;
    final input = StreamIterator(request.timeout(_idle));
    state._abort = () => unawaited(input.cancel());
    final buffer = Uint8List(_bufferSize);
    List<int> chunk = const [];
    var offset = 0;
    try {
      await target.create(recursive: true);
      staging = await target.createTemp('.nearwire-part-');
      for (final entry in ticket.batch.entries) {
        state.checkCancelled();
        final path = p.joinAll([staging.path, ...pathSegments(entry.path)]);
        if (entry.directory) {
          await Directory(path).create(recursive: true);
          continue;
        }
        final file = File(path);
        await file.parent.create(recursive: true);
        final output = await file.open(mode: FileMode.write);
        try {
          var remaining = entry.size;
          var buffered = 0;
          while (remaining > 0) {
            state.checkCancelled();
            if (offset == chunk.length) {
              final more = await input.moveNext();
              state.checkCancelled();
              if (!more) {
                throw const WireError(
                  'The connection closed before all bytes arrived.',
                );
              }
              chunk = input.current;
              offset = 0;
            }
            final available = chunk.length - offset < buffer.length - buffered
                ? chunk.length - offset
                : buffer.length - buffered;
            final count = remaining < available ? remaining : available;
            if (count == 0) continue;
            buffer.setRange(buffered, buffered + count, chunk, offset);
            buffered += count;
            offset += count;
            remaining -= count;
            if (buffered == buffer.length || remaining == 0) {
              await output.writeFrom(buffer, 0, buffered);
              buffered = 0;
            }
            if (state._advance(count)) _changed();
          }
        } finally {
          await output.close();
        }
      }
      state.checkCancelled();
      if (offset != chunk.length || await input.moveNext()) {
        throw const WireError('The sender sent more bytes than expected.');
      }
      state.checkCancelled();
      final timestamp = DateTime.now()
          .toLocal()
          .toIso8601String()
          .substring(0, 19)
          .replaceAll(':', '-');
      final finalPath = p.join(
        target.path,
        'Nearwire ${timestamp.replaceFirst('T', ' ')} ${secret().substring(0, 6)}',
      );
      state.savedTo = (await staging.rename(finalPath)).path;
      staging = null;
      state.status = 'Received';
      state.successful = true;
    } catch (error) {
      final message = _transferError(error, state);
      state.status = message;
      throw WireError(message);
    } finally {
      try {
        await input.cancel().timeout(const Duration(seconds: 1));
      } catch (_) {
        // The request stream may already be closed.
      }
      if (staging != null) {
        try {
          await staging.delete(recursive: true);
        } on FileSystemException {
          state.status =
              '${state.status} A partial folder could not be cleaned up.';
        }
      }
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
    for (final ticket in _tickets.values) {
      ticket.expiry?.cancel();
    }
    _beacons?.cancel();
    _discovery?.close();
    unawaited(_server?.close(force: true));
    super.dispose();
  }
}

String _transferError(Object error, TransferProgress progress) {
  if (progress.cancelled) return 'Transfer cancelled.';
  return switch (error) {
    WireError(:final message) => message,
    TimeoutException() =>
      'No data moved for 15 seconds. Check both devices and try again.',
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
  final buffer = BytesBuilder(copy: false);
  await for (final chunk in input.timeout(_idle)) {
    if (buffer.length + chunk.length > limit) {
      throw const FormatException('The request is too large.');
    }
    buffer.add(chunk);
  }
  return _decode(buffer.takeBytes());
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
  final body = await _readJson(response, 4096);
  if (response.statusCode != 200) {
    throw WireError(body['error']?.toString() ?? 'The device declined.');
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
