#!/usr/bin/env bash
# STEP: vpn
# TITLE: Set up the admin VPN (always required)
# TIME: ~5 min
# WHY: Admins reach the server (SSH, and the API when it is not public) only through an encrypted VPN. Either the setup creates a WireGuard VPN and gives each person a QR code, file or one-time link, or you confirm the VPN you already run. A firewall then allows SSH only from the VPN and the private network you name, after checking you cannot lock yourself out.
# Proven on: GigaForge_DevQuadGPU1, ledger steps S7.2-S7.4 (WireGuard through floating IP, client handshake from control).
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
source "$GF_ROOT/lib/vpn.sh"
load_conf; start_log
require_stage preflight

if [[ ${GF_MODE:-run} == run ]]; then
  head1 "Step vpn · Admin VPN"
  if [[ -f /etc/wireguard/wg-gf.conf ]]; then
    # WireGuard is already set up here: never ask "1 or 2" again ("I already have my own VPN" would sound right).
    [[ ${GF_VPN_MODE-} == 1 ]] || { save_conf GF_VPN_MODE 1; GF_VPN_MODE=1; }
    sed -i '/^GF_VPN_CIDR=/d' "$GF_CONF" 2>/dev/null || true
    info "The WireGuard VPN on this server is already set up. Checking it and finishing this step."
  else
    info "Everything after this step is done over an encrypted VPN. You have two choices:"
    info "  1 = set up a WireGuard VPN on this server now (recommended; takes 5 minutes)"
    info "  2 = I already have my own VPN that reaches this server"
    ask GF_VPN_MODE "Type 1 or 2 (not sure? press Enter for 1)" "1" '^[12]$' "Type 1 (set up WireGuard here) or 2 (I have my own VPN)."
  fi

  if [[ $GF_VPN_MODE == 1 ]]; then
    info ""
    info "People will connect to the VPN on this server's public address (the 'floating IP' in your cloud console)."
    info "It is NOT the address this server shows for itself (that is a private address like 10.x.x.x)."
    while true; do
      # Hint: a public address that is set directly on one of this server's network cards (some clouds do this).
      own_pub=$(ip -4 -o addr show scope global | awk '{split($4,a,"/"); print a[1]}' | while read -r i; do is_private_ip "$i" || echo "$i"; done | head -1 || true)
      [[ -n $own_pub ]] && info "This server has the public address $own_pub on one of its network cards. If your cloud console shows the same floating IP, press Enter."
      ask GF_PUBLIC_IP "Public (floating) IP address of this server (shown in your cloud console)" "$own_pub" '^[0-9.]+$' "Type four numbers separated by dots, exactly as shown in your cloud console."
      if ! is_ipv4 "$GF_PUBLIC_IP"; then warn "'$GF_PUBLIC_IP' is not an IP address."; sed -i '/^GF_PUBLIC_IP=/d' "$GF_CONF"; unset GF_PUBLIC_IP; continue; fi
      if is_private_ip "$GF_PUBLIC_IP"; then
        warn "$GF_PUBLIC_IP is a private address, so people outside your network cannot reach it."
        if confirm "Use it anyway (only people on the same private network will connect)?" n; then break; fi
        sed -i '/^GF_PUBLIC_IP=/d' "$GF_CONF"; unset GF_PUBLIC_IP; continue
      fi
      break
    done
    run apt_quiet install wireguard-tools qrencode ufw
    install -d -m 700 /etc/wireguard "$WG_DIR" "$WG_DIR/clients"
    [[ -f /etc/wireguard/$WG_IF.key ]] || (umask 077; wg genkey > "/etc/wireguard/$WG_IF.key")
    if [[ ! -f $WG_CONF ]]; then
      umask 077
      printf '[Interface]\nAddress = %s.1/24\nListenPort = %s\nMTU = 1380\nPostUp = wg set %%i private-key /etc/wireguard/%s.key\n' "$WG_NET" "$WG_PORT" "$WG_IF" > "$WG_CONF"
    fi
    # Safe tunnel packet size for any internet path (older installs get it added here).
    grep -q '^MTU' "$WG_CONF" || { sed -i '/^ListenPort/a MTU = 1380' "$WG_CONF"; systemctl is-active -q "wg-quick@$WG_IF" && run systemctl restart "wg-quick@$WG_IF"; }
    run systemctl enable --now "wg-quick@$WG_IF"
    save_conf GF_VPN_CIDR "$WG_NET.0/24"

    ask GF_VPN_FIRST_PERSON "A short name for YOUR VPN access, e.g. thandi-laptop" "admin-laptop" '^[a-z0-9][a-z0-9_-]{0,31}$' "Use lower-case letters, digits and - only, no spaces, e.g. thandi-laptop."
    [[ -f $WG_DIR/clients/$GF_VPN_FIRST_PERSON.conf ]] || GF_VPN_QUIET_ADD=1 vpn_add "$GF_VPN_FIRST_PERSON"
    record_version wireguard-tools "$(wg --version | awk '{print $2}')"
  else
    run apt_quiet install ufw
    info "Give the address range your VPN hands out to people, in CIDR form, e.g. 10.8.0.0/24."
    info "If unsure, connect to your VPN and look at your own VPN address: 10.8.0.5 usually means 10.8.0.0/24."
    while true; do
      ask GF_VPN_CIDR "Your VPN address range (CIDR)" "" '^[0-9./]+$' "Type a range like 10.8.0.0/24."
      is_cidr "$GF_VPN_CIDR" && break
      warn "'$GF_VPN_CIDR' is not a valid range like 10.8.0.0/24."; sed -i '/^GF_VPN_CIDR=/d' "$GF_CONF"; unset GF_VPN_CIDR
    done
  fi

  if [[ $GF_VPN_MODE == 1 ]]; then
    head1 "Connect to the VPN now (before the firewall goes on)"
    if vpn_any_handshake; then info "A VPN connection is already active. Good."
    elif [[ $GF_NONINTERACTIVE != 1 ]]; then
      vpn_show "$GF_VPN_FIRST_PERSON"
      # No question: watch for the connection. Only ask after 3 quiet minutes.
      while ! vpn_any_handshake; do
        info "Waiting for your device to connect (up to 3 minutes; this screen moves on by itself)..."
        for _ in $(seq 1 36); do vpn_any_handshake && break; sleep 5; done
        vpn_any_handshake && break
        warn "No connection yet. Check: the app shows 'Active'; the Endpoint in the file is $GF_PUBLIC_IP:$WG_PORT;"
        warn "UDP port $WG_PORT is allowed in your cloud's security group / firewall for this server."
        confirm "Keep waiting? (n = skip the VPN test for now)" y || { warn "Skipped. Nobody has tested the VPN yet."; break; }
      done
      vpn_any_handshake && info "Connected. The VPN works."
    fi
  fi

  # ---- hand-over: prove SSH over the VPN from a NEW window before the firewall closes the public way in
  me=$(ssh_client_ip)
  if [[ $GF_VPN_MODE == 1 && $GF_NONINTERACTIVE != 1 && -n $me ]] && ! ip_in_cidr "$me" "$GF_VPN_CIDR" && vpn_any_handshake; then
    head1 "Test SSH over the VPN in a NEW window"
    info "Keep THIS window open. On your laptop, open a NEW terminal window and log in over the VPN with:"
    info ""
    info "    ssh -o IPQoS=none -i <your key file> ${SUDO_USER:-ubuntu}@${WG_NET}.1"
    info ""
    info "It is the command you used to log in, with ${WG_NET}.1 (the server's VPN address) instead of $GF_PUBLIC_IP."
    info "(Mac/Linux: Terminal, Cmd+N or File > New Window. Windows: open another PowerShell window.)"
    while true; do
      info "Waiting up to 3 minutes for your login over the VPN..."
      for _ in $(seq 1 36); do vpn_ssh_seen && break; sleep 5; done
      if vpn_ssh_seen; then
        head1 "Your login over the VPN works"
        info "Carry on in the NEW window. Type there:   sudo gigafrost"
        info "It turns the firewall on (SSH only over the VPN from then on) and carries on with the next steps."
        info "You can close this window now."
        exit 0
      fi
      warn "No login over the VPN yet. Check the WireGuard app says Active, and that the command uses ${WG_NET}.1."
      confirm "Keep waiting? (n = skip this test for now)" y || { warn "Skipped the VPN login test."; break; }
    done
  fi

  # ---- firewall: SSH only from the VPN (+ a private network the user names), never locking out this session
  me=$(ssh_client_ip)
  def_extra=none
  if [[ -n $me ]] && is_private_ip "$me" && ! ip_in_cidr "$me" "$GF_VPN_CIDR"; then def_extra=$(python3 -c "import ipaddress,sys;print(ipaddress.ip_network(sys.argv[1]+'/24',strict=False))" "$me"); fi
  # Not logged in from a private network (e.g. straight over the internet): suggest this server's own private network.
  if [[ $def_extra == none ]]; then
    own_priv=$(ip -4 -o addr show scope global | awk '{print $4}' | while read -r c; do is_private_ip "${c%/*}" && [[ ${c%/*} != ${WG_NET:-10.66.0}.* ]] && echo "$c"; done | head -1 || true)
    [[ -n $own_priv ]] && def_extra=$(python3 -c "import ipaddress,sys;n=ipaddress.ip_network(sys.argv[1],strict=False);print(n if n.prefixlen>=16 else ipaddress.ip_network(sys.argv[1].split('/')[0]+'/24',strict=False))" "$own_priv")
  fi
  info ""
  info "SSH will be allowed only from the VPN ($GF_VPN_CIDR). SSH from the internet (the public IP) is always closed."
  info "Choose a backup way in, in case the VPN ever stops working:"
  info "  - a private network inside your cloud (other servers there, e.g. a jump host, can still SSH in). Suggested below:"
  info "    this server's own private network. Press Enter to accept it."
  info "  - none = VPN only (most secure; if the VPN breaks you use the console in your cloud dashboard)."
  while true; do
    ask GF_SSH_EXTRA_CIDR "Also allow SSH from this private network" "$def_extra" '^(none|[0-9./]+)$' "Type a private range like 10.0.0.0/24, or none."
    [[ $GF_SSH_EXTRA_CIDR == none ]] && break
    if is_cidr "$GF_SSH_EXTRA_CIDR" && python3 -c 'import ipaddress,sys; n=ipaddress.ip_network(sys.argv[1],strict=False); sys.exit(0 if n.prefixlen>=8 and int(n.network_address)!=0 and any(n.subnet_of(ipaddress.ip_network(p)) for p in ("10.0.0.0/8","172.16.0.0/12","192.168.0.0/16","100.64.0.0/10")) else 1)' "$GF_SSH_EXTRA_CIDR"; then break; fi
    warn "'$GF_SSH_EXTRA_CIDR' is not allowed: use one private range, at most /8 wide (e.g. 10.0.0.0/24), or 'none'. Public or whole-internet ranges are never allowed for SSH."
    sed -i '/^GF_SSH_EXTRA_CIDR=/d' "$GF_CONF"; unset GF_SSH_EXTRA_CIDR
  done

  safe=0
  if [[ -z $me ]]; then safe=1                                   # console session, not SSH
  elif ip_in_cidr "$me" "$GF_VPN_CIDR"; then safe=1
  elif [[ $GF_SSH_EXTRA_CIDR != none ]] && ip_in_cidr "$me" "$GF_SSH_EXTRA_CIDR"; then safe=1; fi

  if [[ $safe == 0 ]]; then
    warn "You are connected from $me, which is outside the VPN and outside the network you allowed."
    warn "Turning the firewall on now would cut you off, so it stays OFF for now."
    info "Connect to the VPN, SSH in again over it (ssh <you>@${WG_NET}.1), then run: sudo ./gigafrost setup vpn"
    die "Firewall not enabled yet (this protects you from being locked out)."
  fi

  # Keep the rules other steps own (step 8: port 443). A reset would drop them, and Cloudflare would time out.
  keep=$(ufw show added 2>/dev/null | grep -E "^ufw .*comment 'gigafrost: HTTPS" || true)
  run ufw --force reset >/dev/null
  run ufw default deny incoming
  run ufw default allow outgoing
  run ufw allow from "$GF_VPN_CIDR" to any port 22 proto tcp comment 'gigafrost: SSH over VPN'
  [[ $GF_SSH_EXTRA_CIDR != none ]] && run ufw allow from "$GF_SSH_EXTRA_CIDR" to any port 22 proto tcp comment 'gigafrost: SSH private network'
  [[ $GF_VPN_MODE == 1 ]] && run ufw allow "$WG_PORT/udp" comment 'gigafrost: WireGuard'
  [[ $GF_VPN_MODE == 1 ]] && run ufw allow in on "$WG_IF" comment 'gigafrost: anything over the VPN'
  while IFS= read -r r; do [[ -n $r ]] && eval "${r/#ufw /ufw }" >/dev/null; done <<<"$keep"
  [[ -n $keep ]] && info "Kept the HTTPS (port 443) rules from step 8."
  run ufw --force enable
  info "Firewall is on: SSH only from the VPN${GF_SSH_EXTRA_CIDR:+ and $GF_SSH_EXTRA_CIDR}."
fi

head1 "Checking: vpn"
# verify must work even when the saved answers are gone: fall back to what is installed.
: "${GF_VPN_MODE:=$([[ -f $WG_CONF ]] && echo 1 || echo 2)}"
: "${GF_VPN_CIDR:=$WG_NET.0/24}"
check "Firewall is on"                                    bash -c "ufw status | grep -q 'Status: active'"
check "SSH allowed from the VPN range ($GF_VPN_CIDR)"     bash -c "ufw status | grep -E '^22/tcp' | grep -qF '${GF_VPN_CIDR}'"
check "SSH not open to the whole internet"                bash -c "! ufw status | grep -E '^22(/tcp)? ' | grep -qE 'Anywhere'"
check "Your SSH connection ($(ssh_client_ip)) is still allowed (no lock-out)" ssh_session_allowed
if [[ ${GF_VPN_MODE:-1} == 1 ]]; then
  check "WireGuard VPN is running"                        systemctl is-active "wg-quick@$WG_IF"
  check "WireGuard starts after a reboot"                 systemctl is-enabled "wg-quick@$WG_IF"
  check "WireGuard port ${WG_PORT}/udp open in firewall"  bash -c "ufw status | grep -q '^${WG_PORT}/udp'"
  check "At least one person has VPN access"              bash -c "ls $WG_DIR/clients/*.conf >/dev/null 2>&1"
  if vpn_any_handshake; then check "A person has connected over the VPN" true; rm -f "$GF_STATE_DIR/vpn.untested"
  else
    touch "$GF_STATE_DIR/vpn.untested"
    warn "IMPORTANT: the VPN has NOT been tested yet. Until someone connects, SSH works only from ${GF_SSH_EXTRA_CIDR:-the backup network}."
    warn "Load the VPN file on your laptop, switch it on, then run: sudo ./gigafrost verify vpn   (it must show 'A person has connected')"
  fi
fi
gate
[[ ${GF_VPN_MODE:-1} == 1 ]] && info "Add more people any time: sudo ./gigafrost vpn add <name>   (list: sudo ./gigafrost vpn list)"
