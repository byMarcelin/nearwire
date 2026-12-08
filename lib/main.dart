import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'platform_files.dart';
import 'transfer_files.dart';
import 'wire.dart';

const _background = Color(0xff101614);
const _panel = Color(0xff19211d);
const _line = Color(0xff35423a);
const _ink = Color(0xffedf4ee);
const _muted = Color(0xffaabbaf);
const _accent = Color(0xffc9fa79);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const NearwireApp());
}

class NearwireApp extends StatelessWidget {
  const NearwireApp({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(
      seedColor: _accent,
      brightness: Brightness.dark,
      primary: _accent,
      onPrimary: _background,
      surface: _panel,
      onSurface: _ink,
      outline: _line,
    );
    return MaterialApp(
      title: 'Nearwire',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: scheme,
        scaffoldBackgroundColor: _background,
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, 46),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, 46),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
        progressIndicatorTheme: const ProgressIndicatorThemeData(
          color: _accent,
          linearTrackColor: _line,
        ),
        snackBarTheme: const SnackBarThemeData(
          backgroundColor: _ink,
          contentTextStyle: TextStyle(color: _background),
        ),
      ),
      home: const _Home(),
    );
  }
}

class _Home extends StatefulWidget {
  const _Home();

  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  Wire? _wire;
  Invite? _invite;
  Peer? _peer;
  FileBatch? _batch;
  String? _startupError;
  bool _picking = false;
  bool _dragging = false;
  bool _awake = false;
  bool _saving = false;
  bool _discoveryChanging = false;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  Future<void> _start() async {
    setState(() => _startupError = null);
    try {
      final name = await platformName();
      final destination = await receiveDirectory();
      if (!mounted) return;
      final wire = Wire(
        name: name,
        platform: platformLabel,
        destination: destination,
      );
      _wire = wire;
      wire.addListener(_refresh);
      await wire.start();
    } catch (error) {
      _wire?.dispose();
      _wire = null;
      if (mounted) setState(() => _startupError = _errorText(error));
    }
  }

  void _refresh() {
    if (!mounted) return;
    final wire = _wire!;
    if (_awake != wire.busy) {
      _awake = wire.busy;
      unawaited(keepAwake(_awake).catchError((Object _) {}));
    }
    if (!wire.peers.contains(_peer)) _peer = wire.peers.firstOrNull;
    setState(() {});
  }

  @override
  void dispose() {
    _wire?.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() operation) async {
    try {
      await operation();
    } catch (error) {
      if (mounted) _message(_errorText(error));
    }
  }

