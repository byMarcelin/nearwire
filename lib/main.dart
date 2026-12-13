import 'dart:async';

import 'dart:io';

import 'dart:math';

import 'package:desktop_drop/desktop_drop.dart';

import 'package:flutter/services.dart';

import 'package:material_ui/material_ui.dart';

import 'package:mobile_scanner/mobile_scanner.dart';

import 'package:qr_flutter/qr_flutter.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

import 'app_preferences.dart';
import 'app_theme.dart';
import 'private_store.dart';
import 'receive_files.dart';
import 'window_bar.dart';

import 'platform_files.dart';

import 'transfer_files.dart';

import 'wire.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows) {
    await windowManager.ensureInitialized();
    await windowManager.setTitleBarStyle(
      TitleBarStyle.hidden,
      windowButtonVisibility: false,
    );
    await windowManager.setMinimumSize(const Size(380, 520));
  }

  final preferences = AppPreferences(PrivateStore(await privateDirectory()));
  try {
    await preferences.load();
  } on FormatException {
    // A malformed preference file can be replaced by completing setup.
  } on FileSystemException {
    // Let setup surface any persistent storage failure when saving.
  }
  runApp(
    NearwireApp(preferences: preferences, customChrome: Platform.isWindows),
  );
}

class NearwireApp extends StatefulWidget {
  const NearwireApp({
    super.key,
    this.preferences,
    this.customChrome = false,
    this.preview,
  });

  final AppPreferences? preferences;
  final bool customChrome;
  @visibleForTesting
  final Wire? preview;

  @override
  State<NearwireApp> createState() => _NearwireAppState();
}

class _NearwireAppState extends State<NearwireApp> {
  late final _preferences = widget.preferences ?? AppPreferences(null);

  Future<void> _changeTheme(ThemeMode mode) async {
    await _preferences.save(theme: mode);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Nearwire',
    debugShowCheckedModeBanner: false,
    theme: nearwireTheme(Brightness.light, preview: widget.preview != null),
    darkTheme: nearwireTheme(Brightness.dark, preview: widget.preview != null),
    themeMode: _preferences.theme,
    home: _Home(
      preferences: _preferences,
      onThemeChanged: _changeTheme,
      customChrome: widget.customChrome,
      preview: widget.preview,
    ),
  );
}

class _Home extends StatefulWidget {
  const _Home({
    required this.preferences,
    required this.onThemeChanged,
    required this.customChrome,
    this.preview,
  });
  final AppPreferences preferences;
  final Future<void> Function(ThemeMode) onThemeChanged;
  final bool customChrome;
  final Wire? preview;

  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> with WidgetsBindingObserver {
  Wire? _wire;

  Invite? _invite;

  Peer? _peer;
  ({String pin, Peer? previous})? _approvedPeer;
  TransferProgress? _observedSend;
  TransferProgress? _observedReceive;
  bool _showTransfers = false;

  FileBatch? _batch;

  String? _startupError;

  bool _picking = false;

  bool _dragging = false;

  bool _awake = false;

  bool _saving = false;
  bool _choosingApprovalFolder = false;

  bool _discoveryChanging = false;

  bool _backgroundEnabled = false;
  bool _launchAtSignIn = false;
  bool _changingSettings = false;
  final _nameField = TextEditingController();
  String? _receiveFolder;
  bool _showSettings = false;
  TransferProgress? _lastPublished;
  final _publishing = <TransferProgress>{};
  Future<void> _exportTail = Future<void>.value();

  Color get _accent => context.colors.primary;
  Color get _muted => context.colors.onSurfaceVariant;
  Color get _panel => context.colors.surface;
  Color get _line => context.colors.outline;
  TextStyle get _secondary => context.secondary;

  bool get _configuring =>
      widget.preview == null && !widget.preferences.setupComplete;

  bool? _nativeDiscovery;

  bool? _nativeBusy;

  Approval? _notifiedApproval;

  AppLifecycleState _lifecycle = AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addObserver(this);
    if (widget.preview == null) {
      onBackgroundStopped(() {
        if (!mounted) return;
        setState(() => _backgroundEnabled = false);
        _availability();
      });
    }

    if (widget.preview case final wire?) {
      _wire = wire;
      wire.addListener(_refresh);
    } else {
      unawaited(_loadConfiguration());
    }
  }

  Future<void> _loadConfiguration() async {
    if (!_configuring) {
      await _start();
      return;
    }
    await _run(() async {
      final name = await platformName();
      final folder = await receiveFolderLabel();
      if (!mounted) return;
      _nameField.text = name;
      setState(() => _receiveFolder = folder);
    });
  }

