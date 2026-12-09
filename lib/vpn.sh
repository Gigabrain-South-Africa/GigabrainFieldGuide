# shellcheck shell=bash
# GigaFrost admin VPN (WireGuard): add / list / remove people, share a connection.
# Used by:  sudo ./gigafrost vpn add <name> | list | remove <name> | show <name> | share <name>
#
# Each person gets: a .conf file (laptops), a QR code (phones: WireGuard app -> + -> Scan from QR),
# and, with `share`, a one-time download link that expires after first use or 24 hours.
# The VPN is split-tunnel: only traffic to the server's VPN range goes through it.

WG_IF=${WG_IF:-wg-gf}
WG_DIR=/etc/gigafrost/vpn
WG_CONF=/etc/wireguard/$WG_IF.conf
WG_NET=${GF_VPN_NET:-10.66.0}          # /24; server is .1, people from .2
WG_PORT=${GF_VPN_PORT:-51820}

vpn_endpoint() { echo "${GF_PUBLIC_IP:?GF_PUBLIC_IP not set: run sudo ./gigafrost setup vpn}:$WG_PORT"; }
vpn_server_pub() { wg pubkey < /etc/wireguard/$WG_IF.key; }
vpn_valid_name() { [[ $1 =~ ^[a-z0-9][a-z0-9_-]{0,31}$ ]] || die "Use a short name with lower-case letters, digits, - or _ (e.g. lean-laptop)."; }
vpn_next_ip() {
  local i; for i in $(seq 2 254); do
    grep -q "AllowedIPs = $WG_NET.$i/32" "$WG_CONF" || { echo "$WG_NET.$i"; return 0; }
  done; die "The VPN is full (253 people)."
}

vpn_add() {
  local name=$1 key pub ip f
  vpn_valid_name "$name"
  f=$WG_DIR/clients/$name.conf
  [[ -f $f ]] && die "'$name' already has VPN access. See it with: sudo ./gigafrost vpn show $name"
  key=$(wg genkey); pub=$(wg pubkey <<<"$key"); ip=$(vpn_next_ip)
  # Live peer, then persisted (wg-quick reads the [Peer] blocks at boot).
  run wg set "$WG_IF" peer "$pub" allowed-ips "$ip/32"
  printf '\n# person: %s  added: %s\n[Peer]\nPublicKey = %s\nAllowedIPs = %s/32\n' "$name" "$(date -u +%F)" "$pub" "$ip" >> "$WG_CONF"
  umask 077
  cat > "$f" <<EOF
# Giga Frost admin VPN for: $name
[Interface]
PrivateKey = $key
Address = $ip/32
MTU = 1380

[Peer]
PublicKey = $(vpn_server_pub)
Endpoint = $(vpn_endpoint)
AllowedIPs = $WG_NET.0/24
PersistentKeepalive = 25
EOF
  head1 "VPN access created for $name ($ip)"
  [[ -n ${GF_VPN_QUIET_ADD-} ]] || vpn_show "$name"
}

vpn_show() {  # vpn_show NAME [--qr]
  local f=$WG_DIR/clients/$1.conf
  [[ -f $f ]] || die "No VPN access called '$1'. See who has access: sudo gigafrost vpn list"
  head1 "Your VPN file ($1)"
  info "1. Install the WireGuard app on your laptop: https://www.wireguard.com/install"
  info "2. In the app choose 'Add Empty Tunnel' (Mac: the + at the bottom left; Windows: the arrow next to 'Add Tunnel')."
  info "   Delete the text the app puts there, then paste ALL the text between the two dashed lines below. Give it a name, Save."
  info "3. Click Activate. Then come back to this window."
  sleep 0.5   # let the step log catch up: the file goes straight to the screen, never into a log (it holds a private key)
  if { printf -- '\n----- copy from the next line -----\n'; cat "$f"; printf -- '----- copy up to the line above -----\n\n'; } >/dev/tty 2>/dev/null; then
    info "Keep that text private: it is your key to the VPN. Lost it? Show it again any time: sudo gigafrost vpn show $1"
  else
    info "Show the file on a terminal with: sudo gigafrost vpn show $1"
  fi
  info "On a phone instead: sudo gigafrost vpn show $1 --qr   (then 'Scan from QR code' in the WireGuard app)."
  [[ ${2-} == --qr ]] && qrencode -t ansiutf8 < "$f" >/dev/tty
  return 0
}

