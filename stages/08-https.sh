#!/usr/bin/env bash
# STEP: https
# TITLE: Address for the API and the admin console
# TIME: ~2 min (VPN only), ~10 min plus getting your certificate (public address)
# WHY: Gives the API and the Giga Frost admin console one HTTPS address. Choose a public web address (for example https://api.example.com) with your own certificate and DNS, or answer no to use a private address that only works over the VPN (https://10.66.0.1, certificate made by this server). In both cases you open the address in a browser and sign in with the admin password from the gateway step. Before changing anything it checks that your address points to this server, that the port is open, that your certificate matches the address, and that your Cloudflare DNS setting (grey or orange cloud) suits your type of certificate.
# Proven on: GigaForge_DevQuadGPU1, ledger steps S7.5-S7.9 (a test address behind Cloudflare, Cloudflare Origin cert, Caddy).
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
source "$GF_ROOT/lib/vpn.sh"
source "$GF_ROOT/lib/gateway.sh"
load_conf; start_log
require_stage vpn
require_stage docker

TLS_DIR=$GF_ETC/tls
GW_PORT=${GF_GATEWAY_PORT:-8080}
INVITE_PORT=${GF_INVITE_PORT:-8099}
PROXY_IMAGE=${GF_PROXY_IMAGE:-ghcr.io/gigabrain-south-africa/giga-frost-proxy:latest}
# The VPN-only address: this server on the WireGuard network, or (own company VPN) its private address.
vpn_address() { if [[ ${GF_VPN_MODE:-1} == 1 ]]; then echo "$WG_NET.1"; else ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p'; fi; }
is_ip() { [[ $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; }
cert_covers() { if is_ip "$2"; then openssl x509 -in "$1" -noout -checkip "$2" | grep -q 'does match'; else openssl x509 -in "$1" -noout -checkhost "$2" | grep -q 'does match'; fi; }

# The proxy image (Caddy + sign-in rate limit): published image, else an image file next to the tool or in /tmp.
get_proxy_image() {
  docker image inspect "$PROXY_IMAGE" >/dev/null 2>&1 && return 0
  run docker pull -q "$PROXY_IMAGE" 2>&1 | sed 's/^/  /' && docker image inspect "$PROXY_IMAGE" >/dev/null 2>&1 && return 0
  local img; img=$(docker images --format '{{.Repository}}:{{.Tag}}' | grep -E 'giga-frost-proxy:[0-9]' | sort -V | tail -1 || true)
  if [[ -n $img ]]; then warn "Could not download the newest proxy image; using $img already on this server."; PROXY_IMAGE=$img; return 0; fi
  local f; f=$(ls -1 "$GF_ROOT"/images/gf-proxy*.tar /tmp/gf-proxy*.tar 2>/dev/null | sort -V | tail -1 || true)
  [[ -n $f ]] || die "The Giga Frost proxy image could not be downloaded ($PROXY_IMAGE). Allow outbound HTTPS to ghcr.io and pkg-containers.githubusercontent.com, or copy gf-proxy-<version>.tar from your Gigabrain contact to /tmp, then run: sudo ./gigafrost setup https"
  run docker load -i "$f"
  img=$(docker images --format '{{.Repository}}:{{.Tag}}' | grep -E 'giga-frost-proxy:' | sort -V | tail -1 || true)
  [[ -n $img ]] || die "The file $f does not contain the Giga Frost proxy image."
  PROXY_IMAGE=$img
}

# Render the tested Caddyfile (gateway/proxy/Caddyfile.example) for SITE, optionally bound to one address.
render_caddyfile() {  # render_caddyfile SITE [BIND_ADDR]
  local site=$1 bind=${2-}
  SITE=$site BIND=$bind GW_PORT=$GW_PORT INVITE_PORT=$INVITE_PORT python3 - "$GF_ROOT/gateway/proxy/Caddyfile.example" <<'PY'
import os, sys
t = open(sys.argv[1]).read()
t = "\n".join(l for l in t.splitlines() if not l.startswith("# ")) + "\n"
site, bind = os.environ["SITE"], os.environ["BIND"]
t = t.replace("https://$HOST:443 {", f"https://{site}:443 {{" + (f"\n\tbind {bind}" if bind else ""))
for k in ("GW_PORT", "INVITE_PORT"): t = t.replace("$" + k, os.environ[k])
assert "$" not in t.replace("{$", ""), "unfilled placeholder"
print(t, end="")
PY
}

# Internal certificate for the VPN-only address: a CA made on this server (kept here) and a server cert for ADDR.
make_internal_cert() {  # make_internal_cert ADDR
  local a=$1 ca=$TLS_DIR/internal-ca
  install -d -m 700 "$TLS_DIR"
  if [[ ! -s $ca.key ]]; then
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 3650 -subj "/CN=Giga Frost private CA ($(hostname))" \
      -keyout "$ca.key" -out "$ca.crt" 2>/dev/null; chmod 600 "$ca.key"; chmod 644 "$ca.crt"
  fi
  if ! { [[ -s $TLS_DIR/api.crt ]] && cert_covers "$TLS_DIR/api.crt" "$a" && openssl x509 -in "$TLS_DIR/api.crt" -noout -checkend $((60*86400)) >/dev/null \
         && openssl verify -CAfile "$ca.crt" "$TLS_DIR/api.crt" >/dev/null 2>&1; }; then
    local csr; csr=$(mktemp)
    openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj "/CN=$a" -keyout "$TLS_DIR/api.key" -out "$csr" 2>/dev/null
    openssl x509 -req -in "$csr" -CA "$ca.crt" -CAkey "$ca.key" -CAcreateserial -days 825 -out "$TLS_DIR/api.crt" \
      -extfile <(printf 'subjectAltName=IP:%s\nextendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\n' "$a") 2>/dev/null
    rm -f "$csr"; chmod 600 "$TLS_DIR/api.key"; chmod 644 "$TLS_DIR/api.crt"
    info "Made a certificate for $a, signed by this server's private CA ($ca.crt)."
  fi
}

# Start (or replace) the proxy with the Caddyfile in $TLS_DIR, after validating it.
start_proxy() {
  docker run --rm -v "$TLS_DIR:/tls:ro" -v "$TLS_DIR/Caddyfile:/etc/caddy/Caddyfile:ro" "$PROXY_IMAGE" \
      caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null 2>&1 \
    || die "Internal error: the generated HTTPS config is invalid. Nothing was started. Report this with: $GF_LOG"
  docker rm -f gigafrost-https >/dev/null 2>&1 || true
  # Host networking so the firewall rules really apply (ports Docker publishes skip ufw).
  run docker run -d --name gigafrost-https --restart unless-stopped --network host \
      -v "$TLS_DIR/Caddyfile:/etc/caddy/Caddyfile:ro" -v "$TLS_DIR:/tls:ro" "$PROXY_IMAGE"
  sleep 3
  record_version giga-frost-proxy "$(docker exec gigafrost-https caddy version | awk '{print $1}')"
}

url_host() { sed -E 's#^https://##; s#[/:].*$##' <<<"$1"; }
cert_issuer() { openssl x509 -in "$1" -noout -issuer 2>/dev/null; }
is_origin_cert() { cert_issuer "$1" | grep -qi 'CloudFlare Origin'; }
is_public_cert() { openssl verify -untrusted "$1" "$1" >/dev/null 2>&1 || openssl verify -CAfile /etc/ssl/certs/ca-certificates.crt -untrusted "$1" "$1" >/dev/null 2>&1; }
cert_key_match() { [[ $(openssl x509 -in "$1" -noout -pubkey 2>/dev/null | sha256sum) == "$(openssl pkey -in "$2" -pubout 2>/dev/null | sha256sum)" ]]; }

# DNS mode for the host, as the internet sees it: grey (points at us), orange (Cloudflare proxy), wrong, none.
dns_mode() {
  local host=$1 ip=$2 a
  a=$(public_dns_a "$host" | head -1 || true)
  if [[ -z $a ]]; then echo none
  elif [[ $a == "$ip" ]]; then echo grey
  elif is_cloudflare_ip "$a"; then echo orange
  else echo "wrong:$a"; fi
}
explain_dns() {  # explain_dns MODE HOST IP
  case $1 in
    none)    echo "$2 does not exist in public DNS yet. Add an A record: name $2, value $3. Then wait a few minutes." ;;
    wrong:*) echo "$2 points to ${1#wrong:}, not to this server ($3). Change its A record to $3." ;;
  esac
}
# The grey/orange rule:
#   Cloudflare Origin certificate -> must be ORANGE (only Cloudflare trusts it).
#   Public certificate            -> GREY (DNS only) or ORANGE both work. GREY is needed if you want
#                                    to reach the server without Cloudflare in between.
dns_matches_cert() {  # dns_matches_cert MODE CERT
  local mode=$1 cert=$2
  if is_origin_cert "$cert"; then [[ $mode == orange ]]; else [[ $mode == grey || $mode == orange ]]; fi
}
dns_advice() {
  local mode=$1 cert=$2 host=$3
  if is_origin_cert "$cert" && [[ $mode == grey ]]; then
    echo "Your certificate is a Cloudflare Origin certificate, which only Cloudflare trusts, but $host is GREY (DNS only)."
    echo "Fix: Cloudflare dashboard > DNS > the record for $host > click the grey cloud so it turns ORANGE (Proxied). Or use a public certificate."
  fi
}

# One-time token served on 443 by a throwaway responder, fetched through the floating IP.
port_check_443() {
  local ip=$1 tok d
  tok=$(openssl rand -hex 8); d=$(mktemp -d)
  mkdir -p "$d/.well-known/gigafrost-check"; echo "$tok" > "$d/.well-known/gigafrost-check/$tok"
  ( cd "$d" && exec python3 -m http.server 443 --bind 0.0.0.0 >/dev/null 2>&1 ) & local pid=$!
  sleep 1.5
  local got; got=$(curl -s -m 6 "http://$ip:443/.well-known/gigafrost-check/$tok" || true)
  kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; rm -rf "$d"
  [[ $got == "$tok" ]]
}

if [[ ${GF_MODE:-run} == run ]]; then
  head1 "Step https · Address for the API and the admin console"
  info "The API and the Giga Frost admin console get one HTTPS address. Two choices:"
  info "  yes = a public web address of yours (e.g. https://api.example.com). You provide the DNS record and a"
  info "        certificate with its private key. Nothing here buys or creates public certificates."
  info "  no  = a private address that only works over the VPN: https://$(vpn_address). This server makes its certificate."
  # Asked once and remembered; "sudo ./gigafrost setup https" asks again so it can be changed later.
  GF_ACCEPT_DEFAULTS=0 ask GF_HTTPS "Set up a public HTTPS address now? Type yes or no" "no" '^([Yy]([Ee][Ss])?|[Nn][Oo]?)$' "Type yes or no."
  case ${GF_HTTPS,,} in y|yes) save_conf GF_HTTPS yes ;; *) save_conf GF_HTTPS no ;; esac
  rm -f "$GF_STATE_DIR/https.skipped"
