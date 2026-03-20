#!/usr/bin/env bash
# =============================================================================
#  WireGuard VPN Setup — add-peer.sh
#  Add a new client peer and generate its config + QR code
# =============================================================================
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

info()    { echo -e "${CYAN}[INFO]${NC}  $*"; }
success() { echo -e "${GREEN}[OK]${NC}    $*"; }
die()     { echo -e "${RED}[ERROR]${NC} $*" >&2; exit 1; }

[[ $EUID -ne 0 ]] && die "Run as root: sudo bash add-peer.sh"

ENV_FILE="/etc/wireguard/setup.env"
[[ ! -f "$ENV_FILE" ]] && die "setup.env not found. Run setup.sh first."
# shellcheck source=/dev/null
source "$ENV_FILE"

echo -e "${BOLD}${CYAN}── Add WireGuard Peer ──────────────────────────${NC}"

read -rp "  Client name (e.g. laptop, phone, tablet): " PEER_NAME
[[ -z "$PEER_NAME" ]] && die "Client name is required."
# Sanitize: only allow alphanumeric, dash, underscore
PEER_NAME=$(echo "$PEER_NAME" | tr -cd '[:alnum:]_-')
[[ -z "$PEER_NAME" ]] && die "Invalid client name."

# ── Find next available IP ────────────────────────────────────────────────────
LAST_OCTET=2
while grep -q "AllowedIPs = ${VPN_BASE}.${LAST_OCTET}/32" /etc/wireguard/wg0.conf 2>/dev/null; do
    ((LAST_OCTET++))
    [[ $LAST_OCTET -gt 254 ]] && die "No more IPs available in subnet ${VPN_SUBNET}."
done
PEER_IP="${VPN_BASE}.${LAST_OCTET}"
info "Assigning IP: ${PEER_IP}"

# ── Generate keys ─────────────────────────────────────────────────────────────
PEER_PRIV=$(wg genkey)
PEER_PUB=$(echo "$PEER_PRIV" | wg pubkey)
PEER_PSK=$(wg genpsk)

# ── Append peer to server wg0.conf ────────────────────────────────────────────
cat >> /etc/wireguard/wg0.conf <<EOF
# Peer: ${PEER_NAME}
[Peer]
PublicKey    = ${PEER_PUB}
PresharedKey = ${PEER_PSK}
AllowedIPs   = ${PEER_IP}/32

EOF
success "Peer added to wg0.conf."

# ── Hot-reload WireGuard (no restart needed) ──────────────────────────────────
if systemctl is-active --quiet wg-quick@wg0; then
    wg syncconf wg0 <(wg-quick strip wg0)
    success "WireGuard reloaded (no downtime)."
fi

# ── Generate client config file ───────────────────────────────────────────────
CLIENTS_DIR="/etc/wireguard/clients"
mkdir -p "$CLIENTS_DIR"
PEER_CONF="${CLIENTS_DIR}/${PEER_NAME}.conf"

cat > "$PEER_CONF" <<EOF
[Interface]
PrivateKey = ${PEER_PRIV}
Address    = ${PEER_IP}/24
DNS        = 1.1.1.1, 8.8.8.8

[Peer]
PublicKey    = ${SERVER_PUB}
PresharedKey = ${PEER_PSK}
Endpoint     = ${SERVER_HOST}:${WG_PORT}
AllowedIPs   = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
EOF
chmod 600 "$PEER_CONF"
success "Client config saved: ${PEER_CONF}"

# ── Show QR code ──────────────────────────────────────────────────────────────
echo ""
if command -v qrencode &>/dev/null; then
    echo -e "${BOLD}Scan with the WireGuard mobile app:${NC}"
    echo ""
    qrencode -t ansiutf8 < "$PEER_CONF"
else
    warn "qrencode not installed. Install with: apt install qrencode"
fi

# ── Show config text ──────────────────────────────────────────────────────────
echo ""
echo -e "${BOLD}Client config (${PEER_NAME}):${NC}"
echo "─────────────────────────────────────────────────"
cat "$PEER_CONF"
echo "─────────────────────────────────────────────────"
echo ""
success "Done. Client '${PEER_NAME}' is ready."