  void _message(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _pair(Device device, {String? key}) => _run(() async {
    final peer = await _wire!.pair(device, inviteKey: key);
    if (mounted) setState(() => _peer = peer);
  });

  Future<void> _toggleQr() => _run(() async {
    final wire = _wire!;
    final current = _invite;
    if (current != null) {
      wire.closeInvite(current);
      setState(() => _invite = null);
    } else {
      final invite = await wire.openInvite();
      if (mounted) setState(() => _invite = invite);
    }
  });

  void _answer(Approval prompt, bool accept) {
    prompt.answer(accept);
    if (accept &&
        prompt.batch == null &&
        prompt.code == null &&
        _invite != null) {
      setState(() => _invite = null);
    }
  }

  Future<void> _toggleDiscovery(bool enabled) => _run(() async {
    setState(() => _discoveryChanging = true);
    try {
      await _wire!.setDiscovery(enabled);
    } finally {
      if (mounted) setState(() => _discoveryChanging = false);
    }
  });

  Future<void> _scan() async {
    final raw = await Navigator.of(context)
        .push<String>(MaterialPageRoute(builder: (_) => const _ScanPage()));
    if (raw != null && mounted) await _pairInvite(raw);
  }

  Future<void> _paste() async {
    final raw = await showDialog<String>(
      context: context,
      builder: (_) => const _PasteDialog(),
    );
    if (raw != null && mounted) await _pairInvite(raw);
  }

  Future<void> _pairInvite(String raw) => _run(() async {
    final invite = Invite.parse(raw);
    await _pair(invite.device, key: invite.key);
  });

  Future<void> _pick(Future<List<FileEntry>> Function() select) =>
      _run(() async {
        if (_picking || _wire?.sending?.done == false) return;
        setState(() => _picking = true);
        try {
          final entries = await select();
          if (!mounted || entries.isEmpty) return;
          final batch = FileBatch(entries);
          setState(() => _batch = batch);
        } finally {
          if (mounted) setState(() => _picking = false);
        }
      });

  Future<void> _send() => _run(() async {
    final peer = _peer;
    final batch = _batch;
    if (peer == null || batch == null) return;
    await _wire!.send(peer, batch);
    if (mounted &&
        _wire?.sending?.successful == true &&
        identical(batch, _batch)) {
      setState(() => _batch = null);
    }
  });

  Future<void> _showReceived(String path) => _run(() async {
    setState(() => _saving = true);
    try {
      final saved = await showReceived(path);
      if (saved && mounted && Platform.isAndroid) {
        _message('Saved to the selected folder.');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  });

  @override
  Widget build(BuildContext context) {
    final wire = _wire;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1040),
            child: LayoutBuilder(
              builder: (context, layout) {
                final wide = layout.maxWidth >= 720;
                return ListView(
                  padding: EdgeInsets.fromLTRB(
                    wide ? 42 : 20,
                    22,
                    wide ? 42 : 20,
                    32,
                  ),
                  children: [
                    const _Brand(),
                    SizedBox(height: wide ? 26 : 20),
                    Text(
                      'Send across your Wi-Fi',
                      style: TextStyle(
                        fontSize: wide ? 38 : 30,
                        height: 1.12,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -1.2,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Pair two devices to move files and whole folders.',
                      style: _secondary,
                    ),
                    const SizedBox(height: 20),
                    if (_startupError != null)
                      _Panel(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Couldn’t start Nearwire. $_startupError'),
                            const SizedBox(height: 12),
                            FilledButton(
                              onPressed: _start,
                              child: const Text('Try again'),
                            ),
                          ],
                        ),
                      )
                    else if (wire == null || !wire.ready)
                      const LinearProgressIndicator()
                    else ...[
                      if (wire.approval case final prompt?) ...[
                        _approval(prompt),
                        const SizedBox(height: 12),
                      ],
                      if (wire.pairingWith case final name?) ...[
                        _pairing(name, wire.outgoingCode),
                        const SizedBox(height: 12),
                      ],
                      if (wire.receiving case final transfer?) ...[
                        _transfer(transfer, true),
                        const SizedBox(height: 12),
                      ],
                      if (wire.sending case final transfer?) ...[
                        _transfer(transfer, false),
                        const SizedBox(height: 12),
                      ],
                      if (wide)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: _localDevice(wire)),
                            const SizedBox(width: 14),
                            Expanded(child: _otherDevices(wire)),
                          ],
                        )
                      else ...[
                        _localDevice(wire),
                        const SizedBox(height: 12),
                        _otherDevices(wire),
                      ],
                      const SizedBox(height: 12),
                      _sendPanel(wire),
                      const SizedBox(height: 12),
                      _saveLocation(wire),
                    ],
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _localDevice(Wire wire) => _Panel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SectionTitle(Icons.devices_rounded, 'This device'),
        const SizedBox(height: 14),
        Row(
          children: [
            _TileIcon(
              isDesktop ? Icons.desktop_windows_outlined : Icons.smartphone,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    wire.name,
                    style: _emphasis,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(wire.platform, style: _secondary),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonalIcon(
              onPressed: _toggleQr,
              icon: const Icon(Icons.qr_code_2_rounded),
              label: Text(_invite == null ? 'Show QR' : 'Hide QR'),
            ),
            if (Platform.isAndroid)
              OutlinedButton.icon(
                onPressed: wire.pairingWith == null ? _scan : null,
                icon: const Icon(Icons.qr_code_scanner_rounded),
                label: const Text('Scan QR'),
              ),
          ],
        ),
        if (_invite case final invite?) ...[
          const SizedBox(height: 16),
          Center(
            child: Semantics(
              label: 'Nearwire pairing QR code',
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: QrImageView(
                  data: invite.encode(),
                  size: 224,
                  backgroundColor: Colors.white,
                  padding: const EdgeInsets.all(13),
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          const Text(
            'Open Nearwire on the other device and scan this code.',
            style: _secondary,
          ),
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: invite.encode()));
              if (mounted) {
                _message('Invite copied. It works while the QR is open.');
              }
            },
            icon: const Icon(Icons.copy_rounded, size: 17),
            label: const Text('Copy invite'),
          ),
        ],
      ],
    ),
  );

