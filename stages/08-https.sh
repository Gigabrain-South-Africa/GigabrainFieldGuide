#!/usr/bin/env bash
# STEP: https
# OPTIONAL: yes
# TITLE: Public HTTPS address for the API
# TIME: ~10 min, plus getting your certificate
# WHY: Lets people outside the VPN use the API at your own web address (for example https://api.example.com) over HTTPS, using the certificate and DNS you provide. Skip it to keep the API reachable over the VPN only. Before changing anything it checks that your address points to this server, that the port is open, that your certificate matches the address, and that your Cloudflare DNS setting (grey or orange cloud) suits your type of certificate.
# Proven on: GigaForge_DevQuadGPU1, ledger steps S7.5-S7.9 (nexus.giga-forge.com, Cloudflare Origin cert, Caddy).
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
source "$GF_ROOT/lib/vpn.sh"
load_conf; start_log
require_stage vpn
require_stage docker

TLS_DIR=$GF_ETC/tls
GW_PORT=${GF_GATEWAY_PORT:-8080}
INVITE_PORT=${GF_INVITE_PORT:-8099}

url_host() { sed -E 's#^https://##; s#[/:].*$##' <<<"$1"; }
cert_issuer() { openssl x509 -in "$1" -noout -issuer 2>/dev/null; }
is_origin_cert() { cert_issuer "$1" | grep -qi 'CloudFlare Origin'; }
is_public_cert() { openssl verify -untrusted "$1" "$1" >/dev/null 2>&1 || openssl verify -CAfile /etc/ssl/certs/ca-certificates.crt -untrusted "$1" "$1" >/dev/null 2>&1; }
cert_key_match() { [[ $(openssl x509 -in "$1" -noout -pubkey 2>/dev/null | sha256sum) == "$(openssl pkey -in "$2" -pubout 2>/dev/null | sha256sum)" ]]; }

