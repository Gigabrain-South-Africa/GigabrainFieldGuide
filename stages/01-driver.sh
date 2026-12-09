#!/usr/bin/env bash
# STEP: driver
# TITLE: Install the NVIDIA driver
# TIME: ~5 min + 1 reboot
# WHY: Installs the newest NVIDIA data-centre driver, keeps the GPUs initialised between jobs, and locks the driver so automatic updates cannot break it.
# Proven on: GigaForge_DevQuadGPU1, ledger steps S1.1-S1.9 (595 -> 620.70.06).
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
load_conf; start_log 01
require_stage 00

latest_branch() {  # newest non-transitional nvidia-driver-N-server-open package
  apt-cache search --names-only '^nvidia-driver-[0-9]+-server-open$' | grep -v transitional | awk '{print $1}' | sort -V | tail -1
}
driver_pkgs() {   # every installed package built from an nvidia-graphics-drivers-* source
  dpkg-query -W -f='${Package} ${source:Package}\n' 2>/dev/null | awk '$2 ~ /^nvidia-graphics-drivers-/ {print $1}'
}
loaded_version() { sed -n 's/.*Kernel Module for x86_64 *\([0-9.]*\).*/\1/p' /proc/driver/nvidia/version 2>/dev/null; }

if [[ ${GF_MODE:-run} == run ]]; then
  head1 "Stage 01 · NVIDIA driver"
  run apt_quiet update
  PKG=$(latest_branch); [[ -n $PKG ]] || die "No nvidia-driver-*-server-open package found in apt."
  BR=$(sed 's/nvidia-driver-\([0-9]*\)-.*/\1/' <<<"$PKG")
  CAND=$(apt-cache policy "$PKG" | awk '/Candidate:/{print $2}')
  info "Newest driver branch in the archive: $PKG ($CAND)"

  if dpkg -s "$PKG" >/dev/null 2>&1; then
    info "$PKG is already installed."
  else
    held=$(apt-mark showhold | grep -E '^(nvidia|libnvidia|xserver-xorg-video-nvidia)-' || true)
    [[ -n $held ]] && run apt-mark unhold $held
    old=$(dpkg-query -W -f='${Package} ${source:Package}\n' 2>/dev/null | awk -v keep="nvidia-graphics-drivers-$BR-server" '$2 ~ /^nvidia-graphics-drivers-/ && $2 != keep {print $1}')
    if [[ -n $old ]]; then info "Removing older driver branch packages first."; run apt_quiet purge $old; fi
    run apt_quiet install "$PKG"
  fi
  record_version nvidia-driver "$PKG $CAND"

  # Ubuntu's unit starts the daemon with --no-persistence-mode; this drop-in turns persistence on at every boot.
  mkdir -p /etc/systemd/system/nvidia-persistenced.service.d
  cat > /etc/systemd/system/nvidia-persistenced.service.d/10-persistence-on.conf <<'EOF'
[Service]
ExecStart=
ExecStart=/usr/bin/nvidia-persistenced --user nvidia-persistenced --verbose
EOF
  run systemctl daemon-reload

  # Hold only the driver's own packages, so an unattended upgrade cannot swap userspace under a loaded module.
  run apt-mark hold $(driver_pkgs)

  want=${CAND%%-*}
  if [[ $(loaded_version) != "$want" ]]; then
    reboot_if_needed 01 "driver $want is installed but not loaded yet"
  fi
  run systemctl restart nvidia-persistenced
fi

head1 "Gate 01 · NVIDIA driver"
PCI=$(gpu_count_pci)
USR=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1 || true)
check "nvidia-smi runs"                                   nvidia-smi -L
check "GPUs seen by driver = GPUs on PCI bus ($PCI)"      bash -c "[ \$(nvidia-smi -L | wc -l) -eq $PCI ]"
check "At least $GF_MIN_GPUS GPUs with >= 48 GB class memory" bash -c "[ \$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits | awk -v m=$GF_MIN_GPU_MIB '\$1>=m' | wc -l) -ge $GF_MIN_GPUS ]"
check "Kernel module $(loaded_version) = userspace $USR"  test "$(loaded_version)" = "$USR"
check "nouveau not loaded"                                bash -c "! lsmod | grep -q '^nouveau'"
check "Persistence mode enabled on every GPU"             bash -c "! nvidia-smi --query-gpu=persistence_mode --format=csv,noheader | grep -vq Enabled"
check "Driver packages held against auto-upgrade"         bash -c "[ \$(apt-mark showhold | grep -c nvidia) -ge 5 ]"
check "No GPU reporting an error state"                   bash -c "! nvidia-smi -q | grep -qiE 'Pending *: *Yes|Retired Pages.*Yes'"
gate 01
nvidia-smi --query-gpu=index,name,memory.total,driver_version,persistence_mode --format=csv
