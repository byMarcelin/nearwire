<p align="center">
  <img src="docs/media/nearwire-banner.png" alt="Nearwire. Your files. Your Wi-Fi. Android, Windows, and Linux. By Marcline." width="100%">
</p>

<p align="center">
  <a href="https://bymarcelin.github.io/nearwire/"><strong>Download Nearwire</strong></a>
  · <a href="https://github.com/byMarcelin/nearwire/releases">Releases</a>
  · <a href="LICENSE">MIT License</a>
</p>

I built Nearwire because moving a video from my phone to my PC should take a few taps. It sends files and whole folders straight across your local network. Open it on both devices, scan a QR code, and send.

## A quick look

| Pair and choose a device | Send a folder |
| --- | --- |
| ![Nearwire on Windows with a paired phone](docs/media/nearwire-desktop.png) | ![Nearwire ready to send files or folders to a paired phone](docs/media/nearwire-transfer.png) |

[First-run setup](docs/media/nearwire-setup.png) · [Transfer drawer](docs/media/nearwire-drawer.png) · [Dark settings](docs/media/nearwire-settings.png) · [Light settings](docs/media/nearwire-light.png)

## Get it running

Grab the **APK** for Android, **Setup** for Windows, or the **tar.gz** for Linux from the [download page](https://bymarcelin.github.io/nearwire/). Keep the full desktop bundle together after extracting it. On Linux, run `./nearwire` from a desktop with GTK 3 and `xdg-utils`.

1. Connect both devices to the same router. Ethernet works on your computer too.
2. On your computer, choose **Show QR**. Open Nearwire on Android, scan the code, and approve pairing.
3. Choose your files or a folder and send. On desktop, the default destination is **Downloads → Nearwire**.

Windows Setup installs for the current user. To update, quit Nearwire from the system tray if it’s running and run the newer Setup. Your preferences and received files stay in their existing locations. The portable ZIP is also available.

On Windows and Linux, you can drop files onto the send panel. On Android, choose a receive folder during setup or in **Settings → Receive folder** to save incoming files there automatically. If you use the Nearwire inbox, open the transfer and choose **Save to folder** to export it.

**Approve** uses your receive folder. **Approve to…** lets you save one transfer somewhere else. Files keep their names and folders keep their structure. If a name is already in use, choose **Replace**, **Rename**, or **Skip**.

### Make it yours

- **Nearby discovery** is optional. Turn it on for both devices to pair using the matching code.
- **Trusted devices** can send to you without individual prompts. Open the paired device’s menu and confirm **Trust this device**. This choice applies to incoming files on the device where you turn it on.
- **Background sharing** is optional on Android and Windows. Android shows a notification while it runs. Windows keeps Nearwire in the tray and can launch it when you sign in.
- **Block retries** keep checked data on the receiving device and retry the block that failed. You can resume an interrupted transfer while both apps stay running and the receiver’s four-minute resume window stays open. Install the current Nearwire version on both devices before pairing.

## Contributing

Found a transfer that fails? An [issue](https://github.com/byMarcelin/nearwire/issues/new) with both platforms, the file size, and the transfer message is a great start. Please leave personal files and invite codes out of reports.

Pull requests are welcome. Use Flutter **3.50.1** and run:

```sh
flutter pub get --enforce-lockfile
flutter analyze
flutter test
```

Build your target on a supported host with `flutter build apk --release`, `flutter build windows --release`, or `flutter build linux --release`. Android needs JDK 21 and the Android SDK. Windows needs Visual Studio’s C++ desktop tools. Linux needs Clang, CMake, Ninja, pkg-config, GTK 3 development headers, and liblzma development headers.

Publishing a GitHub Release runs the three app builds and attaches the downloads and checksums. The Windows build produces both a per-user NSIS installer and a portable ZIP. Pages deploys separately from `docs/`. The release workflow can use an Android release key through the four `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, and `ANDROID_KEY_PASSWORD` secrets. Without them, the APK uses the runner’s debug signing key.

## Contributors

- [Marcline](https://github.com/byMarcelin) · Maintainer
- [See everyone who has contributed](https://github.com/byMarcelin/nearwire/graphs/contributors)

<p align="center">Made with love by <a href="https://github.com/byMarcelin"><strong>Marcline</strong></a>. ♥</p>
