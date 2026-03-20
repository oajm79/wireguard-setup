#!/usr/bin/env bash
# =============================================================================
#  WireGuard VPN Setup — setup.sh
#  Automated WireGuard server installation for Debian/Ubuntu/Raspberry Pi OS
# =============================================================================
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

info()    { echo -e "${CYAN}[INFO]${NC}  $*"; }
success() { echo -e "${GREEN}[OK]${NC}    $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $*"; }
die()     { echo -e "${RED}[ERROR]${NC} $*" >&2; exit 1; }

[[ $EUID -ne 0 ]] && die "Run as root: sudo bash setup.sh"

command -v apt-get &>/dev/null || die "Only Debian/Ubuntu/Raspberry Pi OS is supported."

echo -e "${BOLD}${BLUE}"
echo "  ╔══════════════════════════════════════════════╗"
echo "  ║        WireGuard VPN Automated Setup         ║"
echo "  ╚══════════════════════════════════════════════╝"
echo -e "${NC}"

# ── Detect defaults ──────────────────────────────────────────────────────────
DEFAULT_IFACE=$(ip route show default 2>/dev/null | awk '/^default/ {print $5}' | head -1)
DEFAULT_IFACE=${DEFAULT_IFACE:-eth0}

# ── Interactive prompts ───────────────────────────────────────────────────────
echo -e "${BOLD}Configuration${NC}"
echo "─────────────────────────────────────────────────"
read -rp "  Network interface      [$DEFAULT_IFACE] : " NET_IFACE
NET_IFACE=${NET_IFACE:-$DEFAULT_IFACE}

read -rp "  VPN subnet             [10.13.13.0/24] : " VPN_SUBNET
VPN_SUBNET=${VPN_SUBNET:-"10.13.13.0/24"}
VPN_BASE="${VPN_SUBNET%.*}"
SERVER_VPN_IP="${VPN_BASE}.1"

read -rp "  WireGuard listen port  [51820]         : " WG_PORT
WG_PORT=${WG_PORT:-51820}

read -rp "  Public IP or hostname (for client configs): " SERVER_HOST
[[ -z "$SERVER_HOST" ]] && die "Public IP/hostname is required."

echo ""

# ── Install packages ──────────────────────────────────────────────────────────
info "Updating package lists and installing WireGuard..."
apt-get update -qq
apt-get install -y wireguard wireguard-tools qrencode iptables &>/dev/null
success "Packages installed."

# ── Generate server keys ──────────────────────────────────────────────────────
info "Generating server key pair..."
mkdir -p /etc/wireguard
chmod 700 /etc/wireguard

SERVER_PRIV=$(wg genkey)
SERVER_PUB=$(echo "$SERVER_PRIV" | wg pubkey)
echo "$SERVER_PRIV" > /etc/wireguard/server_private.key
echo "$SERVER_PUB"  > /etc/wireguard/server_public.key
chmod 600 /etc/wireguard/server_private.key
success "Server public key: $SERVER_PUB"

# ── Create wg0.conf ───────────────────────────────────────────────────────────
info "Creating /etc/wireguard/wg0.conf..."
cat > /etc/wireguard/wg0.conf <<EOF
[Interface]
Address    = ${SERVER_VPN_IP}/24
ListenPort = ${WG_PORT}
PrivateKey = ${SERVER_PRIV}

# NAT: route VPN traffic through the physical interface
PostUp   = iptables -A FORWARD -i wg0 -j ACCEPT; \\
           iptables -A FORWARD -o wg0 -j ACCEPT; \\
           iptables -t nat -A POSTROUTING -o ${NET_IFACE} -j MASQUERADE
PreDown  = iptables -D FORWARD -i wg0 -j ACCEPT; \\
           iptables -D FORWARD -o wg0 -j ACCEPT; \\
           iptables -t nat -D POSTROUTING -o ${NET_IFACE} -j MASQUERADE

EOF
chmod 600 /etc/wireguard/wg0.conf
success "wg0.conf created."

# ── Save setup environment ────────────────────────────────────────────────────
cat > /etc/wireguard/setup.env <<EOF
NET_IFACE=${NET_IFACE}
VPN_SUBNET=${VPN_SUBNET}
VPN_BASE=${VPN_BASE}
SERVER_VPN_IP=${SERVER_VPN_IP}
WG_PORT=${WG_PORT}
SERVER_HOST=${SERVER_HOST}
SERVER_PUB=${SERVER_PUB}
EOF
chmod 600 /etc/wireguard/setup.env