  Widget _otherDevices(Wire wire) => _Panel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: _SectionTitle(Icons.radar_rounded, 'Nearby devices'),
            ),
            Switch(
              value: wire.discoverable,
              onChanged: _discoveryChanging ? null : _toggleDiscovery,
            ),
          ],
        ),
        if (wire.peers.isEmpty && wire.nearby.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 3, 0, 5),
            child: Text(
              wire.discoverable ? 'Looking for devices on this network…' : 'Turn on discovery on both devices, or pair with a QR code.',
              style: _secondary,
            ),
          ),
        for (final peer in wire.peers)
          _deviceTile(
            peer.device,
            detail: identical(_peer, peer) ? 'Paired · selected' : 'Paired',
            action: () => setState(() => _peer = peer),
            trailing: IconButton(
              tooltip: 'Disconnect ${peer.device.name}',
              onPressed: () => wire.disconnect(peer),
              icon: const Icon(Icons.link_off_rounded, size: 20),
            ),
          ),
        for (final device in wire.nearby)
          _deviceTile(
            device,
            detail: device.platform,
            action: wire.pairingWith == null ? () => _pair(device) : null,
            trailing: const Icon(Icons.chevron_right_rounded),
          ),
        TextButton.icon(
          onPressed: wire.pairingWith == null ? _paste : null,
          icon: const Icon(Icons.link_rounded, size: 18),
          label: const Text('Paste invite'),
        ),
      ],
    ),
  );

  Widget _deviceTile(
    Device device, {
    required String detail,
    required VoidCallback? action,
    required Widget trailing,
  }) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
    title: Text(device.name, maxLines: 1, overflow: TextOverflow.ellipsis),
    subtitle: Text(detail, style: _secondary),
    leading: Icon(
      device.platform != 'Android'
          ? Icons.desktop_windows_outlined
          : Icons.smartphone,
      color: _accent,
    ),
    onTap: action,
    trailing: trailing,
  );

  Widget _approval(Approval prompt) {
    final sender = prompt.device.name;
    final batch = prompt.batch;
    return _Panel(
      highlighted: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _SectionTitle(
            batch == null
                ? Icons.phonelink_lock_rounded
                : Icons.move_to_inbox_outlined,
            batch == null ? 'Pair with $sender?' : 'Receive from $sender?',
          ),
          const SizedBox(height: 8),
          if (prompt.code case final code?) ...[
            const Text(
              'Approve when this code matches the code on the other device.',
              style: _secondary,
            ),
            const SizedBox(height: 4),
            _Code(code),
          ] else if (batch != null)
            Text('${batch.caption} · ${_batchSize(batch)}', style: _secondary)
          else
            const Text(
              'This device scanned your Nearwire QR code.',
              style: _secondary,
            ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton(
                onPressed: () => _answer(prompt, true),
                child: Text(batch == null ? 'Approve pairing' : 'Accept files'),
              ),
              OutlinedButton(
                onPressed: () => _answer(prompt, false),
                child: const Text('Decline'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _pairing(String name, String? code) => _Panel(
    highlighted: true,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionTitle(Icons.link_rounded, 'Pairing with $name'),
        const SizedBox(height: 6),
        Text(
          code == null ? 'Approve pairing on the other device.' : 'Check that this code matches on the other device, then approve there.',
          style: _secondary,
        ),
        if (code != null) _Code(code),
      ],
    ),
  );

  Widget _sendPanel(Wire wire) {
    final busy = _picking || wire.sending?.done == false;
    final selected = _batch;
    final content = _Panel(
      highlighted: _dragging,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _SectionTitle(Icons.north_east_rounded, 'Send files'),
          const SizedBox(height: 8),
          if (selected == null)
            Text(
              _picking
                  ? 'Reading your selection…'
                  : isDesktop
                  ? 'Drop files or a folder here, or choose what to send.'
                  : 'Choose files or a folder to send.',
              style: _secondary,
            )
          else
            Row(
              children: [
                const Icon(Icons.snippet_folder_outlined, color: _accent),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    '${selected.caption} · ${_batchSize(selected)}',
                    style: _secondary,
                  ),
                ),
                IconButton(
                  tooltip: 'Clear selection',
                  onPressed: busy ? null : () => setState(() => _batch = null),
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
              ],
            ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: busy
                    ? null
                    : () => _pick(() => pickEntries(folder: false)),
                icon: const Icon(Icons.note_add_outlined, size: 19),
                label: const Text('Files'),
              ),
              OutlinedButton.icon(
                onPressed: busy
                    ? null
                    : () => _pick(() => pickEntries(folder: true)),
                icon: const Icon(Icons.create_new_folder_outlined, size: 19),
                label: const Text('Folder'),
              ),
              if (selected != null)
                FilledButton.icon(
                  onPressed: busy || _peer == null ? null : _send,
                  icon: const Icon(Icons.send_rounded, size: 17),
                  label: Text(
                    _peer == null
                        ? 'Pair a device first'
                        : 'Send to ${_peer!.device.name}',
                  ),
                ),
            ],
          ),
        ],
      ),
    );
    if (!isDesktop) return content;
    return DropTarget(
      onDragEntered: (_) {
        if (!busy) setState(() => _dragging = true);
      },
      onDragExited: (_) => setState(() => _dragging = false),
      onDragDone: (details) {
        setState(() => _dragging = false);
        unawaited(
          _pick(
            () => entriesForLocalPaths(details.files.map((file) => file.path)),
          ),
        );
      },
      child: content,
    );
  }

  Widget _transfer(TransferProgress transfer, bool incoming) {
    final total = transfer.batch.bytes;
    final amount = total == 0
        ? (transfer.done && transfer.successful ? 1.0 : 0.0)
        : min(1.0, transfer.bytes / total);
    final working =
        !transfer.done &&
        (transfer.status == 'Sending…' || transfer.status == 'Receiving…');
    final speed = transfer.bytesPerSecond;
    final seconds = speed > 0 ? (total - transfer.bytes) / speed : 0.0;
    final details = [
      if (total > 0) '${_bytes(transfer.bytes)} / ${_bytes(total)}',
      if (working && speed > 0) '${_bytes(speed)}/s',
      if (working && seconds > 1) '${_duration(seconds.ceil())} left',
    ].join(' · ');
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _SectionTitle(
            transfer.successful
                ? Icons.check_circle_outline_rounded
                : incoming
                ? Icons.south_west_rounded
                : Icons.north_east_rounded,
            '${incoming ? 'From' : 'To'} ${transfer.device.name}',
          ),
          const SizedBox(height: 7),
          Text(
            transfer.batch.caption,
            style: _emphasis,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 4),
          Text(transfer.status, style: _secondary),
          if (!transfer.done) ...[
            const SizedBox(height: 10),
            LinearProgressIndicator(
              value: working && total > 0 ? amount : null,
              borderRadius: BorderRadius.circular(8),
            ),
          ],
          if (details.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(details, style: _secondary),
          ],
          if (!transfer.done)
            TextButton(
              onPressed: transfer.cancelled
                  ? null
                  : () {
                      transfer.cancel();
                      setState(() {});
                    },
              child: Text(
                transfer.cancelled ? 'Cancelling…' : 'Cancel transfer',
              ),
            ),
          if (transfer.savedTo case final path?)
            TextButton.icon(
              onPressed: _saving ? null : () => _showReceived(path),
              icon: const Icon(Icons.folder_open_outlined, size: 19),
              label: Text(
                Platform.isAndroid
                    ? (_saving ? 'Saving…' : 'Save to folder')
                    : 'Open saved folder',
              ),
            ),
        ],
      ),
    );
  }

  Widget _saveLocation(Wire wire) => Row(
    children: [
      const Icon(Icons.folder_outlined, size: 17, color: _muted),
      const SizedBox(width: 7),
      Expanded(
        child: Tooltip(
          message: wire.destination.path,
          child: Text(
            Platform.isAndroid
                ? 'Received files are stored in Nearwire'
                : 'Save to ${wire.destination.path}',
            style: _secondary,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
      if (isDesktop)
        TextButton(
          onPressed: wire.busy
              ? null
              : () => _run(() async {
                  final folder = await changeReceiveDirectory();
                  if (folder != null && mounted) {
                    setState(() => wire.destination = folder);
                  }
                }),
          child: const Text('Change'),
        ),
    ],
  );
}

const _secondary = TextStyle(color: _muted, height: 1.4, fontSize: 14);
const _emphasis = TextStyle(fontWeight: FontWeight.w600, fontSize: 15);

class _Brand extends StatelessWidget {
  const _Brand();

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          color: _accent,
          borderRadius: BorderRadius.circular(11),
        ),
        child: const Icon(
          Icons.compare_arrows_rounded,
          color: _background,
          size: 27,
        ),
      ),
      const SizedBox(width: 10),
      const Expanded(
        child: Text(
          'Nearwire',
          style: TextStyle(
            fontSize: 23,
            fontWeight: FontWeight.w700,
            letterSpacing: -.65,
          ),
        ),
      ),
      const Icon(Icons.lock_outline_rounded, size: 16, color: _muted),
      const SizedBox(width: 5),
      const Text('Encrypted', style: _secondary),
    ],
  );
}

