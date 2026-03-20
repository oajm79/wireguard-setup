#!/usr/bin/env bash
# =============================================================================
#  WireGuard VPN Setup — remove-peer.sh
#  Revoke a client peer's access
# =============================================================================
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

success() { echo -e "${GREEN}[OK]${NC}    $*"; }
die()     { echo -e "${RED}[ERROR]${NC} $*" >&2; exit 1; }

[[ $EUID -ne 0 ]] && die "Run as root: sudo bash remove-peer.sh"

WG_CONF="/etc/wireguard/wg0.conf"
[[ ! -f "$WG_CONF" ]] && die "wg0.conf not found. Run setup.sh first."

# ── List current peers ────────────────────────────────────────────────────────
echo -e "${BOLD}${CYAN}── Remove WireGuard Peer ───────────────────────${NC}"
echo ""

PEERS=$(grep "^# Peer:" "$WG_CONF" | sed 's/^# Peer: //')
if [[ -z "$PEERS" ]]; then
    die "No peers found in wg0.conf."
fi

echo -e "${BOLD}Current peers:${NC}"
while IFS= read -r peer; do
    IP=$(grep -A3 "# Peer: ${peer}" "$WG_CONF" | grep "AllowedIPs" | awk '{print $3}')
    printf "  %-20s  %s\n" "$peer" "${IP:-unknown IP}"
done <<< "$PEERS"
echo ""

read -rp "Peer name to remove: " PEER_NAME
[[ -z "$PEER_NAME" ]] && exit 0

# Confirm
echo -e "${YELLOW}This will revoke access for '${PEER_NAME}'. Continue? [y/N]${NC}"
read -r CONFIRM
[[ "${CONFIRM,,}" != "y" ]] && { echo "Aborted."; exit 0; }

# ── Remove peer block from wg0.conf ──────────────────────────────────────────
python3 - "$PEER_NAME" "$WG_CONF" <<'PYEOF'
import sys, re

name = sys.argv[1]
path = sys.argv[2]

with open(path, 'r') as f:
    content = f.read()

# Match the peer block: from "# Peer: NAME\n" to the next blank line after [Peer] block
pattern = rf'\n# Peer: {re.escape(name)}\n\[Peer\][^\[]*'
new_content = re.sub(pattern, '', content)

if new_content == content:
    print(f"Peer '{name}' not found in wg0.conf.", file=sys.stderr)
    sys.exit(1)

with open(path, 'w') as f:
    f.write(new_content)

print(f"Peer '{name}' removed from wg0.conf.")
PYEOF

# ── Hot-reload WireGuard ──────────────────────────────────────────────────────
if systemctl is-active --quiet wg-quick@wg0; then
    wg syncconf wg0 <(wg-quick strip wg0)
    success "WireGuard reloaded. Peer '${PEER_NAME}' is now disconnected."
fi

# ── Remove client config ──────────────────────────────────────────────────────
CLIENT_CONF="/etc/wireguard/clients/${PEER_NAME}.conf"
if [[ -f "$CLIENT_CONF" ]]; then
    rm "$CLIENT_CONF"
    success "Client config deleted: ${CLIENT_CONF}"
fi

success "Done. '${PEER_NAME}' has been revoked."
