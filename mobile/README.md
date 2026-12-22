# Turnspan Mobile

The Android preview connects to an existing Turnspan installation on your Mac over SSH. It lists sessions by provider and account, shows subscription usage and conversation activity, and sends follow-ups when the provider exposes that capability. The agents keep running on the Mac and use its existing provider profiles.

## Pair an Android phone

1. Install the Android preview APK and connect the phone and the Mac to the same Tailscale network. Enable macOS **Remote Login** for your Mac account. Use the Mac’s regular OpenSSH service over the tailnet.
2. Install a mobile-capable Turnspan helper at `~/.local/bin/turnspan` on the Mac. The helper in Turnspan 0.17 or newer includes the `mobile-host` command.
3. On the Mac, run `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`. In **Pair a Mac**, enter the Mac’s Tailscale DNS name or IPv4 address, its local username, and the fingerprint displayed by that command.
4. Tap **Copy restricted public key** and append the complete line to the Mac user’s `~/.ssh/authorized_keys`. Keep its `restrict,command="…"` options. Keep entries for your other devices in place.
5. Tap **Connect**. Remove the phone’s public key line from `authorized_keys` to revoke its access.

The app stores its private key in Android Keystore–backed storage or iOS Keychain. SSH verifies the Mac’s pinned host key before authenticating. The forced command supports session discovery, activity, usage, and provider-supported replies. Session ownership is resolved on the Mac. The phone cannot use this command to pass an arbitrary account, run shell commands, or change the Mac’s settings.

## Development

This shared Flutter app contains Android and iOS targets. From `mobile`, run `flutter pub get`, `flutter analyze`, and `flutter test`. Android preview APKs are built by the Mobile GitHub Actions workflow. A preview build uses a debug signing key and may need a fresh install if the next APK uses a different preview key.

iOS shares the app and pairing implementation. Building for a device requires full Xcode and an Apple development signing identity. TestFlight distribution requires its own provisioning and App Store Connect setup.