class _Panel extends StatelessWidget {
  const _Panel({required this.child, this.highlighted = false});
  final Widget child;
  final bool highlighted;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: _panel,
      border: Border.all(
        color: highlighted ? _accent.withValues(alpha: .65) : _line,
      ),
      borderRadius: BorderRadius.circular(17),
    ),
    child: Padding(padding: const EdgeInsets.all(16), child: child),
  );
}

class _TileIcon extends StatelessWidget {
  const _TileIcon(this.icon);
  final IconData icon;

  @override
  Widget build(BuildContext context) => Container(
    width: 44,
    height: 44,
    decoration: BoxDecoration(
      color: const Color(0xff2a382c),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Icon(icon, color: _accent, size: 22),
  );
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.icon, this.title);
  final IconData icon;
  final String title;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(icon, color: _accent, size: 21),
      const SizedBox(width: 8),
      Expanded(
        child: Text(
          title,
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
        ),
      ),
    ],
  );
}

class _Code extends StatelessWidget {
  const _Code(this.code);
  final String code;

  @override
  Widget build(BuildContext context) => Text(
    '${code.substring(0, 3)} ${code.substring(3)}',
    style: const TextStyle(
      color: _accent,
      fontSize: 30,
      fontWeight: FontWeight.w700,
      letterSpacing: 3,
    ),
  );
}

