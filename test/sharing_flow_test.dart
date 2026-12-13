import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart'
    show Divider, Icons, OutlinedButton, Theme, ThemeMode;
import 'package:nearwire/app_preferences.dart';
import 'package:nearwire/private_store.dart';
import 'package:nearwire/transfer_files.dart';
import 'package:path/path.dart' as p;
import 'package:flutter_test/flutter_test.dart';
import 'package:nearwire/main.dart';
import 'package:nearwire/wire.dart';
import 'package:nearwire/window_bar.dart';

class _LiveSockets extends HttpOverrides {}

void main() {
  test('setup and theme preferences survive a reload', () async {
    final directory = await Directory.systemTemp.createTemp('nearwire-setup-');
    addTearDown(() => directory.delete(recursive: true));
    final store = PrivateStore(directory);
    final preferences = AppPreferences(store);
    await preferences.load();
    expect(preferences.setupComplete, isFalse);
    expect(preferences.theme, ThemeMode.system);
    expect(validDeviceName('  '), isFalse);
    expect(validDeviceName('Bad\nName'), isFalse);

    await preferences.save(deviceName: 'My Galaxy', setupComplete: true);
    await preferences.save(theme: ThemeMode.dark);
    final reloaded = AppPreferences(store);
    await reloaded.load();
    expect(reloaded.theme, ThemeMode.dark);
    expect(reloaded.deviceName, 'My Galaxy');
    expect(reloaded.setupComplete, isTrue);
  });

  testWidgets('chooses a paired device before opening the send surface', (
    tester,
  ) async {
    final pc = Wire(
      name: 'Studio PC',
      platform: 'Windows',
      destination: Directory('Unused'),
    );
    final phone = Wire(
      name: 'Galaxy',
      platform: 'Android',
      destination: Directory('Unused'),
    );
    addTearDown(pc.dispose);
    addTearDown(phone.dispose);
    await tester.runAsync(
      () => HttpOverrides.runWithHttpOverrides(() async {
        await Future.wait([
          pc.start(bindAddress: InternetAddress.loopbackIPv4),
          phone.start(bindAddress: InternetAddress.loopbackIPv4),
        ]);
        void approve() => pc.approval?.answer(true);
        pc.addListener(approve);
        final invite = await pc.openInvite();
        await phone.pair(invite.device, inviteKey: invite.key);
        pc.removeListener(approve);
      }, _LiveSockets()),
    );

    for (final size in [const Size(1024, 720), const Size(360, 740)]) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      await tester.pumpWidget(NearwireApp(key: ValueKey(size), preview: pc));
      await tester.pumpAndSettle();
      expect(find.text('Choose a device'), findsOneWidget);
      expect(find.text('Choose files'), findsNothing);

      await tester.tap(find.text('Galaxy'));
      await tester.pumpAndSettle();
      expect(find.text('Send to Galaxy'), findsOneWidget);
      expect(find.text('Choose files'), findsOneWidget);
      expect(find.text('Choose folder'), findsOneWidget);
      expect(find.text('Nearby discovery'), findsNothing);

      await tester.tap(find.byTooltip('Choose another device'));
      await tester.pumpAndSettle();
      expect(find.text('Choose a device'), findsOneWidget);
      expect(find.text('Galaxy'), findsOneWidget);
    }
    await tester.pumpWidget(const SizedBox());
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  testWidgets(
    'settings switch theme and return to device selection on mobile',
    (tester) async {
      final pc = Wire(
        name: 'Studio PC',
        platform: 'Windows',
        destination: Directory('Unused'),
      );
      addTearDown(pc.dispose);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 640);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.runAsync(
        () => pc.start(bindAddress: InternetAddress.loopbackIPv4),
      );
      await tester.pumpWidget(NearwireApp(preview: pc));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Nearwire settings'));
      await tester.pumpAndSettle();
      expect(find.text('Theme'), findsOneWidget);
      Finder selectedMark(String theme) => find.descendant(
        of: find.ancestor(
          of: find.text(theme),
          matching: find.byType(OutlinedButton),
        ),
        matching: find.byIcon(Icons.check_rounded),
      );
      expect(selectedMark('System'), findsOneWidget);

      await tester.tap(find.text('Dark'));
      await tester.pumpAndSettle();
      expect(
        Theme.of(tester.element(find.text('Theme'))).brightness,
        Brightness.dark,
      );
      expect(selectedMark('Dark'), findsOneWidget);
      expect(selectedMark('System'), findsNothing);
      await tester.tap(find.text('Light'));
      await tester.pumpAndSettle();
      expect(selectedMark('Light'), findsOneWidget);
      expect(selectedMark('Dark'), findsNothing);
      expect(
        Theme.of(tester.element(find.text('Theme'))).brightness,
        Brightness.light,
      );

      await tester.scrollUntilVisible(
        find.text('Receive folder'),
        110,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Receive folder').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('Back to sharing'));
      await tester.pumpAndSettle();
      expect(find.text('Choose a device'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('Windows puts Settings and Back inside the custom title bar', (
    tester,
  ) async {
    final pc = Wire(
      name: 'Studio PC',
      platform: 'Windows',
      destination: Directory('Downloads/Nearwire'),
    );
    addTearDown(pc.dispose);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('window_manager');
    messenger.setMockMethodCallHandler(channel, (_) async => false);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.runAsync(
      () => pc.start(bindAddress: InternetAddress.loopbackIPv4),
    );
    await tester.pumpWidget(NearwireApp(preview: pc, customChrome: true));
    await tester.pumpAndSettle();
    final windowBar = find.byType(NearwireWindowBar);
    expect(find.text('Share'), findsNothing);
    expect(
      find.descendant(
        of: windowBar,
        matching: find.byTooltip('Nearwire settings'),
      ),
      findsOneWidget,
    );
    expect(
      tester.getSize(find.byType(Divider).first).width,
      tester.getSize(windowBar).width,
    );
    await tester.tap(find.byTooltip('Transfers'));
    await tester.pumpAndSettle();
    final drawer = find.byKey(const ValueKey('transfer-drawer'));
    expect(drawer, findsOneWidget);
    expect(find.text('No transfers yet.'), findsOneWidget);
    expect(tester.getTopRight(drawer).dx, tester.getTopRight(windowBar).dx);
    await tester.tap(find.byTooltip('Close transfer drawer'));
    await tester.pumpAndSettle();
    expect(drawer, findsNothing);

    await tester.tap(find.byTooltip('Nearwire settings'));
    await tester.pumpAndSettle();

    final bar = find.byType(NearwireWindowBar);
    expect(find.text('Settings'), findsOneWidget);
    expect(
      find.descendant(of: bar, matching: find.text('Settings')),
      findsOneWidget,
    );
    final back = find.descendant(
      of: bar,
      matching: find.byTooltip('Back to sharing'),
    );
    expect(back, findsOneWidget);
    expect(find.text('Theme').hitTestable(), findsOneWidget);
    expect(find.text('Receive folder').hitTestable(), findsOneWidget);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.text('Choose a device'), findsOneWidget);
    expect(find.text('Settings'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('offers Approve to and resolves a duplicate before saving', (
    tester,
  ) async {
    late Directory temp;
    late Wire pc;
    late Wire phone;
    late Peer target;
    late FileBatch batch;
    await tester.runAsync(
      () => HttpOverrides.runWithHttpOverrides(() async {
        temp = await Directory.systemTemp.createTemp('nearwire-ui-delivery-');
        final destination = await Directory(p.join(temp.path, 'inbox'))
            .create();
        await File(p.join(destination.path, 'archive.rar'))
            .writeAsString('original');
        final source = await File(p.join(temp.path, 'archive.rar'))
            .writeAsString('new');
        batch = FileBatch(await entriesForLocalPaths([source.path]));
        pc = Wire(
          name: 'Studio PC',
          platform: 'Windows',
          destination: destination,
          deferDelivery: true,
        );
        phone = Wire(name: 'Galaxy', platform: 'Android', destination: temp);
        await Future.wait([
          pc.start(bindAddress: InternetAddress.loopbackIPv4),
          phone.start(bindAddress: InternetAddress.loopbackIPv4),
        ]);
        void approve() => pc.approval?.answer(true);
        pc.addListener(approve);
        final invite = await pc.openInvite();
        target = await phone.pair(invite.device, inviteKey: invite.key);
        pc.removeListener(approve);
      }, _LiveSockets()),
    );
    addTearDown(() async {
      pc.dispose();
      phone.dispose();
      await temp.delete(recursive: true);
    });

    await tester.pumpWidget(NearwireApp(preview: pc));
    await tester.pumpAndSettle();
    late Future<void> sending;
    await tester.runAsync(() async {
      sending = HttpOverrides.runWithHttpOverrides(
        () => phone.send(target, batch),
        _LiveSockets(),
      );
      for (var attempt = 0; attempt < 100 && pc.approval == null; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(pc.approval, isNotNull);
    });
    await tester.pumpAndSettle();
    expect(find.text('Approve to…'), findsOneWidget);
    await tester.tap(find.text('Approve'));

    await tester.runAsync(() async {
      await sending;
      for (
        var attempt = 0;
        attempt < 100 && find.text('Rename').evaluate().isEmpty;
        attempt++
      ) {
        await tester.pump(const Duration(milliseconds: 25));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('transfer-drawer')), findsOneWidget);
    expect(find.text('An item already has this name'), findsOneWidget);
    await tester.tap(find.text('Rename'));
    await tester.runAsync(() async {
      for (
        var attempt = 0;
        attempt < 100 && pc.receiving?.publishedTo == null;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(
        await File(p.join(pc.destination.path, 'archive.rar')).readAsString(),
        'original',
      );
      expect(
        await File(p.join(pc.destination.path, 'archive (1).rar'))
            .readAsString(),
        'new',
      );
    });
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('approving a new QR pairing opens its send screen', (
    tester,
  ) async {
    final pc = Wire(
      name: 'Studio PC',
      platform: 'Windows',
      destination: Directory('Unused'),
    );
    final phone = Wire(
      name: 'Galaxy',
      platform: 'Android',
      destination: Directory('Unused'),
    );
    addTearDown(pc.dispose);
    addTearDown(phone.dispose);
    await tester.runAsync(
      () => Future.wait([
        pc.start(bindAddress: InternetAddress.loopbackIPv4),
        phone.start(bindAddress: InternetAddress.loopbackIPv4),
      ]),
    );
    await tester.pumpWidget(NearwireApp(preview: pc));
    await tester.pumpAndSettle();
    expect(find.text('Choose a device'), findsOneWidget);

    late Future<Peer> pairing;
    await tester.runAsync(() async {
      final invite = await pc.openInvite();
      pairing = HttpOverrides.runWithHttpOverrides(
        () => phone.pair(invite.device, inviteKey: invite.key),
        _LiveSockets(),
      );
      for (var attempt = 0; attempt < 100 && pc.approval == null; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(pc.approval, isNotNull);
    });

    await tester.pumpAndSettle();
    await tester.tap(find.text('Approve pairing'));
    await tester.runAsync(() async {
      await pairing;
    });
    await tester.pumpAndSettle();
    expect(find.text('Send to Galaxy'), findsOneWidget);
    expect(find.text('Choose files'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
