# Mr. Mole

<p align="center">
  <img src="assets/mole-logo.svg" alt="Mr. Mole logo" width="620">
</p>

Mr. Mole is a small macOS menu-bar app for starting and stopping SSH local port tunnels.
It is useful for reaching RDP, HTTPS and other TCP services behind a VPS or private network.

## How it works

```text
Windows App -> localhost:3391 -> SSH VPS -> private-server:3389
```

Mr. Mole does not provide a VPN and does not store or generate SSH private keys. It starts the
system `ssh` command and uses the key selected in the connection profile.

## What the user does next

Mr. Mole is the bridge between a local client and a private TCP service. It does not display the
remote desktop itself. After starting a profile, open the client you normally use and enter the
local address from that profile:

- Windows App or Microsoft Remote Desktop: `localhost:3391`
- SSH: `ssh -p 3391 user@localhost`
- HTTPS: `https://localhost:8443`

The local port is chosen by the user and must not already be occupied. The target host and target
port are the address and service port as seen from the VPS, not necessarily the address visible
from the Mac.

## Build

Requirements: macOS 13 or newer and Xcode Command Line Tools.

```bash
swift build -c release
```

To package a menu-bar application:

```bash
chmod +x scripts/build-app.sh
scripts/build-app.sh
open "Mr. Mole.app"
```

To run it during development:

```bash
swift run MrMole
```

## Configure a connection

1. Launch Mr. Mole.
2. Open `Settings...` from the menu-bar icon.
3. Enter the VPS SSH host, SSH user and port.
4. Enter the private target host and target port as seen from the VPS.
5. Choose an SSH private key file.
6. Use the generated local address in Windows App, for example `localhost:3391`.

The menu also provides `Start All` and `Stop All` for managing every configured tunnel at once.
The shortcuts are `Command-A` and `Command-X`.

The local configuration is stored at:

```text
~/Library/Application Support/Mr Mole/profiles.json
```

This file is intentionally ignored by Git. Never publish private keys or real customer
addresses in a repository.

## Security notes

- Mr. Mole uses SSH public-key authentication and does not handle passwords.
- The first connection may ask macOS to confirm the SSH host key in Terminal.
- Use a dedicated VPS account and a restricted SSH key where possible.
- Use `profiles.example.json` as a template; keep real profiles local.

## License

MIT
