#!/usr/bin/env bash
# STEP: preflight
# TITLE: Check the server and update the OS
# TIME: ~10 min, may reboot once
# WHY: Confirms the server has two 48 GB GPUs, enough RAM, disk and internet, names the server, and installs OS updates and build tools. A new kernel needs a reboot before the driver goes in.
# Proven on: GigaForge_DevQuadGPU1, Ubuntu 26.04, steps S0.1-S0.4 and S1.1 of the build ledger.
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
load_conf; start_log

if [[ ${GF_MODE:-run} == run ]]; then
  head1 "Step preflight · Check the server"
  . /etc/os-release
  info "OS: $PRETTY_NAME · kernel $(uname -r) · $(nproc) vCPU · $(free -g | awk '/Mem:/{print $2}') GiB RAM"
  info "NVIDIA devices on the PCI bus: $(gpu_count_pci)"
  [[ $ID == ubuntu ]] || die "This runbook supports Ubuntu only (found $ID)."
  info "Requirement: $GF_REQUIREMENT"
  [[ $(gpu_count_pci) -ge 1 ]] || die "No NVIDIA GPU on the PCI bus. The VM flavour has no GPU passthrough; fix that in the cloud console, not in Linux."
  [[ $(gpu_count_pci) -ge $GF_MIN_GPUS ]] || die "Only $(gpu_count_pci) NVIDIA GPU found. $GF_REQUIREMENT Choose a VM flavour with two L40S GPUs and start again."
  if [[ $(gpu_count_l40s) -lt $GF_MIN_GPUS ]]; then
    warn "These GPUs are not L40S cards: $(lspci | grep -i nvidia | sed 's/.*: //' | sort | uniq -c | xargs)"
    warn "The guide is tested on L40S only. Other 48 GB+ cards may work; the driver step checks memory per card."
    confirm "Continue anyway?" n || die "Stopped at your request."
  fi

  # Packet size (MTU). Some clouds give the public network card jumbo frames (e.g. 1558), but the internet
  # carries 1500: logins then work and big packets stall (slow or frozen SSH, a VPN that hangs).
  # SSH priority tags (IPQoS): some home routers and ISP links drop tagged packets after login, so SSH
  # logs in and then crawls. Send untagged traffic from the server side (the laptop side: see the guide).
  printf '# gigafrost: no priority tags on SSH traffic (some routers drop them)\nIPQoS cs0 cs0\n' > /etc/ssh/sshd_config.d/10-gigafrost-qos.conf
  sshd -t && run systemctl reload ssh

  # "sudo gigafrost" from any folder, and a reminder at every login of where the setup is.
  ln -sfn "$GF_ROOT/gigafrost" /usr/local/bin/gigafrost
  total=$(ls "$GF_ROOT"/stages/[0-9][0-9]-*.sh | wc -l)
  cat > /etc/update-motd.d/90-gigafrost <<MOTD
