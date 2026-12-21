# WireGuard VPN Setup

Automated WireGuard VPN server setup for Debian, Ubuntu, and Raspberry Pi OS. Three scripts handle the full lifecycle: install the server, add clients, and revoke access.

---

## What it does

- Installs WireGuard and all dependencies
- Generates server key pair
- Creates `/etc/wireguard/wg0.conf` with proper NAT rules
- Configures UFW firewall (including the often-missed `route allow` rules)
- Updates fail2ban to never ban VPN clients
- Enables IP forwarding
- Starts `wg-quick@wg0` as a systemd service
- Generates client configs and QR codes for mobile

---

## Requirements

- Debian / Ubuntu / Raspberry Pi OS
- Root access (`sudo`)
- A public IP or hostname pointing to the server

---

## Quick start

```bash
git clone https://github.com/oajm79/wireguard-setup.git
cd wireguard-setup
sudo bash setup.sh
```

The script will ask four questions:

| Prompt | Example |
|--------|---------|
| Network interface | `eth0` |
| VPN subnet | `10.13.13.0/24` |
| Listen port | `51820` |
| Public IP / hostname | `vpn.example.com` or `203.0.113.1` |

After that, everything is automatic.

---

## Add a client

```bash
sudo bash add-peer.sh
```

Prompts for a client name, assigns the next available IP, generates keys, appends the peer to `wg0.conf`, hot-reloads WireGuard (no downtime), and prints both the config file and a QR code ready to scan with the WireGuard mobile app.

Client configs are stored in `/etc/wireguard/clients/<name>.conf`.

---

## Remove a client

```bash
sudo bash remove-peer.sh
```

Lists all current peers, confirms before removing, revokes the peer from `wg0.conf`, hot-reloads WireGuard, and deletes the client config file.

---

## Directory structure

```
wireguard-setup/
├── setup.sh            # Server installation (run once)
├── add-peer.sh         # Add a new client
├── remove-peer.sh      # Revoke a client's access
└── configs/
    └── wg0.conf.template   # Reference template (not used by scripts)
```

---

## UFW — the common pitfall

If UFW is enabled with its default `deny (routed)` policy, WireGuard will appear to work (the handshake completes) but no traffic flows through the tunnel. Clients connect but nothing resolves.

The fix is two rules that `setup.sh` applies automatically:

```bash
ufw route allow in  on wg0
ufw route allow out on wg0
```

Without these, packets entering `wg0` are decrypted and then silently dropped before they ever reach the kernel's IP forwarding layer.

---

## fail2ban

If fail2ban is installed, `setup.sh` adds the VPN subnet to `ignoreip` in `/etc/fail2ban/jail.local`. This prevents VPN clients from being banned for repeated SSH connection attempts — which can happen legitimately when a VPN reconnects.

---

## Tested on

- Raspberry Pi OS (bookworm, 64-bit) — Raspberry Pi 4 / Pi 5
- Ubuntu 22.04 LTS
- Debian 12 (bookworm)

---

## Related Write-up

- [WireGuard VPN on Raspberry Pi — Setup, UFW & DDNS Guide](https://oajm.tech/blog/wireguard-vpn.html) — full walkthrough on [oajm.tech](https://oajm.tech/).

## License

MIT
