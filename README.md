# Nearwire

Nearwire sends files and folders directly between Android, Windows, and Linux over the local network.

## Install

Download the file for your device from [Releases](../../releases).

| Platform | Download | Open |
| --- | --- | --- |
| Android | `Nearwire-Android.apk` | Install the APK on your phone. |
| Windows x64 | `Nearwire-Windows-x64.zip` | Extract the ZIP and run `nearwire.exe`. |
| Linux x64 | `Nearwire-Linux-x64.tar.gz` | Extract the archive and run `./nearwire` on a desktop with GTK 3 and `xdg-utils`. |

Keep the full extracted directory together. Each release provides `SHA256SUMS.txt`.

## Send from your phone to your PC

1. Open Nearwire on both devices. Join the same Wi-Fi or connect the PC to the same router by Ethernet.
2. On the PC, select **Show QR**. On Android, select **Scan QR** and scan the PC screen. Approve the pairing on the PC. You can also turn on **Nearby devices** on both devices, select the PC on the phone, and approve when both screens show the same six-digit code.
3. On Android, tap **Files** or **Folder**, select what to send, and tap **Send**. Accept the transfer on the PC.
4. On the PC, click **Open saved folder**. The default destination is **Downloads → Nearwire**, and **Change** lets you pick another location.

Windows and Linux support dragging files and folders into the send panel. A phone receiving files can use **Save to folder** after the transfer to export them from Nearwire to a folder it can access.

If Windows asks about firewall access, allow Nearwire on your **private** network. If the devices can reach each other but discovery is unavailable, use QR pairing. Guest Wi-Fi and VPNs can block direct device-to-device connections.

## Build

The release workflow pins Flutter to 3.50.1. Use the Android SDK and JDK 21 for Android, Visual Studio's **Desktop development with C++** workload for Windows, or Clang, CMake, Ninja, pkg-config, GTK 3 development headers, and liblzma development headers for Linux.

~~~powershell
flutter pub get --enforce-lockfile
flutter analyze
flutter test
flutter build windows --release
flutter build apk --release
flutter build linux --release
~~~

Run the build command for your target platform on a supported host.

## Publish a release

Publish a GitHub Release for a tag that points to a commit containing `.github/workflows/release.yml`. Publishing starts all three builds. After they pass, the workflow attaches the packages and checksums to that release. Leave GitHub's immutable releases setting disabled so the workflow can attach assets after publication.

For upgrade-compatible Android releases, set the repository Actions secrets `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, and `ANDROID_KEY_PASSWORD`. Use the same signing key for future versions and increase the Android build number in `pubspec.yaml`. Without these secrets, the workflow signs with the runner's debug key. To switch signing keys, export any received files before uninstalling the previous build.

## Transfer behavior

UDP broadcasts advertise discoverable devices only when the switch is on. Pairing uses a QR invite with a certificate fingerprint and a one-time secret, or nearby discovery with a six-digit confirmation code tied to both devices' certificates. Transfers use TLS over TCP, require receiver approval, and stream files directly from the selected storage. The receiver publishes the completed folder after every byte arrives. Interrupted uploads get cleaned up and can be retried from the beginning.

Pairing lasts while both apps stay open. Keep Nearwire in the foreground on Android during a transfer.

## License

[MIT](LICENSE)