  Future<void> _start() async {
    setState(() => _startupError = null);

    try {
      final name = widget.preferences.deviceName ?? await platformName();

      final destination = await receiveDirectory();
      final receiveTarget = Platform.isAndroid
          ? await androidReceiveTarget()
          : null;

      final identityDir = await privateDirectory();

      _backgroundEnabled = await backgroundEnabled();
      _launchAtSignIn = await startupEnabled();
      _receiveFolder = await receiveFolderLabel();

      if (!mounted) return;

      final wire = Wire(
        name: name,

        platform: platformLabel,

        destination: destination,

        privateDirectory: identityDir,
        deferDelivery: true,
      )..receiveTarget = receiveTarget;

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

    _availability();

    final prompt = wire.approval;

    if (prompt != null && !identical(prompt, _notifiedApproval)) {
      _showTransfers = false;
      final action = prompt.batch == null
          ? 'wants to pair'
          : 'wants to send files';

      unawaited(
        notifyRequest(
          '${prompt.device.name} $action. Open Nearwire to respond.',
        ).catchError((Object _) {}),
      );
    }

    _notifiedApproval = prompt;

    final sent = wire.sending;
    final received = wire.receiving;
    if (prompt == null &&
        ((sent != null && !identical(sent, _observedSend)) ||
            (received != null && !identical(received, _observedReceive)))) {
      _showTransfers = true;
    }
    _observedSend = sent;
    _observedReceive = received;
    if (wire.deferDelivery &&
        received != null &&
        received.successful &&
        received.savedTo != null &&
        _lastPublished != received) {
      _lastPublished = received;
      final path = received.savedTo!;
      _publishing.add(received);
      _exportTail = _exportTail.then((_) => _publishReceived(received, path));
    }

    _syncTransferRuntime(wire);

    if (!wire.peers.contains(_peer)) _peer = null;
    if (_approvedPeer case final pending?) {
      final approved = wire.peers
          .where(
            (peer) =>
                peer.device.pin == pending.pin &&
                !identical(peer, pending.previous),
          )
          .firstOrNull;
      if (approved != null) {
        _approvedPeer = null;
        _peer = approved;
      }
    }

    setState(() {});
  }

  void _syncTransferRuntime(Wire wire) {
    final busy = wire.busy || _publishing.isNotEmpty;
    if (_awake != busy) {
      _awake = busy;
      unawaited(keepAwake(busy).catchError((Object _) {}));
    }
    if (_nativeDiscovery == wire.discoverable && _nativeBusy == busy) return;
    _nativeDiscovery = wire.discoverable;
    _nativeBusy = busy;
    unawaited(
      updateRuntime(
        discovery: wire.discoverable,
        busy: busy,
      ).catchError((Object _) {}),
    );
  }

  void _availability() {
    _wire?.available =
        !Platform.isAndroid ||
        _backgroundEnabled ||
        _lifecycle == AppLifecycleState.resumed ||
        _lifecycle == AppLifecycleState.inactive;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycle = state;

    _availability();

    if (state == AppLifecycleState.resumed && supportsBackground) {
      unawaited(
        backgroundEnabled()
            .then((enabled) {
              if (!mounted) return;

              setState(() => _backgroundEnabled = enabled);

              _availability();
            })
            .catchError((Object _) {}),
      );
    }
  }

  @override
  void dispose() {
    _nameField.dispose();
    WidgetsBinding.instance.removeObserver(this);
    if (widget.preview == null) {
      onBackgroundStopped(null);
      _wire?.dispose();
    } else {
      _wire?.removeListener(_refresh);
    }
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

    if (mounted) _choosePeer(peer);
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
    if (accept && prompt.batch == null) {
      final pin = prompt.device.pin;
      _approvedPeer = (
        pin: pin,
        previous: _wire!.peers
            .where((peer) => peer.device.pin == pin)
            .firstOrNull,
      );
    }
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
        if (_picking) return;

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

    final wire = _wire!;

    final queued = wire.sending?.done == false || wire.queued.isNotEmpty;

    await wire.send(peer, batch);

    if (mounted &&
        (queued || wire.sending?.successful == true) &&
        identical(batch, _batch)) {
      setState(() => _batch = null);
    }
  });

  Future<void> _approveTo(Approval prompt) => _run(() async {
    setState(() => _choosingApprovalFolder = true);
    try {
      if (Platform.isAndroid) {
        final folder = await androidReceiveTarget(pick: true);
        if (!mounted || folder == null || _wire?.approval != prompt) return;
        prompt.receiveTarget = folder;
      } else {
        final folder = await chooseReceiveDirectory();
        if (!mounted || folder == null || _wire?.approval != prompt) return;
        prompt.destination = folder;
      }
      _answer(prompt, true);
    } finally {
      if (mounted) setState(() => _choosingApprovalFolder = false);
    }
  });

