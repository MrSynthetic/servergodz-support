# ServerGodz Support

ServerGodz Support is the ServerGodz remote support client: a rebranded build of
[RustDesk](https://github.com/rustdesk/rustdesk) (AGPL-3.0) that is preconfigured
for the ServerGodz server. Customers install it and read out their ID and one-time
password. They never need to type a server address.

## What differs from upstream RustDesk

| Change | Where |
|---|---|
| Server `desk.servergodz.co.uk`, its public key, server/proxy settings hidden, update check off | `servergodz/custom-client.json`, applied by `apply_servergodz_client_config()` in `src/common.rs` (same path as RustDesk's signed `custom.txt`, but compiled in) |
| App name `ServerGodzSupport` internally (no space: Windows service and exe names); "ServerGodz Support" in the UI text | `custom-client.json`, `src/lang.rs` |
| Icons and logo from the ServerGodz brand kit | `servergodz/make-icons.sh` |
| Android label "ServerGodz Support", applicationId `uk.co.servergodz.support` (installs alongside stock RustDesk) | `flutter/android/...` |
| Windows file properties and MSI product name/manufacturer | `flutter/windows/runner/Runner.rc`, `.github/workflows/flutter-build.yml` (Build msi) |
| Linux menu name and link scheme `servergodzsupport://` | `res/*.desktop` |
| CI builds Windows, Linux and Android only (macOS, iOS, Sciter, RISC-V, Flatpak and web jobs disabled) | `.github/workflows/flutter-build.yml` (`if: false`, marked "ServerGodz") |

## Releasing

Actions → **ServerGodz Support release** → Run workflow → tag such as `sg-1.5.3-1`.
A full run takes about 1–2 hours. Files are renamed `ServerGodz-Support-*` and a `SHA256SUMS.txt` is added.

The Android signing key is kept off the repo (Actions secrets `ANDROID_*` plus an offline copy).
Every future APK must be signed with the same key.

## Server

hbbs/hbbr run in pve1 CT 203 (`rustdesk-01`, 10.10.10.203). Ports TCP 21115-21117 and UDP 21116 are forwarded
from 195.201.173.10. The server only accepts clients carrying its key (`-k _`).

## Updating from upstream

`git fetch upstream && git merge upstream/master`, then re-run `servergodz/make-icons.sh` if upstream
changed icons, and check that the `ServerGodz` lines in `flutter-build.yml` survived.

## Managed devices (added 2026-12-03)

- **Connection lock.** A device only accepts a session whose `LoginRequest.sg_controller_proof` is signed by the
  servergodz.co.uk dashboard (Ed25519; public key in `src/servergodz.rs`). Stock RustDesk is refused unless the
  dashboard sets `sg-allow-foreign=Y` for that device. The technician's own copy of this app signs in to the
  dashboard (account icon → Log in, password = pairing code from Admin → Remote support) and fetches a proof
  for each connection.
- **No scam warning.** Only the dashboard can open sessions, so the stock warning is removed.
- **Enrollment.** Personal downloads from the customer portal carry a one-time token: the Android APK has it in
  `assets/sg_enroll.txt` (stamped and re-signed by `servergodz/signer`), and Windows/Linux files are named
  `...-sgenroll-<TOKEN>...`. On first run the device registers with `https://servergodz.co.uk/rd/api/sg/enroll`.
- **Server strings ignored.** `host=...` in exe names and `--config` strings can no longer repoint the client.
- **Signer** (`servergodz/signer`) runs on pve1 CT 203 as `sg-signer.service` (10.10.10.203:8790, only VM 110 may
  call it, HMAC-signed requests). After each release: `sg-signer-fetch <tag>` inside CT 203, then restart.
