import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../app_preferences.dart';
import '../app_theme.dart';
import '../platform_files.dart';
import '../receive_delivery.dart';
import '../receive_files.dart';
import '../transfer_files.dart';
import '../wire.dart';
import 'components.dart';
import 'home_shell.dart';
import 'pairing.dart';
import 'send_view.dart';
import 'settings.dart';
import 'sharing_dialogs.dart';
import 'transfer_drawer.dart';

class NearwireHome extends StatefulWidget {
  const NearwireHome({
    super.key,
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
  State<NearwireHome> createState() => _HomeState();
}

class _HomeState extends State<NearwireHome> with WidgetsBindingObserver {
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
  final _delivery = ReceiveDelivery();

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
    _delivery.queueCompletedTransfer(
      wire,
      resolve: _resolveConflict,
      onFinished: _refreshAfterDelivery,
    );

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
    final busy = wire.busy || _delivery.busy;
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
    final raw = await scanInvite(context);

    if (raw != null && mounted) await _pairInvite(raw);
  }

  Future<void> _paste() async {
    final raw = await pasteInvite(context);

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
    return await showConflictDialog(context, path, multiple: multiple) ??
        rename;
  }

  void _refreshAfterDelivery() {
    if (!mounted) return;
    if (_wire case final wire?) _syncTransferRuntime(wire);
    setState(() {});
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
      final result = await _delivery.exportInboxItem(
        path,
        folder,
        _resolveConflict,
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
    return HomeShell(
      customChrome: widget.customChrome,
      showHeader: showHeader,
      title: title,
      back: back,
      backLabel: backLabel,
      actions: actions,
      content: content,
      canPop:
          !_showTransfers && !_showSettings && peer == null && _invite == null,
      onBackRequested: _onBackRequested,
      onCloseTransfers: _toggleTransfers,
      transferDrawer: wire == null || !_showTransfers
          ? null
          : TransferDrawer(
              wire: wire,
              saving: _saving,
              isPublishing: _delivery.isPublishing,
              onClose: _toggleTransfers,
              onCancel: (transfer) {
                transfer.cancel();
                setState(() {});
              },
              onRetry: () => _run(wire.retrySending),
              onResumeQueue: () => _run(wire.resumeQueue),
              onShowReceived: _showReceived,
            ),
    );
  }

  void _onBackRequested() {
    if (_showTransfers) {
      _toggleTransfers();
    } else if (_showSettings) {
      _closeSettings();
    } else if (_invite != null) {
      unawaited(_toggleQr());
    } else if (_peer != null) {
      _backToDevices();
    }
  }

  Widget _mainContent(Wire? wire, Peer? peer) {
    if (_configuring) {
      return FocusedContent(
        child: OnboardingView(
          nameInput: _nameInput,
          receiveFolder: _receiveFolderView(),
          onStart: _changingSettings ? null : _saveDeviceName,
        ),
      );
    }
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 996),
        child: Column(
          children: [
            Expanded(child: _sharingView(wire, peer)),
            if (wire != null && wire.ready && !_showSettings)
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 0, 22, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'BY MARCLINE',
                        style: TextStyle(
                          color: context.colors.onSurfaceVariant,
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

  Widget _sharingView(Wire? wire, Peer? peer) {
    if (_startupError case final error?) {
      return FocusedContent(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(error, textAlign: TextAlign.center),
            const SizedBox(height: 14),
            FilledButton(onPressed: _start, child: const Text('Try again')),
          ],
        ),
      );
    }
    if (wire == null || !wire.ready) {
      return const Center(child: CircularProgressIndicator());
    }
    if (wire.approval case final prompt?) {
      return FocusedContent(
        child: ApprovalPanel(
          prompt: prompt,
          onApprove: () => _answer(prompt, true),
          onApproveTo: _choosingApprovalFolder
              ? null
              : () => _approveTo(prompt),
          onDecline: () => _answer(prompt, false),
        ),
      );
    }
    if (wire.pairingWith case final name?) {
      return FocusedContent(
        child: PairingProgress(name: name, code: wire.outgoingCode),
      );
    }
    if (_showSettings) return _settingsView(wire);
    if (peer == null) {
      return FocusedContent(
        child: DevicePicker(
          wire: wire,
          invite: _invite,
          onChoosePeer: _choosePeer,
          onPair: _pair,
          onToggleQr: _toggleQr,
          onCopyInvite: _copyInvite,
          onDiscoveryChanged: _discoveryChanging ? null : _toggleDiscovery,
          onScan: _scan,
          onPaste: _paste,
        ),
      );
    }
    return SendView(
      batch: _batch,
      deviceName: peer.device.name,
      picking: _picking,
      sending: wire.sending?.done == false || wire.queued.isNotEmpty,
      onChooseFiles: () => _pick(() => pickEntries(folder: false)),
      onChooseFolder: () => _pick(() => pickEntries(folder: true)),
      onSend: _send,
      onClear: () => setState(() => _batch = null),
      onDrop: (paths) => _pick(() => entriesForLocalPaths(paths)),
    );
  }

  Future<void> _copyInvite(Invite invite) async {
    await Clipboard.setData(ClipboardData(text: invite.encode()));
    if (mounted) _message('Invite copied');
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

  Widget get _nameInput =>
      DeviceNameInput(controller: _nameField, enabled: !_changingSettings);

  Widget _receiveFolderView([Wire? wire]) {
    final disabled =
        _changingSettings || _delivery.busy || (wire?.busy ?? false);
    return ReceiveFolderControl(
      onboarding: wire == null,
      location:
          _receiveFolder ??
          (Platform.isAndroid
              ? 'Nearwire inbox'
              : wire?.destination.path ?? 'Downloads'),
      hasFolder: _receiveFolder != null,
      onChoose: disabled ? null : () => _chooseReceiveFolder(wire),
      onClear: disabled
          ? null
          : () => _changeSetting(() async {
              await clearAndroidReceiveFolder();
              if (!mounted) return;
              setState(() {
                _receiveFolder = null;
                wire?.receiveTarget = null;
              });
            }),
    );
  }

  Widget _settingsView(Wire wire) => SettingsView(
    nameInput: _nameInput,
    receiveFolder: _receiveFolderView(wire),
    fingerprint: wire.keyFingerprint,
    themeMode: widget.preferences.theme,
    backgroundEnabled: _backgroundEnabled,
    launchAtSignIn: _launchAtSignIn,
    onSaveName: _changingSettings ? null : () => _saveDeviceName(wire: wire),
    onCopyFingerprint: () async {
      await Clipboard.setData(ClipboardData(text: wire.keyFingerprint));
      if (mounted) _message('Fingerprint copied.');
    },
    onThemeChanged: _changingSettings
        ? null
        : (mode) => _changeSetting(() => widget.onThemeChanged(mode)),
    onBackgroundChanged: _changingSettings
        ? null
        : (value) => _changeSetting(() async {
            final enabled = await setBackground(value);
            if (!mounted) return;
            setState(() => _backgroundEnabled = enabled);
            _availability();
          }),
    onStartupChanged: _changingSettings
        ? null
        : (value) => _changeSetting(() async {
            final enabled = await setStartup(value);
            if (mounted) setState(() => _launchAtSignIn = enabled);
          }),
    onCheckForUpdates: () => _run(() async {
      await Process.start('rundll32.exe', [
        'url.dll,FileProtocolHandler',
        'https://github.com/byMarcelin/nearwire/releases/latest',
      ], mode: ProcessStartMode.detached);
    }),
  );

  Future<void> _showPeer(Wire wire, Peer peer) => _run(() async {
    final action = await showPeerDialog(context, peer);
    if (!mounted) return;
    if (action == PeerAction.trust) await wire.setTrusted(peer, !peer.trusted);
    if (action == PeerAction.forget) wire.disconnect(peer);
  });

  Future<void> _receivedHistory(Wire wire) => _run(() async {
    final source = wire.destination;
    if (!Platform.isAndroid) {
      await source.create(recursive: true);
      await showReceived(source.path);
      return;
    }

    final recent = await _delivery.inbox(source);
    if (!mounted) return;
    final location = await showReceivedDialog(context, recent, _receiveFolder);
    if (mounted && location != null) await _showReceived(location);
  });
}

String _errorText(Object error) => switch (error) {
  WireError(:final message) => message,

  FormatException(:final message) => message,

  PlatformException(:final message) =>
    message ?? 'The device could not complete that action.',

  SocketException() => 'Check your network connection and firewall.',

  FileSystemException() => 'Check the selected folder and available storage.',

  _ => 'Something went wrong. Try again.',
};