  Future<ConflictChoice> _resolveConflict(String path, bool multiple) async {
    const rename = (action: ConflictAction.rename, applyToAll: false);
    if (!mounted) return rename;
    unawaited(
      notifyRequest(
        'Nearwire needs a decision about a file with the same name.',
      ).catchError((Object _) {}),
    );
    var applyToAll = false;
    return await showDialog<ConflictChoice>(
          context: context,
          barrierDismissible: false,
          builder: (context) => StatefulBuilder(
            builder: (context, update) => AlertDialog(
              title: const Text('An item already has this name'),
              content: SizedBox(
                width: 430,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(path, style: _emphasis),
                    const SizedBox(height: 8),
                    Text(
                      'Rename keeps both items. If the existing item cannot be replaced, Nearwire will rename the incoming one.',
                      style: context.secondary,
                    ),
                    if (multiple)
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Apply to remaining conflicts'),
                        value: applyToAll,
                        onChanged: (value) =>
                            update(() => applyToAll = value ?? false),
                      ),
                  ],
                ),
              ),
              actions: [
                for (final (action, label) in const [
                  (ConflictAction.skip, 'Skip'),
                  (ConflictAction.replace, 'Replace'),
                  (ConflictAction.rename, 'Rename'),
                ])
                  if (action == ConflictAction.rename)
                    FilledButton(
                      onPressed: () => Navigator.pop(context, (
                        action: action,
                        applyToAll: applyToAll,
                      )),
                      child: Text(label),
                    )
                  else
                    TextButton(
                      onPressed: () => Navigator.pop(context, (
                        action: action,
                        applyToAll: applyToAll,
                      )),
                      child: Text(label),
                    ),
              ],
            ),
          ),
        ) ??
        rename;
  }

  Future<void> _publishReceived(TransferProgress transfer, String path) async {
    final folder =
        transfer.receiveTarget ??
        LocalReceiveFolder(Directory(transfer.receiveDirectory!));
    try {
      final result = await deliverFiles(
        Directory(path),
        folder,
        resolve: (name) =>
            _resolveConflict(name, transfer.batch.entries.length > 1),
      );
      transfer.renamedItems = result.renamed;
      transfer.skippedItems = result.skipped;
      transfer.publishedTo = folder.label;
      transfer.savedTo = folder is LocalReceiveFolder ? folder.root.path : null;
      transfer.status = result.skipped > 0 && result.files == 0
          ? 'Incoming files skipped'
          : 'Received';
    } catch (_) {
      transfer.publishFailed = true;
      transfer.status = 'Some files need recovery';
    } finally {
      _publishing.remove(transfer);
      if (mounted) {
        if (_wire case final wire?) _syncTransferRuntime(wire);
        setState(() {});
      }
    }
  }

  Future<void> _showReceived(String path) => _run(() async {
    if (!Platform.isAndroid) {
      await showReceived(path);
      return;
    }
    final wire = _wire;
    if (wire != null && p.equals(path, wire.destination.path)) {
      await _receivedHistory(wire);
      return;
    }

    setState(() => _saving = true);
    try {
      final folder = await androidReceiveTarget(pick: true);
      if (folder == null || !mounted) return;
      final name = p.basename(path);
      final unpack =
          name.startsWith('.nearwire-ready-') ||
          name.startsWith('Nearwire ') && await Directory(path).exists();
      final result = await deliverFiles(
        Directory(unpack ? path : p.dirname(path)),
        folder,
        onlyNames: unpack ? null : {name},
        removeSource: name.startsWith('.nearwire-ready-'),
        resolve: (name) =>
            _resolveConflict(name, unpack || Directory(path).existsSync()),
      );
      if (mounted) {
        _message(
          result.skipped == 0
              ? 'Saved to ${folder.label}.'
              : '${result.skipped} skipped.',
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  });

  void _choosePeer(Peer peer) {
    if (_invite case final invite?) {
      _wire!.closeInvite(invite);
      _invite = null;
    }
    setState(() => _peer = peer);
  }

  void _backToDevices() => setState(() => _peer = null);

  void _closeSettings() => setState(() => _showSettings = false);

  void _toggleTransfers() => setState(() => _showTransfers = !_showTransfers);

  List<Widget> _headerActions(Wire? wire, Peer? peer) => [
    if (wire != null && wire.ready) ...[
      if (peer != null && !_showSettings)
        IconButton(
          tooltip: 'Manage device',
          onPressed: () => _showPeer(wire, peer),
          icon: Icon(
            peer.trusted
                ? Icons.verified_user_outlined
                : Icons.more_horiz_rounded,
          ),
        ),
      IconButton(
        tooltip: _showTransfers ? 'Hide transfers' : 'Transfers',
        isSelected: _showTransfers,
        onPressed: _toggleTransfers,
        icon: Badge(
          isLabelVisible: wire.queued.isNotEmpty,
          label: Text('${wire.queued.length}'),
          child: const Icon(Icons.swap_vert_rounded),
        ),
      ),
      if (!_showSettings)
        IconButton(
          tooltip: 'Nearwire settings',
          onPressed: () {
            _nameField.text = wire.name;
            setState(() {
              _showTransfers = false;
              _showSettings = true;
            });
          },
          icon: const Icon(Icons.settings_outlined),
        ),
    ],
  ];

  @override
  Widget build(BuildContext context) {
    final wire = _wire;
    final peer = _peer;
    final title = _showSettings
        ? 'Settings'
        : peer == null
        ? null
        : 'Send to ${peer.device.name}';
    final back = _showSettings
        ? _closeSettings
        : peer == null
        ? null
        : _backToDevices;
    final backLabel = _showSettings
        ? 'Back to sharing'
        : 'Choose another device';
    final actions = _headerActions(wire, peer);
    final showHeader = widget.customChrome || !_configuring;
    final content = _mainContent(wire, peer);
    return PopScope(
      canPop:
          !_showTransfers && !_showSettings && peer == null && _invite == null,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_showTransfers) {
          _toggleTransfers();
        } else if (_showSettings) {
          _closeSettings();
        } else if (_invite != null) {
          unawaited(_toggleQr());
        } else if (peer != null) {
          _backToDevices();
        }
      },
      child: Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              if (widget.customChrome)
                NearwireWindowBar(
                  pageTitle: title,
                  onBack: back,
                  backLabel: backLabel,
                  actions: actions,
                )
              else if (showHeader)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  child: Row(
                    children: [
                      if (back != null)
                        IconButton(
                          tooltip: backLabel,
                          onPressed: back,
                          icon: const Icon(Icons.arrow_back_rounded),
                        )
                      else ...[
                        const SizedBox(width: 8),
                        const NearwireMark(),
                        const SizedBox(width: 10),
                      ],
                      Expanded(
                        child: Text(
                          title ?? 'Nearwire',
                          style: Theme.of(context).textTheme.titleLarge,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      ...actions,
                    ],
                  ),
                ),
              if (showHeader) const Divider(height: 1, thickness: 1),
              Expanded(
                child: wire != null && _showTransfers
                    ? LayoutBuilder(
                        builder: (context, size) {
                          final drawer = SizedBox(
                            width: min(360.0, max(0.0, size.maxWidth - 36)),
                            child: ClipRect(
                              child: TweenAnimationBuilder<double>(
                                tween: Tween(begin: 1, end: 0),
                                duration:
                                    MediaQuery.disableAnimationsOf(context)
                                    ? Duration.zero
                                    : const Duration(milliseconds: 180),
                                curve: Curves.easeOutCubic,
                                child: _transferDrawer(wire),
                                builder: (context, offset, child) =>
                                    FractionalTranslation(
                                      translation: Offset(offset, 0),
                                      child: child,
                                    ),
                              ),
                            ),
                          );
                          if (size.maxWidth >= 800) {
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(child: content),
                                drawer,
                              ],
                            );
                          }
                          return Stack(
                            fit: StackFit.expand,
                            children: [
                              content,
                              GestureDetector(
                                onTap: _toggleTransfers,
                                child: ColoredBox(
                                  color: context.colors.scrim.withValues(
                                    alpha: .28,
                                  ),
                                ),
                              ),
                              Align(
                                alignment: Alignment.centerRight,
                                child: drawer,
                              ),
                            ],
                          );
                        },
                      )
                    : content,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _mainContent(Wire? wire, Peer? peer) {
    if (_configuring) return _focus(_onboarding());
    final prompt = wire?.approval;
    final pairing = wire?.pairingWith;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 996),
        child: Column(
          children: [
            Expanded(
              child: _startupError != null
                  ? _focus(
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_startupError!, textAlign: TextAlign.center),
                          const SizedBox(height: 14),
                          FilledButton(
                            onPressed: _start,
                            child: const Text('Try again'),
                          ),
                        ],
                      ),
                    )
                  : wire == null || !wire.ready
                  ? const Center(child: CircularProgressIndicator())
                  : prompt != null
                  ? _focus(_approval(prompt))
                  : pairing != null
                  ? _focus(_pairing(pairing, wire.outgoingCode))
                  : _showSettings
                  ? _settings(wire)
                  : peer == null
                  ? _focus(_devices(wire))
                  : _sendSurface(wire, peer),
            ),
            if (wire != null && wire.ready && !_showSettings)
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 0, 22, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'BY MARCLINE',
                        style: TextStyle(
                          color: _muted,
                          letterSpacing: 1.6,
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () => _receivedHistory(wire),
                      icon: const Icon(Icons.inbox_outlined, size: 17),
                      label: const Text('Received'),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _focus(Widget child) => LayoutBuilder(
    builder: (context, size) => SingleChildScrollView(
      padding: const EdgeInsets.all(22),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: max(0.0, size.maxHeight - 44)),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 490),
            child: child,
          ),
        ),
      ),
    ),
  );

  Widget _devices(Wire wire) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (_invite case final invite?) ...[
        Text(
          'Scan this QR code',
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 6),
        Text(
          'Open Nearwire on the other device and scan to pair.',
          style: _secondary,
        ),
        const SizedBox(height: 20),
        Center(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: QrImageView(
              data: invite.encode(),
              size: 220,
              backgroundColor: Colors.white,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          children: [
            TextButton(
              onPressed: _toggleQr,
              child: const Text('Back to devices'),
            ),
            TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: invite.encode()));
                if (mounted) _message('Invite copied');
              },
              icon: const Icon(Icons.copy_rounded, size: 17),
              label: const Text('Copy invite'),
            ),
          ],
        ),
      ] else ...[
        Text(
          'Choose a device',
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 6),
        Text('This device · ${wire.name}', style: _secondary),
        const SizedBox(height: 18),
        for (final peer in wire.peers)
          _deviceRow(
            peer.device,
            peer.trusted ? 'Trusted' : 'Paired',
            () => _choosePeer(peer),
            Icons.chevron_right_rounded,
          ),
        for (final device in wire.nearby)
          _deviceRow(
            device,
            device.platform,
            () => _pair(device),
            Icons.link_rounded,
          ),
        if (wire.peers.isEmpty && wire.nearby.isEmpty)
          _Panel(
            child: Row(
              children: [
                Icon(Icons.devices_outlined, size: 24, color: _accent),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    wire.discoverable
                        ? 'Looking for nearby devices…'
                        : 'No devices paired yet',
                    style: _secondary,
                  ),
                ),
              ],
            ),
          ),
        const Divider(height: 24),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Nearby discovery'),
          value: wire.discoverable,
          onChanged: _discoveryChanging ? null : _toggleDiscovery,
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonalIcon(
              onPressed: _toggleQr,
              icon: const Icon(Icons.qr_code_rounded),
              label: const Text('Show QR'),
            ),
            if (Platform.isAndroid)
              OutlinedButton.icon(
                onPressed: _scan,
                icon: const Icon(Icons.qr_code_scanner_rounded),
                label: const Text('Scan QR'),
              ),
            TextButton(onPressed: _paste, child: const Text('Paste invite')),
          ],
        ),
      ],
    ],
  );

  Widget _deviceRow(
    Device device,
    String detail,
    VoidCallback onTap,
    IconData trailing,
  ) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 6),
    leading: Icon(
      device.platform == 'Android'
          ? Icons.smartphone_rounded
          : Icons.computer_rounded,
      color: _accent,
    ),
    title: Text(device.name, maxLines: 1, overflow: TextOverflow.ellipsis),
    subtitle: Text(detail, style: _secondary),
    trailing: Icon(trailing, color: _muted),
    onTap: onTap,
  );

  Widget _sendSurface(Wire wire, Peer peer) {
    final selected = _batch;
    final sending = wire.sending?.done == false || wire.queued.isNotEmpty;
    final area = Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: _dragging ? context.colors.primaryContainer : _panel,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _dragging ? _accent : _line),
      ),
      child: _focus(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 60,
              height: 60,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                color: context.colors.primaryContainer,
              ),
              child: Icon(
                selected == null
                    ? Icons.upload_file_outlined
                    : Icons.folder_copy_outlined,
                size: 28,
                color: _accent,
              ),
            ),
            const SizedBox(height: 15),
            Text(
              _picking
                  ? 'Reading selection…'
                  : selected?.caption ??
                        (isDesktop
                            ? 'Drop files or folders here'
                            : 'Choose what to send'),
              textAlign: TextAlign.center,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 5),
            Text(
              selected == null
                  ? 'To ${peer.device.name}'
                  : _batchSize(selected),
              textAlign: TextAlign.center,
              style: _secondary,
            ),
            const SizedBox(height: 18),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                if (selected == null) ...[
                  FilledButton(
                    onPressed: _picking
                        ? null
                        : () => _pick(() => pickEntries(folder: false)),
                    child: const Text('Choose files'),
                  ),
                  TextButton(
                    onPressed: _picking
                        ? null
                        : () => _pick(() => pickEntries(folder: true)),
                    child: const Text('Choose folder'),
                  ),
                ] else ...[
                  FilledButton.icon(
                    onPressed: _picking ? null : _send,
                    icon: const Icon(Icons.send_rounded, size: 17),
                    label: Text(sending ? 'Add to queue' : 'Send'),
                  ),
                  TextButton(
                    onPressed: _picking
                        ? null
                        : () => setState(() => _batch = null),
                    child: const Text('Clear selection'),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 8),
      child: !isDesktop
          ? area
          : DropTarget(
              onDragEntered: (_) {
                if (!_picking) setState(() => _dragging = true);
              },
              onDragExited: (_) => setState(() => _dragging = false),
              onDragDone: (details) {
                setState(() => _dragging = false);
                unawaited(
                  _pick(
                    () => entriesForLocalPaths(
                      details.files.map((file) => file.path),
                    ),
                  ),
                );
              },
              child: area,
            ),
    );
  }

  Widget _transferDrawer(Wire wire) => DecoratedBox(
    key: const ValueKey('transfer-drawer'),
    decoration: BoxDecoration(
      color: context.colors.surface,
      border: Border(left: BorderSide(color: _line)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 6, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Transfers',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              IconButton(
                tooltip: 'Close transfer drawer',
                onPressed: _toggleTransfers,
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
        ),
        const Divider(height: 1, thickness: 1),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(12),
            children: [
              if (wire.receiving case final transfer?)
                _transfer(transfer, true),
              if (wire.sending case final transfer?) ...[
                if (wire.receiving != null) const SizedBox(height: 10),
                _transfer(transfer, false),
              ],
              if (wire.queued.isNotEmpty) ...[
                const SizedBox(height: 10),
                _queuePanel(wire),
              ],
              if (wire.receiving == null &&
                  wire.sending == null &&
                  wire.queued.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(4),
                  child: Text('No transfers yet.', style: _secondary),
                ),
            ],
          ),
        ),
      ],
    ),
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
            Text(
              'Approve when this code matches the code on the other device.',

              style: _secondary,
            ),

            const SizedBox(height: 4),

            _Code(code),
          ] else if (batch != null)
            Text('${batch.caption} · ${_batchSize(batch)}', style: _secondary)
          else
            Text(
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

                child: Text(batch == null ? 'Approve pairing' : 'Approve'),
              ),

              if (batch != null)
                OutlinedButton.icon(
                  onPressed: _choosingApprovalFolder
                      ? null
                      : () => _approveTo(prompt),
                  icon: const Icon(Icons.folder_open_outlined, size: 18),
                  label: const Text('Approve to…'),
                ),
              TextButton(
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
      if (total > 0)
        '${(amount * 100).floor()}% · ${_bytes(transfer.bytes)} / ${_bytes(total)}',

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
              value: total > 0 && (working || transfer.bytes > 0)
                  ? amount
                  : null,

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

          if (!incoming && transfer.retryable && transfer.done)
            FilledButton.tonalIcon(
              onPressed: () => _run(_wire!.retrySending),

              icon: const Icon(Icons.replay_rounded, size: 18),

              label: const Text('Resume transfer'),
            ),

          if (transfer.publishedTo case final folder?)
            Text(
              folder == transfer.receiveDirectory && Platform.isAndroid
                  ? 'Saved in Nearwire'
                  : 'Saved to $folder',
              style: _secondary,
            ),
          if (transfer.renamedItems > 0 || transfer.skippedItems > 0)
            Text(
              [
                if (transfer.renamedItems > 0)
                  '${transfer.renamedItems} renamed',
                if (transfer.skippedItems > 0)
                  '${transfer.skippedItems} skipped',
              ].join(' · '),
              style: _secondary,
            ),
          if (_publishing.contains(transfer))
            Text('Saving to your receive folder…', style: _secondary),
          if (transfer.publishFailed)
            Text(
              'Some files could not be saved. The remaining files are available for recovery.',
              style: _secondary,
            ),
          if (!_publishing.contains(transfer) && transfer.savedTo != null)
            TextButton.icon(
              onPressed: _saving
                  ? null
                  : () => _showReceived(transfer.savedTo!),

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

  Future<void> _changeSetting(Future<void> Function() change) async {
    if (_changingSettings) return;
    setState(() => _changingSettings = true);
    try {
      await _run(change);
    } finally {
      if (mounted) setState(() => _changingSettings = false);
    }
  }

  Future<void> _chooseReceiveFolder([Wire? wire]) => _changeSetting(() async {
    if (Platform.isAndroid) {
      final label = await chooseAndroidReceiveFolder();
      if (!mounted || label == null) return;
      final target = await androidReceiveTarget();
      if (!mounted) return;
      setState(() {
        _receiveFolder = label;
        wire?.receiveTarget = target;
      });
    } else {
      final folder = await changeReceiveDirectory();
      if (!mounted || folder == null) return;
      setState(() {
        _receiveFolder = folder.path;
        wire?.destination = folder;
      });
    }
  });

  void _saveDeviceName({Wire? wire}) => _changeSetting(() async {
    final name = _nameField.text.trim();
    if (!validDeviceName(name)) {
      _message('Enter a device name between 1 and 80 characters.');
      return;
    }
    await widget.preferences.save(deviceName: name, setupComplete: true);
    if (!mounted) return;
    if (wire == null) {
      await _start();
    } else {
      if (_invite case final invite?) {
        wire.closeInvite(invite);
        _invite = null;
      }
      wire.name = name;
      _nameField.text = name;
      _message('Device name saved.');
    }
  });

  Widget _nameInput() => TextField(
    controller: _nameField,
    enabled: !_changingSettings,
    maxLength: 80,
    textInputAction: TextInputAction.done,
    decoration: const InputDecoration(
      labelText: 'Device name',
      counterText: '',
      prefixIcon: Icon(Icons.devices_outlined),
    ),
  );

  String _receiveLocation([Wire? wire]) =>
      _receiveFolder ??
      (Platform.isAndroid
          ? 'Nearwire inbox'
          : wire?.destination.path ?? 'Downloads');

  Widget _receiveFolderControl([Wire? wire]) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (wire == null) ...[
        const Text('Receive folder', style: _emphasis),
        const SizedBox(height: 5),
      ],
      if (wire == null)
        Text(_receiveLocation(), style: _secondary)
      else
        Tooltip(
          message: _receiveLocation(wire),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            decoration: BoxDecoration(
              color: context.colors.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              _receiveLocation(wire),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      const SizedBox(height: 6),
      Text(
        Platform.isAndroid
            ? 'Allow access to one folder to save incoming files there automatically. You can create a Nearwire folder in the picker.'
            : 'Choose where Nearwire saves incoming files.',
        style: _secondary,
      ),
      const SizedBox(height: 10),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(
            onPressed:
                _changingSettings ||
                    _publishing.isNotEmpty ||
                    (wire?.busy ?? false)
                ? null
                : () => _chooseReceiveFolder(wire),
            icon: const Icon(Icons.folder_open_outlined, size: 18),
            label: Text(
              _receiveFolder == null ? 'Choose folder' : 'Change folder',
            ),
          ),
          if (Platform.isAndroid && _receiveFolder != null)
            TextButton(
              onPressed:
                  _changingSettings ||
                      _publishing.isNotEmpty ||
                      (wire?.busy ?? false)
                  ? null
                  : () => _changeSetting(() async {
                      await clearAndroidReceiveFolder();
                      if (mounted) {
                        setState(() {
                          _receiveFolder = null;
                          wire?.receiveTarget = null;
                        });
                      }
                    }),
              child: const Text('Use Nearwire inbox'),
            ),
        ],
      ),
    ],
  );

  Widget _onboarding() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      const Align(
        alignment: Alignment.centerLeft,
        child: NearwireMark(size: 47),
      ),
      const SizedBox(height: 18),
      Text('Set up Nearwire', style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 6),
      Text(
        'Pick a name other devices will see and where incoming files go.',
        style: _secondary,
      ),
      const SizedBox(height: 24),
      _nameInput(),
      const SizedBox(height: 22),
      _receiveFolderControl(),
      const SizedBox(height: 26),
      Align(
        alignment: Alignment.centerRight,
        child: FilledButton.icon(
          onPressed: _changingSettings ? null : () => _saveDeviceName(),
          icon: const Icon(Icons.arrow_forward_rounded, size: 18),
          label: const Text('Start sharing'),
        ),
      ),
    ],
  );

  Widget _settings(Wire wire) => Align(
    alignment: Alignment.topCenter,
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: LayoutBuilder(
          builder: (context, size) {
            final identity = _SettingsGroup(
              title: 'Device identity',
              icon: Icons.verified_user_outlined,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Key fingerprint', style: _secondary),
                        const SizedBox(height: 5),
                        SelectableText(
                          _formatPin(wire.keyFingerprint),
                          style: _secondary,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Copy fingerprint',
                    onPressed: () async {
                      await Clipboard.setData(
                        ClipboardData(text: wire.keyFingerprint),
                      );
                      if (mounted) _message('Fingerprint copied.');
                    },
                    icon: const Icon(Icons.copy_rounded, size: 18),
                  ),
                ],
              ),
            );
            final device = _SettingsGroup(
              title: 'This device',
              icon: Icons.devices_outlined,
              child: Row(
                children: [
                  Expanded(child: _nameInput()),
                  const SizedBox(width: 10),
                  FilledButton.tonal(
                    onPressed: _changingSettings
                        ? null
                        : () => _saveDeviceName(wire: wire),
                    child: const Text('Save name'),
                  ),
                ],
              ),
            );
            final receiving = _SettingsGroup(
              title: 'Receive folder',
              icon: Icons.folder_open_outlined,
              child: _receiveFolderControl(wire),
            );
            final appearance = _SettingsGroup(
              title: 'Theme',
              icon: Icons.palette_outlined,
              child: _appearance(),
            );
            final background = supportsBackground
                ? _SettingsGroup(
                    title: 'Background & startup',
                    icon: Icons.power_settings_new_rounded,
                    child: _backgroundSettings(),
                  )
                : null;
            const gap = SizedBox(height: 12);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (size.maxWidth >= 690)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [device, gap, receiving, gap, identity],
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            appearance,
                            if (background != null) ...[gap, background],
                          ],
                        ),
                      ),
                    ],
                  )
                else ...[
                  appearance,
                  gap,
                  device,
                  gap,
                  receiving,
                  if (background != null) ...[gap, background],
                  gap,
                  identity,
                ],
                const SizedBox(height: 18),
                Wrap(
                  spacing: 16,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('Made with love by Marcline', style: _secondary),
                    if (Platform.isWindows)
                      TextButton.icon(
                        onPressed: () => _run(() async {
                          await Process.start('rundll32.exe', [
                            'url.dll,FileProtocolHandler',
                            'https://github.com/byMarcelin/nearwire/releases/latest',
                          ], mode: ProcessStartMode.detached);
                        }),
                        icon: const Icon(
                          Icons.system_update_alt_rounded,
                          size: 17,
                        ),
                        label: const Text('Check for updates'),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    ),
  );

  Widget _appearance() => Row(
    children: [
      for (final (mode, label, icon) in const [
        (ThemeMode.system, 'System', Icons.brightness_auto_outlined),
        (ThemeMode.light, 'Light', Icons.light_mode_outlined),
        (ThemeMode.dark, 'Dark', Icons.dark_mode_outlined),
      ]) ...[
        if (mode != ThemeMode.system) const SizedBox(width: 8),
        Expanded(child: _themeOption(mode, label, icon)),
      ],
    ],
  );

  Widget _themeOption(ThemeMode mode, String label, IconData icon) {
    final colors = context.colors;
    final selected = widget.preferences.theme == mode;
    final system = mode == ThemeMode.system;
    final light = mode == ThemeMode.light;
    const lightPreview = Color(0xffedf2ef);
    const darkPreview = Color(0xff202b2c);
    return Semantics(
      selected: selected,
      child: OutlinedButton(
        style:
            OutlinedButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              foregroundColor: colors.onSurface,
              backgroundColor: selected
                  ? colors.primaryContainer
                  : colors.surface,
            ).copyWith(
              side: WidgetStateProperty.resolveWith(
                (states) => BorderSide(
                  color: selected || states.contains(WidgetState.focused)
                      ? colors.primary
                      : states.contains(WidgetState.hovered)
                      ? colors.onSurfaceVariant
                      : colors.outline,
                ),
              ),
              overlayColor: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.pressed)) {
                  return colors.onSurface.withValues(alpha: .11);
                }
                if (states.contains(WidgetState.hovered) ||
                    states.contains(WidgetState.focused)) {
                  return colors.onSurface.withValues(alpha: .05);
                }
                return null;
              }),
            ),
        onPressed: _changingSettings
            ? null
            : () => _changeSetting(() => widget.onThemeChanged(mode)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(7, 7, 7, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: double.infinity,
                height: 48,
                decoration: BoxDecoration(
                  color: light ? lightPreview : darkPreview,
                  gradient: system
                      ? const LinearGradient(
                          colors: [lightPreview, darkPreview],
                          stops: [.5, .5],
                        )
                      : null,
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Center(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: system
                              ? const Color(0xff536661)
                              : Colors.transparent,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(5),
                          child: Icon(
                            icon,
                            color: light
                                ? const Color(0xff31564d)
                                : lightPreview,
                            size: 20,
                          ),
                        ),
                      ),
                    ),
                    if (selected)
                      Positioned(
                        top: 4,
                        right: 4,
                        child: CircleAvatar(
                          radius: 8,
                          backgroundColor: colors.primary,
                          child: Icon(
                            Icons.check_rounded,
                            size: 12,
                            color: colors.onPrimary,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _backgroundSettings() => Column(
    children: [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Keep running in background'),
        subtitle: Text(
          Platform.isWindows
              ? 'Close Nearwire to the system tray.'
              : 'Keep receiving while using other apps.',
          style: _secondary,
        ),
        value: _backgroundEnabled,
        onChanged: _changingSettings
            ? null
            : (value) => _changeSetting(() async {
                final enabled = await setBackground(value);
                if (!mounted) return;
                setState(() => _backgroundEnabled = enabled);
                _availability();
              }),
      ),
      if (Platform.isWindows) ...[
        const Divider(height: 10),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Launch at Windows sign-in'),
          value: _launchAtSignIn,
          onChanged: _changingSettings
              ? null
              : (value) => _changeSetting(() async {
                  final enabled = await setStartup(value);
                  if (mounted) setState(() => _launchAtSignIn = enabled);
                }),
        ),
      ],
    ],
  );

  Future<void> _showPeer(Wire wire, Peer peer) => _run(() async {
    final action = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        icon: Icon(
          peer.trusted
              ? Icons.verified_user_outlined
              : Icons.phonelink_lock_rounded,
          color: _accent,
        ),
        title: Text(peer.device.name),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              peer.trusted
                  ? 'Files from this device are accepted automatically. Turn off trust to approve transfers again.'
                  : 'Trust this device to accept its files automatically. Only enable this for a device you control.',
            ),
            const SizedBox(height: 14),
            const Text('Paired key fingerprint', style: _emphasis),
            const SizedBox(height: 5),
            SelectableText(
              _formatPin(peer.device.pin),
              style: TextStyle(fontFamily: 'monospace', color: _muted),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, 'forget'),
            child: const Text('Forget device'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, 'trust'),
            child: Text(peer.trusted ? 'Turn off trust' : 'Trust this device'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (action == 'trust') await wire.setTrusted(peer, !peer.trusted);
    if (action == 'forget') wire.disconnect(peer);
  });

  Widget _queuePanel(Wire wire) => _Panel(
    child: Column(
      children: [
        Row(
          children: [
            Expanded(
              child: _SectionTitle(
                Icons.layers_outlined,
                'Send queue · ${wire.queued.length}',
              ),
            ),
            if (wire.sending?.done != false)
              TextButton(
                onPressed: () => _run(wire.resumeQueue),
                child: const Text('Resume queue'),
              ),
          ],
        ),
        for (final job in wire.queued)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(
              job.batch.caption,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              'To ${job.peer.device.name} · ${_bytes(job.batch.bytes)}',
              style: _secondary,
            ),
            trailing: IconButton(
              tooltip: 'Remove ${job.batch.caption} from queue',
              onPressed: () => wire.removeQueued(job),
              icon: const Icon(Icons.close_rounded, size: 18),
            ),
          ),
      ],
    ),
  );

  Future<void> _receivedHistory(Wire wire) => _run(() async {
    final source = wire.destination;
    if (!Platform.isAndroid) {
      await source.create(recursive: true);
      await showReceived(source.path);
      return;
    }

    final recent = <FileSystemEntity>[];
    if (await source.exists()) {
      await for (final item in source.list(followLinks: false)) {
        final name = p.basename(item.path);
        if (item is Link ||
            name.startsWith('.nearwire-part-') ||
            _publishing.any((transfer) => transfer.savedTo == item.path)) {
          continue;
        }
        recent.add(item);
      }
    }
    recent.sort((a, b) => a.path.compareTo(b.path));
    if (!mounted) return;
    final location = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Received'),
        content: SizedBox(
          width: 420,
          child: recent.isEmpty
              ? Text(
                  _receiveFolder == null
                      ? 'Files saved in Nearwire will appear here.'
                      : 'Transfers are saved to $_receiveFolder. Files that still need to be saved appear here.',
                )
              : SizedBox(
                  height: min(440.0, recent.length * 66.0),
                  child: ListView(
                    children: [
                      for (final item in recent)
                        ListTile(
                          leading: Icon(
                            item is Directory
                                ? Icons.folder_open_outlined
                                : Icons.insert_drive_file_outlined,
                          ),
                          title: Text(
                            p.basename(item.path).startsWith('.nearwire-ready-')
                                ? 'Transfer to recover'
                                : p.basename(item.path),
                          ),
                          subtitle: const Text('Save to a folder'),
                          onTap: () => Navigator.pop(context, item.path),
                        ),
                    ],
                  ),
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Done'),
          ),
        ],
      ),
    );
    if (mounted && location != null) await _showReceived(location);
  });
}