fi

if [[ ${GF_MODE:-run} == run && $GF_HTTPS != yes ]]; then
  [[ -f $GF_STATE_DIR/https.passed && -f $TLS_DIR/Caddyfile ]] && ! grep -q "^	bind " "$TLS_DIR/Caddyfile" && warn "Switching to the VPN-only address: the public address stops working now."
  ADDR=$(vpn_address); [[ -n $ADDR ]] || die "Could not find this server's VPN address. Run: sudo ./gigafrost verify vpn"
  save_conf GF_API_URL "https://$ADDR"
  [[ ${GF_VPN_MODE:-1} == 1 ]] && ! ip -4 addr show "$WG_IF" 2>/dev/null | grep -q "inet $ADDR/" && die "The VPN ($WG_IF) is not running, so https://$ADDR cannot work. Run: sudo ./gigafrost setup vpn"
  head1 "Installing the private HTTPS address https://$ADDR"
  get_proxy_image
  make_internal_cert "$ADDR"
  render_caddyfile "$ADDR" "$ADDR" > "$TLS_DIR/Caddyfile"
  # Firewall: 443 only from the VPN range; remove any public-address rules from an earlier run.
  while n=$(ufw status numbered | grep -E "gigafrost: HTTPS" | head -1 | sed 's/^\[ *\([0-9]*\)\].*/\1/'); [[ -n $n ]]; do ufw --force delete "$n" >/dev/null; done
  run ufw allow from "${GF_VPN_CIDR:-$WG_NET.0/24}" to any port 443 proto tcp comment 'gigafrost: HTTPS over VPN'
  systemctl disable --now gigafrost-invite >/dev/null 2>&1 || true   # share links need a public address
  start_proxy
  gw_set_public_url "https://$ADDR"
