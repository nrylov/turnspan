# Turnspan Companion

The companion for Android, iOS, Linux, and Windows connects to an existing Turnspan installation on your Mac over SSH. It lists sessions by provider and account, shows subscription usage and conversation activity, and sends follow-ups when the provider exposes that capability. The agents keep running on the Mac and use its existing provider profiles.

Search sessions by title, project, or account, or use the filters beside search. Saved sessions and conversations with unsent drafts appear at the top. Drafts stay available while Turnspan is running, including when you leave a conversation. If delivery was unconfirmed, check the conversation before retrying.

## Start a conversation

With Turnspan 0.24 or newer on the Mac, choose **New conversation** in the Sessions toolbar. Select a signed-in account and send your first message. Use the command button or type `/` to see prompts and native command suggestions for that provider. Commands marked **Copy for provider** run in the provider interface.

## Pair a phone

1. Connect the Mac and phone to the same Tailscale network. On the Mac, enable **System Settings → General → Sharing → Remote Login** and allow your Mac user.
2. In Turnspan 0.23 or later, click the phone icon in the toolbar and choose **Show pairing code**. Turnspan fills in the Mac’s Tailscale address when it can detect it.
3. In Turnspan Mobile 0.3 or later, tap **Pair a Mac → Scan pairing code** and scan the code shown on the Mac.
4. Check that the fingerprint ending matches on both devices, then click **Approve phone** on the Mac. The phone connects automatically.

The code expires after five minutes. To revoke a paired phone, remove its matching `turnspan-paired-phone` public key from the Mac user’s `~/.ssh/authorized_keys`.

## Connect from Linux or Windows

Download the x64 companion for your platform from [Releases](https://github.com/nrylov/turnspan/releases) and extract the entire archive. On Windows, launch `Turnspan/turnspan.exe` with the x64 Microsoft Visual C++ runtime installed. On Linux, run `Turnspan/turnspan` from a graphical session. The Linux build targets Ubuntu 24.04 with GTK 3, libsecret, the `gdbus` utility, and an unlocked Secret Service keyring.

Connect through Tailscale and select **Pair a Mac**. The desktop builds show the manual setup form immediately.

### Manual setup

Use **Manual setup** on a phone if you cannot scan the code or are using an older Mac build. The same steps apply to the desktop companion.

1. Ensure Remote Login is enabled and reachable over Tailscale.
2. Install a mobile-capable Turnspan helper at `~/.local/bin/turnspan` on the Mac. The helper in Turnspan 0.17 or newer includes the `mobile-host` command.
3. On the Mac, run `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`. In **Pair a Mac**, enter the Mac’s Tailscale DNS name or IPv4 address, its local username, and the fingerprint displayed by that command.
4. Tap **Copy restricted public key** and append the complete line to the Mac user’s `~/.ssh/authorized_keys`. Keep its `restrict,command="…"` options. Keep entries for your other devices in place.
5. Tap **Connect**. Remove the phone’s public key line from `authorized_keys` to revoke its access.

The app uses the platform’s secure storage for its private key. Linux requires an available Secret Service keyring. SSH verifies the Mac’s pinned host key before authenticating. The forced command supports session discovery, activity, usage, and provider-supported replies. Session ownership is resolved on the Mac. The phone cannot use this command to pass an arbitrary account, run shell commands, or change the Mac’s settings.

## Development

This shared Flutter app contains Android, iOS, Linux, and Windows targets. From `mobile`, run `flutter pub get`, `flutter analyze`, and `flutter test`. The Mobile GitHub Actions workflow builds a debug-signed Android APK for CI. Published previews starting with 0.2.0 use the dedicated Turnspan preview key. Upgrading from the debug-signed 0.1.0 preview requires reinstalling the app and pairing again.

## iPhone and TestFlight

CI builds the Xcode simulator app and verifies that the release build compiles for ARM64 iPhones. The simulator archive runs in Xcode Simulator. The device build needs signing and provisioning before it can be installed.

To run on a registered iPhone, open `ios/Runner.xcworkspace` in full Xcode, select your team under **Signing & Capabilities**, and run on the connected phone. The project uses bundle ID `io.github.nrylov.turnspanMobile`. To distribute with TestFlight, register the bundle in App Store Connect and archive with `flutter build ipa --release` using that team’s distribution signing. [Flutter’s iOS release guide](https://docs.flutter.dev/deployment/ios)