#!/bin/sh
d=$GF_STATE_DIR
n=\$(ls \$d/*.passed \$d/*.skipped 2>/dev/null | wc -l)
echo
if [ "\$n" -ge $total ]; then
  echo " Giga Frost: all $total setup steps are done. Check any time:  sudo gigafrost verify all"
else
  echo " Giga Frost setup: \$n of $total steps done. To carry on, run:  sudo gigafrost"
fi
echo
MOTD
  chmod 755 /etc/update-motd.d/90-gigafrost
  info "From now on you can run the tool from any folder:  sudo gigafrost"

  head1 "Network packet size"
  printf '# gigafrost: find a working packet size when a path drops big packets\nnet.ipv4.tcp_mtu_probing = 1\n' > /etc/sysctl.d/60-gigafrost-net.conf
  run sysctl -q -p /etc/sysctl.d/60-gigafrost-net.conf
  for dev in $(ip -o route show default | awk '{print $5}' | sort -u); do
    mtu=$(cat "/sys/class/net/$dev/mtu")
    if (( mtu > 1500 )); then
      warn "Network card $dev uses packet size $mtu; the internet carries 1500. Setting it to 1500 (stops slow or frozen SSH and VPN)."
      run ip link set dev "$dev" mtu 1500
      # Keep it after a restart: a netplan file that overrides only the packet size of this card.
      f=/etc/netplan/60-gigafrost-mtu.yaml
      [[ -f $f ]] || printf 'network:\n  version: 2\n  ethernets:\n' > "$f"
      grep -q "^    $dev:" "$f" || printf '    %s:\n      mtu: 1500\n' "$dev" >> "$f"
      chmod 600 "$f"
    else
      info "Network card $dev: packet size $mtu (fine)."
    fi
  done

  ask GF_HOSTNAME "Host name for this server" "$(hostname)" '^[a-z0-9][a-z0-9-]{0,62}$'
  if [[ $(hostname) != "$GF_HOSTNAME" ]]; then
    old=$(hostname)
    run hostnamectl set-hostname "$GF_HOSTNAME"
    run sed -i "s/\b$old\b/$GF_HOSTNAME/g" /etc/hosts
  fi
  ask GF_MODELS_DIR "Where should model weights live (needs ~100 GB per two models)" "/opt/models" '^/'
  mkdir -p "$GF_MODELS_DIR"

  head1 "Updating the OS (this can install a newer kernel)"
  run apt_quiet update
  run apt_quiet full-upgrade
  run apt_quiet install build-essential "linux-headers-$(uname -r)" pciutils curl ca-certificates gnupg python3-venv jq
  # Headers for any newer kernel that the upgrade installed, so the driver builds for it after the reboot.
  run apt_quiet install linux-headers-generic || true

  if [[ -f /var/run/reboot-required ]]; then
    reboot_if_needed x "the update installed a new kernel; reboot before the driver so it builds for the running kernel"
  fi
fi

head1 "Checking: preflight"
. /etc/os-release
check "Ubuntu 24.04 or newer ($VERSION_ID)"            bash -c "dpkg --compare-versions '$VERSION_ID' ge 24.04"
check "At least $GF_MIN_GPUS NVIDIA GPUs on the PCI bus (found $(gpu_count_pci))" test "$(gpu_count_pci)" -ge "$GF_MIN_GPUS"
check "GPUs are L40S (found $(gpu_count_l40s) of $(gpu_count_pci))" test "$(gpu_count_l40s)" -ge "$GF_MIN_GPUS"
check "RAM >= 32 GiB"                                 bash -c "[ \$(free -g | awk '/Mem:/{print \$2}') -ge 31 ]"
check "Free disk >= 150 GB at ${GF_MODELS_DIR:-/opt/models}" bash -c "[ \$(df -BG --output=avail '${GF_MODELS_DIR:-/opt/models}' | tail -1 | tr -dc 0-9) -ge 150 ]"
check "Internet-facing network cards use packet size 1500 or less" bash -c 'for d in $(ip -o route show default | awk "{print \$5}" | sort -u); do [ $(cat /sys/class/net/$d/mtu) -le 1500 ] || exit 1; done'
check "SSH sends no priority tags (avoids frozen sessions)" bash -c "sshd -T | grep -qi '^ipqos cs0 cs0'"
check "The command 'sudo gigafrost' works from any folder" test -x /usr/local/bin/gigafrost
check "No reboot pending"                             test ! -f /var/run/reboot-required
check "Compiler present (gcc)"                        command -v gcc
check "Kernel headers for the running kernel"         test -d "/lib/modules/$(uname -r)/build"
check "Internet: Docker repo"                         curl -fsS -m 10 -o /dev/null https://download.docker.com/linux/ubuntu/gpg
check "Internet: NVIDIA container repo"               curl -fsS -m 10 -o /dev/null https://nvidia.github.io/libnvidia-container/gpgkey
check "Internet: Hugging Face"                        curl -fsS -m 10 -o /dev/null -A gigafrost https://huggingface.co/api/models/Qwen/Qwen3.8-27B-FP8
gate