fi

if [[ ${GF_MODE:-run} == run && $GF_HTTPS == yes ]]; then

  ask GF_API_URL "Your API web address, e.g. https://api.example.com" "" '^(https://)?[A-Za-z0-9.-]+\.[A-Za-z]{2,}/?$' "Type a web address like https://api.example.com (no path after the name)."
  # Accept "api.example.com" or a trailing slash; store the normal form https://host
  u=${GF_API_URL%/}; u=${u#https://}; [[ "https://${u,,}" != "$GF_API_URL" ]] && save_conf GF_API_URL "https://${u,,}"
  HOST=$(url_host "$GF_API_URL")
  if [[ -z ${GF_PUBLIC_IP-} ]]; then
    ask GF_PUBLIC_IP "Public (floating) IP address of this server" "" '^[0-9.]+$'
  fi
  is_ipv4 "$GF_PUBLIC_IP" || die "'$GF_PUBLIC_IP' is not an IP address. Fix GF_PUBLIC_IP in $GF_CONF and run this step again."
  info "Address: $GF_API_URL   Server IP: $GF_PUBLIC_IP"

  head1 "Your certificate"
  info "Copy your certificate (full chain) and private key onto this server first, for example from your laptop:"
  info "  scp fullchain.pem privkey.pem <you>@<server>:/tmp/"
  ask GF_TLS_CERT_SRC "Path to the certificate file on this server (PEM, full chain)" "/tmp/fullchain.pem" '^/' "Type the full path, starting with /, e.g. /tmp/fullchain.pem"
  ask GF_TLS_KEY_SRC  "Path to the private key file on this server (PEM)" "/tmp/privkey.pem" '^/' "Type the full path, starting with /, e.g. /tmp/privkey.pem"
  for f in "$GF_TLS_CERT_SRC" "$GF_TLS_KEY_SRC"; do
    [[ -r $f ]] || { sed -i '/^GF_TLS_CERT_SRC=/d;/^GF_TLS_KEY_SRC=/d' "$GF_CONF"; die "Cannot read $f. Copy the file to the server (see above) and run: sudo ./gigafrost setup https"; }
  done
  # A refused file is not remembered: the next run suggests /tmp/fullchain.pem again.
  cert_die() { sed -i '/^GF_TLS_CERT_SRC=/d;/^GF_TLS_KEY_SRC=/d' "$GF_CONF"; die "$@"; }
  openssl x509 -in "$GF_TLS_CERT_SRC" -noout 2>/dev/null || cert_die "$GF_TLS_CERT_SRC is not a PEM certificate. It should start with -----BEGIN CERTIFICATE-----"
  openssl pkey -in "$GF_TLS_KEY_SRC" -noout 2>/dev/null || cert_die "$GF_TLS_KEY_SRC is not a PEM private key (or it has a password; the key must not have one)."
  cert_key_match "$GF_TLS_CERT_SRC" "$GF_TLS_KEY_SRC" || cert_die "The certificate and the private key do not belong together. Check you copied the matching pair."
  openssl x509 -in "$GF_TLS_CERT_SRC" -noout -checkhost "$HOST" | grep -q 'does match' || cert_die "The certificate is not for $HOST. It covers: $(openssl x509 -in "$GF_TLS_CERT_SRC" -noout -ext subjectAltName | tail -n +2 | xargs)"
  openssl x509 -in "$GF_TLS_CERT_SRC" -noout -checkend 0 >/dev/null || cert_die "The certificate has expired. Renew it and run this step again."
  if is_origin_cert "$GF_TLS_CERT_SRC"; then info "Certificate type: Cloudflare Origin certificate (needs the Cloudflare proxy, ORANGE cloud)."
  elif is_public_cert "$GF_TLS_CERT_SRC"; then info "Certificate type: publicly trusted certificate."
  else warn "This certificate is not trusted by browsers (self-signed or private CA). Clients will show errors unless they trust your CA."
       confirm "Use it anyway?" n || cert_die "Stopped. Get a publicly trusted certificate, or a Cloudflare Origin certificate."; fi

  head1 "DNS and port checks (nothing is changed yet)"
  MODE=$(dns_mode "$HOST" "$GF_PUBLIC_IP")
  case $MODE in
    grey)   info "DNS: $HOST points straight to this server (Cloudflare: GREY cloud / DNS only)." ;;
    orange) info "DNS: $HOST goes through the Cloudflare proxy (ORANGE cloud)." ;;
    *)      die "$(explain_dns "$MODE" "$HOST" "$GF_PUBLIC_IP")" ;;
  esac
  dns_matches_cert "$MODE" "$GF_TLS_CERT_SRC" || die "$(dns_advice "$MODE" "$GF_TLS_CERT_SRC" "$HOST")"
  save_conf GF_DNS_MODE "$MODE"

  ss -tlnH 'sport = :443' | grep -q . && ! docker ps --format '{{.Names}}' | grep -qx gigafrost-https && die "Something else is already using port 443 on this server: $(ss -tlnpH 'sport = :443' | sed 's/.*users://')"
  docker rm -f gigafrost-https >/dev/null 2>&1 || true
  run ufw allow 443/tcp comment 'gigafrost: temporary port check' >/dev/null
  if port_check_443 "$GF_PUBLIC_IP"; then info "Port 443 on $GF_PUBLIC_IP reaches this server."
  else
    warn "Could not reach port 443 on $GF_PUBLIC_IP from this server."
    info "Some clouds block a server from reaching its own public address. Check from your laptop instead:"
    info "  1. Leave this window open. 2. On your laptop run:  curl -m 5 http://$GF_PUBLIC_IP:443/"
    info "  'Connection refused' or any reply = open.  'timed out' = blocked: open TCP 443 in your cloud security group."
    confirm "Did the laptop test show the port is open?" n || { ufw delete allow 443/tcp >/dev/null; die "Open TCP port 443 to this server in your cloud security group, then run: sudo ./gigafrost setup https"; }
  fi
  ufw delete allow 443/tcp >/dev/null

  head1 "Installing HTTPS"
  install -d -m 700 "$TLS_DIR"
  [[ $GF_TLS_CERT_SRC -ef $TLS_DIR/api.crt ]] || install -m 644 "$GF_TLS_CERT_SRC" "$TLS_DIR/api.crt"
  [[ $GF_TLS_KEY_SRC  -ef $TLS_DIR/api.key ]] || install -m 600 "$GF_TLS_KEY_SRC"  "$TLS_DIR/api.key"
  info "Certificate installed in $TLS_DIR (the key is readable by root only)."
  rm -f "$TLS_DIR/internal-ca.srl"
  if [[ $GF_TLS_CERT_SRC == /tmp/* || $GF_TLS_KEY_SRC == /tmp/* ]]; then
    if confirm "Delete the uploaded copies in /tmp now? (the private key should not stay there)" y; then
      rm -f -- "$GF_TLS_CERT_SRC" "$GF_TLS_KEY_SRC"; info "Deleted the copies in /tmp."
      save_conf GF_TLS_CERT_SRC "$TLS_DIR/api.crt"; save_conf GF_TLS_KEY_SRC "$TLS_DIR/api.key"   # re-runs reuse the installed pair
    else info "Delete them yourself when done: sudo rm $GF_TLS_CERT_SRC $GF_TLS_KEY_SRC"; fi
  fi

  # Firewall: behind Cloudflare only Cloudflare may connect (otherwise anyone could skip it via the IP).
  ufw status numbered | grep -q "gigafrost: HTTPS" && while n=$(ufw status numbered | grep "gigafrost: HTTPS" | head -1 | sed 's/^\[ *\([0-9]*\)\].*/\1/'); [[ -n $n ]]; do ufw --force delete "$n" >/dev/null; done
  if [[ $MODE == orange ]]; then
    for r in $(cloudflare_ranges); do run ufw allow from "$r" to any port 443 proto tcp comment 'gigafrost: HTTPS via Cloudflare' >/dev/null; done
    info "Port 443 allowed from Cloudflare's addresses only."
  else
    run ufw allow 443/tcp comment 'gigafrost: HTTPS'
  fi
  while n=$(ufw status numbered | grep "gigafrost: HTTPS over VPN" | head -1 | sed 's/^\[ *\([0-9]*\)\].*/\1/'); [[ -n $n ]]; do ufw --force delete "$n" >/dev/null; done

  # One-time VPN invite links: tiny service on 127.0.0.1, files deleted after the first download.
  install -m 755 "$GF_ROOT/tools/invite-server.py" /usr/local/lib/gigafrost-invite-server.py
  cat > /etc/systemd/system/gigafrost-invite.service <<EOF
[Unit]
Description=GigaFrost one-time VPN invite links
After=network.target
[Service]
ExecStart=/usr/bin/python3 /usr/local/lib/gigafrost-invite-server.py --dir $WG_DIR/invites --port $INVITE_PORT
Restart=always
DynamicUser=no
[Install]
WantedBy=multi-user.target
EOF
  install -d -m 700 "$WG_DIR/invites"
  run systemctl daemon-reload; run systemctl enable --now gigafrost-invite; systemctl restart gigafrost-invite

  get_proxy_image
  render_caddyfile "$HOST" > "$TLS_DIR/Caddyfile"
  start_proxy
  gw_set_public_url "$GF_API_URL"
fi

head1 "Checking: https"
HOST=$(url_host "${GF_API_URL:-}")
if [[ ${GF_HTTPS:-no} == yes ]]; then
  PUB=$(public_dns_a "$HOST" | head -1 || true)
  MODE_NOW=$(dns_mode "$HOST" "${GF_PUBLIC_IP:-}")
else
  PUB=$HOST; MODE_NOW=vpn
fi
URL="https://$HOST"; RES="$HOST:443:$PUB"
code() { curl -s -o /dev/null -w '%{http_code}' -m 15 --resolve "$RES" "$@"; }
export -f code; export RES URL
check "Certificate and private key belong together"         cert_key_match "$TLS_DIR/api.crt" "$TLS_DIR/api.key"
check "Certificate is for $HOST"                             bash -c "$(declare -f is_ip cert_covers); cert_covers '$TLS_DIR/api.crt' '$HOST'"
check "Certificate valid for at least 30 more days"          openssl x509 -in "$TLS_DIR/api.crt" -noout -checkend $((30*86400))
if [[ $MODE_NOW == vpn ]]; then
  check "Port 443 open to the VPN range only"                bash -c "ufw status | grep '^443/tcp' | grep -q 'HTTPS over VPN' && ! ufw status | grep -E '^443/tcp +ALLOW +Anywhere' -q"
  CURL_CA=(--cacert "$TLS_DIR/internal-ca.crt")
else
  check "DNS for $HOST points here or to Cloudflare (now: $MODE_NOW)" bash -c "[[ '$MODE_NOW' == grey || '$MODE_NOW' == orange ]]"
  check "Grey/orange cloud suits this certificate"           bash -c "$(declare -f is_origin_cert cert_issuer dns_matches_cert); dns_matches_cert '$MODE_NOW' '$TLS_DIR/api.crt' || { echo \"$(dns_advice "$MODE_NOW" "$TLS_DIR/api.crt" "$HOST" | tr '\n' ' ')\"; exit 1; }"
  CURL_CA=()
fi
CA_ARG=${CURL_CA[*]:-}; export CA_ARG
check "Port 443 is open in the firewall"                     bash -c "ufw status | grep -qE '^443/tcp +ALLOW'"
check "HTTPS proxy is running and stable"                   bash -c "sleep 2; [ \"\$(docker inspect -f '{{.State.Status}} {{.RestartCount}}' gigafrost-https)\" = 'running 0' ] && ss -tlnH 'sport = :443' | grep -q ."
check "HTTPS proxy restarts after a reboot"                  bash -c "docker inspect -f '{{.HostConfig.RestartPolicy.Name}}' gigafrost-https | grep -q unless-stopped"
check "$URL answers over HTTPS (trusted certificate)"        bash -c "curl -fsS -m 15 \$CA_ARG --resolve \$RES \$URL/.well-known/gigafrost-check | grep -q gigafrost-ok"
check "Port 80 (plain HTTP) is closed on this server"        bash -c "! ss -tlnH 'sport = :80' | grep -q ."
check "This server refuses old TLS 1.1"                      bash -c "! curl -sk -m 10 --tls-max 1.1 --resolve '$HOST:443:$([[ $MODE_NOW == vpn ]] && echo "$HOST" || echo 127.0.0.1)' $URL/ -o /dev/null 2>/dev/null"
check "This server accepts TLS 1.2 and 1.3"                  bash -c "L='$HOST:443:$([[ $MODE_NOW == vpn ]] && echo "$HOST" || echo 127.0.0.1)'; curl -sk -m 10 --tlsv1.2 --tls-max 1.2 --resolve \$L $URL/.well-known/gigafrost-check -o /dev/null && curl -sk -m 10 --tlsv1.3 --resolve \$L $URL/.well-known/gigafrost-check -o /dev/null"
if [[ $MODE_NOW == orange ]]; then
  check "Port 443 open to Cloudflare only (no bypass via IP)" bash -c "ufw status | grep '^443/tcp' | grep -qv 'Anywhere' && ! ufw status | grep -E '^443/tcp +ALLOW +Anywhere' -q"
fi
check "API calls without a key are refused at the proxy (401)" bash -c "[ \$(code \$CA_ARG \$URL/v1/chat/completions) = 401 ]"
if [[ $MODE_NOW != vpn ]]; then check "One-time VPN link service is running" systemctl is-active gigafrost-invite; fi
if stage_passed gateway; then
  check "API refuses calls without a key (401)"              bash -c "[ \$(code \$CA_ARG \$URL/v1/models) = 401 ]"
  check "$URL shows the Giga Frost sign-in page"            bash -c "curl -fsS -m 15 \$CA_ARG --resolve \$RES \$URL/ | grep -qi '<title>Giga Frost'"
  check "Console settings are refused without signing in (401)" bash -c "[ \$(code \$CA_ARG \$URL/api/config) = 401 ]"
  # One sign-in per run (the proxy allows 5 per minute per address; this check uses one).
  check "Signing in at $URL with the admin password works"  bash -c "GW_COOKIES=\$(mktemp); trap 'rm -f \$GW_COOKIES' EXIT; export GW_COOKIES; [ \$(gw_console_login \$URL \$CA_ARG --resolve \$RES) = 200 ] && [ \$(code \$CA_ARG -b \$GW_COOKIES \$URL/api/config) = 200 ]"
else
  info "(The API and the console are checked here again once the gateway step is done.)"
fi
gate
info "API address: $URL/v1"
info "Admin console: open $URL in a browser and sign in as '${GF_ADMIN_USER:-admin}' with the admin password."
if [[ $MODE_NOW == vpn ]]; then
  info "This address works only while your VPN is on. The browser warns once about the certificate: either accept it,"
  info "or install this server's CA on your laptop (file: $TLS_DIR/internal-ca.crt, show it with: sudo cat $TLS_DIR/internal-ca.crt)."
else
  info "Share VPN access with a link: sudo ./gigafrost vpn share <name>"
fi