const _emphasis = TextStyle(fontWeight: FontWeight.w600, fontSize: 15);

String _formatPin(String pin) =>
    RegExp(r'.{4}')
        .allMatches(pin)
        .map((group) => group[0]!.toUpperCase())
        .join(' ');

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({
    required this.title,
    required this.icon,
    required this.child,
  });

  final String title;
  final IconData icon;
  final Widget child;

  @override
  Widget build(BuildContext context) => _Panel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(icon, color: context.colors.primary, size: 19),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                title,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          ],
        ),
        const SizedBox(height: 13),
        child,
      ],
    ),
  );
}

class _Panel extends StatelessWidget {
  const _Panel({required this.child, this.highlighted = false});

  final Widget child;

  final bool highlighted;

  @override
  Widget build(BuildContext context) => Material(
    color: context.colors.surface,
    shape: RoundedRectangleBorder(
      side: BorderSide(
        color: highlighted
            ? context.colors.primary.withValues(alpha: .65)
            : context.colors.outline,
      ),
      borderRadius: BorderRadius.circular(17),
    ),
    clipBehavior: Clip.antiAlias,
    child: Padding(padding: const EdgeInsets.all(16), child: child),
  );
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.icon, this.title);

  final IconData icon;

  final String title;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(icon, color: context.colors.primary, size: 21),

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

    style: TextStyle(
      color: context.colors.primary,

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
                  color: context.colors.primary.withValues(alpha: .86),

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