vpn_list() {
  head1 "People with VPN access"
  local f name ip hs
  for f in "$WG_DIR"/clients/*.conf; do
    [[ -e $f ]] || { info "Nobody yet. Add someone: sudo ./gigafrost vpn add <name>"; return; }
    name=$(basename "$f" .conf); ip=$(sed -n 's/^Address = \(.*\)\/32/\1/p' "$f")
    pub=$(grep -B3 "AllowedIPs = $ip/32" "$WG_CONF" | sed -n 's/^PublicKey = //p' || true)
    hs=$(wg show "$WG_IF" latest-handshakes | awk -v p="$pub" '$1==p{print $2}' || true)
    if [[ -n $hs && $hs != 0 ]]; then hs="last seen $(( ($(date +%s)-hs)/60 )) min ago"; else hs="never connected"; fi
    printf '  %-20s %-12s %s\n' "$name" "$ip" "$hs"
  done
}

vpn_remove() {
  local name=$1 f=$WG_DIR/clients/$1.conf ip pub
  [[ -f $f ]] || die "No VPN access called '$name'."
  ip=$(sed -n 's/^Address = \(.*\)\/32/\1/p' "$f")
  pub=$(grep -B3 "AllowedIPs = $ip/32" "$WG_CONF" | sed -n 's/^PublicKey = //p' || true)
  run wg set "$WG_IF" peer "$pub" remove
  python3 - "$WG_CONF" "$pub" <<'PY'
import re, sys
p, pub = sys.argv[1], sys.argv[2]; t = open(p).read()
t = re.sub(r'\n# person: [^\n]*\n\[Peer\]\nPublicKey = ' + re.escape(pub) + r'\nAllowedIPs = [^\n]*\n', '\n', t)
open(p, 'w').write(t)
PY
  rm -f "$f" "$WG_DIR"/invites/*."$name" 2>/dev/null || true
  info "Removed VPN access for $name."
}

# One-time share link: served by the gateway's HTTPS proxy at /vpn-invite/<token>.
# The token is random (128 bit), the file is deleted after the first download, and an
# unused link expires after 24 hours (checked by the proxy's invite handler).
vpn_share() {
  local name=$1 f=$WG_DIR/clients/$1.conf tok
  [[ -f $f ]] || die "No VPN access called '$name'. Add it first: sudo ./gigafrost vpn add $name"
  [[ ${GF_HTTPS-} == yes && -n ${GF_API_URL-} ]] || die "Share links need a public address (step 8 answered yes: sudo ./gigafrost setup https). Use the QR code or the file instead: sudo ./gigafrost vpn show $name"
  install -d -m 700 "$WG_DIR/invites"
  tok=$(openssl rand -hex 16)
  install -m 600 "$f" "$WG_DIR/invites/$tok.$name"
  date -u -d '+24 hours' +%s > "$WG_DIR/invites/$tok.expires"
  head1 "One-time link for $name (works once, expires in 24 hours)"
  info "${GF_API_URL%/}/vpn-invite/$tok"
  info "Send it privately (not in a group chat). Opening it downloads $name.conf; import that into WireGuard."
}

# True if any person has completed a WireGuard handshake in the last 3 minutes.
# Is anyone logged in over SSH through the VPN right now?
vpn_ssh_seen() { ss -Htn state established '( sport = :22 )' 2>/dev/null | grep -q " ${WG_NET//./\\.}\.[0-9]*:"; }

vpn_any_handshake() {
  local now; now=$(date +%s)
  wg show "$WG_IF" latest-handshakes 2>/dev/null | awk -v n="$now" '$2>0 && n-$2<180 {f=1} END{exit !f}'
}