# DNS mode for the host, as the internet sees it: grey (points at us), orange (Cloudflare proxy), wrong, none.
dns_mode() {
  local host=$1 ip=$2 a
  a=$(public_dns_a "$host" | head -1)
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
  head1 "Step https · Public HTTPS address (optional)"
  info "Your API is already reachable over the VPN. This optional step also makes it reachable from the"
  info "internet at your own web address over HTTPS. You provide: the address (URL), the DNS record and a"
  info "certificate with its private key. Nothing here buys or creates certificates for you."
  # Asked once and remembered; "sudo ./gigafrost setup https" asks again so it can be turned on later.
  ask GF_HTTPS "Set up a public HTTPS address now? Type yes or no" "no" '^([Yy]([Ee][Ss])?|[Nn][Oo]?)$' "Type yes or no."
  case ${GF_HTTPS,,} in y|yes) save_conf GF_HTTPS yes ;; *) save_conf GF_HTTPS no ;; esac
  [[ $GF_HTTPS == yes ]] || skip_step "The API stays reachable over the VPN only."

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
  openssl x509 -in "$GF_TLS_CERT_SRC" -noout 2>/dev/null || die "$GF_TLS_CERT_SRC is not a PEM certificate. It should start with -----BEGIN CERTIFICATE-----"
  openssl pkey -in "$GF_TLS_KEY_SRC" -noout 2>/dev/null || die "$GF_TLS_KEY_SRC is not a PEM private key (or it has a password; the key must not have one)."
  cert_key_match "$GF_TLS_CERT_SRC" "$GF_TLS_KEY_SRC" || die "The certificate and the private key do not belong together. Check you copied the matching pair."
  openssl x509 -in "$GF_TLS_CERT_SRC" -noout -checkhost "$HOST" | grep -q 'does match' || die "The certificate is not for $HOST. It covers: $(openssl x509 -in "$GF_TLS_CERT_SRC" -noout -ext subjectAltName | tail -n +2 | xargs)"
  openssl x509 -in "$GF_TLS_CERT_SRC" -noout -checkend 0 >/dev/null || die "The certificate has expired. Renew it and run this step again."
  if is_origin_cert "$GF_TLS_CERT_SRC"; then info "Certificate type: Cloudflare Origin certificate (needs the Cloudflare proxy, ORANGE cloud)."
  elif is_public_cert "$GF_TLS_CERT_SRC"; then info "Certificate type: publicly trusted certificate."
  else warn "This certificate is not trusted by browsers (self-signed or private CA). Clients will show errors unless they trust your CA."
       confirm "Use it anyway?" n || die "Stopped. Get a publicly trusted certificate, or a Cloudflare Origin certificate."; fi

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

  cat > "$TLS_DIR/Caddyfile" <<EOF
{
	auto_https off
	admin off
	servers {
		protocols h1 h2
	}
}
https://$HOST:443 {
	tls /tls/api.crt /tls/api.key
	header Strict-Transport-Security "max-age=31536000"
	request_body {
		max_size 64MB
	}
	handle /.well-known/gigafrost-check {
		respond "gigafrost-ok" 200
	}
	@nokey {
		path /v1/*
		# Bifrost reads a key from any of these five headers (transports/bifrost-http/lib/virtualkey.go)
		not header Authorization *
		not header X-Api-Key *
		not header X-Bf-Vk *
		not header X-Goog-Api-Key *
		not header Api-Key *
	}
	handle @nokey {
		header Content-Type application/json
		respond "{\"error\":{\"message\":\"Missing API key. Send: Authorization: Bearer <your key>\",\"type\":\"auth_error\"}}" 401
	}
	handle /v1/* {
		reverse_proxy 127.0.0.1:$GW_PORT {
			flush_interval -1
			transport http {
				read_timeout 900s
				write_timeout 900s
			}
		}
	}
	handle /vpn-invite/* {
		reverse_proxy 127.0.0.1:$INVITE_PORT
	}
	handle {
		respond "Not found" 404
	}
}
EOF
  run docker pull -q caddy:latest
  docker run --rm -v "$TLS_DIR:/tls:ro" -v "$TLS_DIR/Caddyfile:/etc/caddy/Caddyfile:ro" caddy:latest \
      caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null 2>&1 \
    || die "Internal error: the generated HTTPS config is invalid. Nothing was started. Report this with: $GF_LOG"
  docker rm -f gigafrost-https >/dev/null 2>&1 || true
  # Host networking so the firewall rules above really apply (ports Docker publishes skip ufw).
  run docker run -d --name gigafrost-https --restart unless-stopped --network host \
      -v "$TLS_DIR/Caddyfile:/etc/caddy/Caddyfile:ro" -v "$TLS_DIR:/tls:ro" caddy:latest
  sleep 3
  record_version caddy "$(docker exec gigafrost-https caddy version | awk '{print $1}')"
fi

head1 "Checking: https"
HOST=$(url_host "${GF_API_URL:-}")
PUB=$(public_dns_a "$HOST" | head -1)
MODE_NOW=$(dns_mode "$HOST" "${GF_PUBLIC_IP:-}")
check "Certificate and private key belong together"         cert_key_match "$TLS_DIR/api.crt" "$TLS_DIR/api.key"
check "Certificate is for $HOST"                             bash -c "openssl x509 -in $TLS_DIR/api.crt -noout -checkhost '$HOST' | grep -q 'does match'"
check "Certificate valid for at least 30 more days"          openssl x509 -in "$TLS_DIR/api.crt" -noout -checkend $((30*86400))
check "DNS for $HOST points here or to Cloudflare (now: $MODE_NOW)" bash -c "[[ '$MODE_NOW' == grey || '$MODE_NOW' == orange ]]"
check "Grey/orange cloud suits this certificate"             bash -c "$(declare -f is_origin_cert cert_issuer dns_matches_cert); dns_matches_cert '$MODE_NOW' '$TLS_DIR/api.crt' || { echo \"$(dns_advice "$MODE_NOW" "$TLS_DIR/api.crt" "$HOST" | tr '\n' ' ')\"; exit 1; }"
check "HTTPS proxy is running and stable"                   bash -c "sleep 2; [ \"\$(docker inspect -f '{{.State.Status}} {{.RestartCount}}' gigafrost-https)\" = 'running 0' ] && ss -tlnH 'sport = :443' | grep -q ." 
check "HTTPS proxy restarts after a reboot"                  bash -c "docker inspect -f '{{.HostConfig.RestartPolicy.Name}}' gigafrost-https | grep -q unless-stopped"
check "$GF_API_URL answers over HTTPS (trusted certificate)" bash -c "curl -fsS -m 15 --resolve '$HOST:443:$PUB' https://$HOST/.well-known/gigafrost-check | grep -q gigafrost-ok"
check "Unknown paths are refused (404)"                      bash -c "[ \$(curl -s -o /dev/null -w '%{http_code}' -m 15 --resolve '$HOST:443:$PUB' https://$HOST/not-a-page) = 404 ]"
check "Port 80 (plain HTTP) is closed on this server"        bash -c "! ss -tlnH 'sport = :80' | grep -q ."
check "This server refuses old TLS 1.1"                      bash -c "! curl -sk -m 10 --tls-max 1.1 --resolve '$HOST:443:127.0.0.1' https://$HOST/ -o /dev/null 2>/dev/null"
check "This server accepts TLS 1.2 and 1.3"                  bash -c "curl -sk -m 10 --tlsv1.2 --tls-max 1.2 --resolve '$HOST:443:127.0.0.1' https://$HOST/.well-known/gigafrost-check -o /dev/null && curl -sk -m 10 --tlsv1.3 --resolve '$HOST:443:127.0.0.1' https://$HOST/.well-known/gigafrost-check -o /dev/null"
if [[ $MODE_NOW == orange ]]; then
  check "Port 443 open to Cloudflare only (no bypass via IP)" bash -c "ufw status | grep '^443/tcp' | grep -qv 'Anywhere' && ! ufw status | grep -E '^443/tcp +ALLOW +Anywhere' -q"
fi
check "API calls without a key are refused at the proxy (401)" bash -c "[ \$(curl -s -o /dev/null -w '%{http_code}' -m 15 --resolve '$HOST:443:$PUB' https://$HOST/v1/chat/completions) = 401 ]"
check "One-time VPN link service is running"                 systemctl is-active gigafrost-invite
if stage_passed gateway; then
  check "API refuses calls without a key (401)"              bash -c "[ \$(curl -s -o /dev/null -w '%{http_code}' -m 15 --resolve '$HOST:443:$PUB' https://$HOST/v1/models) = 401 ]"
else
  info "(The API itself is checked here again once the gateway step is done.)"
fi
gate
info "API address: $GF_API_URL/v1    Share VPN access with a link: sudo ./gigafrost vpn share <name>"