# ── Enable IP forwarding ──────────────────────────────────────────────────────
info "Enabling IP forwarding..."
if ! grep -q "^net.ipv4.ip_forward=1" /etc/sysctl.conf; then
    echo "net.ipv4.ip_forward=1" >> /etc/sysctl.conf
fi
sysctl -w net.ipv4.ip_forward=1 -q
success "IP forwarding enabled."

# ── Configure UFW ─────────────────────────────────────────────────────────────
if command -v ufw &>/dev/null; then
    info "Configuring UFW firewall..."

    # Allow WireGuard port
    ufw allow "${WG_PORT}/udp" comment 'WireGuard VPN' &>/dev/null

    # CRITICAL: UFW's default 'deny (routed)' policy silently drops all
    # VPN-tunnelled packets. These two rules allow traffic in/out on the
    # wg0 interface regardless of the forwarding policy.
    ufw route allow in  on wg0 &>/dev/null
    ufw route allow out on wg0 &>/dev/null

    # Enable default forwarding policy in UFW (needed for NAT)
    UFW_DEFAULT="/etc/default/ufw"
    if grep -q "^DEFAULT_FORWARD_POLICY=\"DROP\"" "$UFW_DEFAULT"; then
        sed -i 's/^DEFAULT_FORWARD_POLICY="DROP"/DEFAULT_FORWARD_POLICY="ACCEPT"/' "$UFW_DEFAULT"
        info "UFW default forward policy set to ACCEPT."
    fi

    # Add NAT rule to UFW before.rules (before *filter block)
    UFW_BEFORE="/etc/ufw/before.rules"
    if ! grep -q "WireGuard NAT" "$UFW_BEFORE"; then
        NATBLOCK="# WireGuard NAT\n*nat\n:POSTROUTING ACCEPT [0:0]\n-A POSTROUTING -s ${VPN_SUBNET} -o ${NET_IFACE} -j MASQUERADE\nCOMMIT\n"
        sed -i "1s|^|${NATBLOCK}\n|" "$UFW_BEFORE"
        info "NAT rule added to UFW before.rules."
    fi

    ufw --force reload &>/dev/null
    success "UFW configured."
else
    warn "UFW not found. Make sure port ${WG_PORT}/udp is open manually."
fi

# ── Configure fail2ban ────────────────────────────────────────────────────────
if command -v fail2ban-client &>/dev/null; then
    info "Updating fail2ban ignoreip for VPN subnet..."
    JAIL_LOCAL="/etc/fail2ban/jail.local"
    if [[ -f "$JAIL_LOCAL" ]]; then
        if ! grep -q "${VPN_BASE}" "$JAIL_LOCAL"; then
            sed -i "/^\[DEFAULT\]/a ignoreip = 127.0.0.1/8 ::1 ${VPN_SUBNET}" "$JAIL_LOCAL"
        fi
    else
        printf '[DEFAULT]\nignoreip = 127.0.0.1/8 ::1 %s\n' "$VPN_SUBNET" > "$JAIL_LOCAL"
    fi
    systemctl reload fail2ban 2>/dev/null || true
    success "fail2ban updated: VPN subnet ${VPN_SUBNET} will not be banned."
fi

# ── Start WireGuard ───────────────────────────────────────────────────────────
info "Enabling and starting wg-quick@wg0..."
systemctl enable wg-quick@wg0 &>/dev/null
systemctl start  wg-quick@wg0

if systemctl is-active --quiet wg-quick@wg0; then
    success "WireGuard is running."
else
    die "WireGuard failed to start. Check: journalctl -u wg-quick@wg0"
fi

# ── Summary ───────────────────────────────────────────────────────────────────
echo ""
echo -e "${BOLD}${GREEN}Setup complete!${NC}"
echo "─────────────────────────────────────────────────"
echo "  Interface  : wg0"
echo "  Server IP  : ${SERVER_VPN_IP} (VPN) / $(hostname -I | awk '{print $1}') (LAN)"
echo "  Public key : ${SERVER_PUB}"
echo "  Port       : ${WG_PORT}/udp"
echo "  Subnet     : ${VPN_SUBNET}"
echo ""

# Offer to add first peer
read -rp "Add your first client now? [Y/n]: " ADD_PEER
if [[ "${ADD_PEER,,}" != "n" ]]; then
    bash "$(dirname "$0")/add-peer.sh"
fi