class _PasteDialog extends StatefulWidget {
  const _PasteDialog();

  @override
  State<_PasteDialog> createState() => _PasteDialogState();
}

class _PasteDialogState extends State<_PasteDialog> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Paste a Nearwire invite'),
    content: TextField(
      controller: _text,
      autofocus: true,
      decoration: const InputDecoration(hintText: 'Invite link'),
      onSubmitted: (_) => Navigator.pop(context, _text.text),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _text.text),
        child: const Text('Pair'),
      ),
    ],
  );
}

class _ScanPage extends StatefulWidget {
  const _ScanPage();

  @override
  State<_ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<_ScanPage> {
  final _controller = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
    detectionSpeed: DetectionSpeed.noDuplicates,
  );
  bool _finished = false;

  @override
  void dispose() {
    unawaited(_controller.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Scan a Nearwire QR')),
    body: Stack(
      fit: StackFit.expand,
      children: [
        MobileScanner(
          controller: _controller,
          onDetect: (capture) {
            if (_finished) return;
            for (final barcode in capture.barcodes) {
              final raw = barcode.rawValue;
              if (raw == null || !raw.startsWith('nearwire:')) continue;
              _finished = true;
              Navigator.pop(context, raw);
              break;
            }
          },
          errorBuilder: (context, error) => const Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                'Camera unavailable. Allow camera access in Settings, or paste an invite from the other device.',
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ),
        IgnorePointer(
          child: Center(
            child: Container(
              width: 244,
              height: 244,
              decoration: BoxDecoration(
                border: Border.all(
                  color: _accent.withValues(alpha: .86),
                  width: 2,
                ),
                borderRadius: BorderRadius.circular(16),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

String _batchSize(FileBatch batch) =>
    '${batch.fileCount} ${batch.fileCount == 1 ? 'file' : 'files'} · ${_bytes(batch.bytes)}';

String _bytes(num value) {
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
  var amount = value.toDouble();
  var unit = 0;
  while (amount >= 1024 && unit < units.length - 1) {
    amount /= 1024;
    unit++;
  }
  return '${amount.toStringAsFixed(unit == 0 || amount >= 100 ? 0 : 1)} ${units[unit]}';
}

String _duration(int seconds) =>
    seconds < 60 ? '${seconds}s' : '${seconds ~/ 60}m ${seconds % 60}s';

String _errorText(Object error) => switch (error) {
  WireError(:final message) => message,
  FormatException(:final message) => message,
  PlatformException(:final message) =>
    message ?? 'The device could not complete that action.',
  SocketException() => 'Check your network connection and firewall.',
  FileSystemException() => 'Check the selected folder and available storage.',
  _ => 'Something went wrong. Try again.',
};
