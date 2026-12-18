#!/usr/bin/env bash
# STEP: driver
# TITLE: Install the NVIDIA driver
# TIME: ~5 min + 1 reboot
# WHY: Installs the golden (pinned, security-checked) NVIDIA data-centre driver, keeps the GPUs initialised between jobs, and locks the driver so automatic updates cannot break it.
# Proven on: GigaForge_DevQuadGPU1, ledger steps S1.1-S1.9 (595 -> 620.70.06).
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
load_conf; start_log
require_stage vpn

driver_pkgs() {   # every installed package built from an nvidia-graphics-drivers-* source
  dpkg-query -W -f='${Package} ${source:Package}\n' 2>/dev/null | awk '$2 ~ /^nvidia-graphics-drivers-/ {print $1}'
}
loaded_version() { sed -n 's/.*Kernel Module for x86_64 *\([0-9.]*\).*/\1/p' /proc/driver/nvidia/version 2>/dev/null; }

if [[ ${GF_MODE:-run} == run ]]; then
  head1 "Step driver · NVIDIA driver"
  run apt_quiet update
  # The golden driver: branch and version come from golden.lock, never "newest in the archive".
  PKG=nvidia-driver-$PIN_DRIVER_BRANCH-server-open; BR=$PIN_DRIVER_BRANCH
  CAND=$(apt_golden "$PKG" "$PIN_DRIVER")
  if [[ -z $CAND ]]; then
    # Ubuntu keeps only the newest build of a branch: the golden build may have been replaced by a security update.
    CAND=$(apt-cache policy "$PKG" | awk '/Candidate:/{print $2}')
    [[ -n $CAND && $CAND != "(none)" ]] || die "$PKG is not offered by apt on this server. The golden config ($GOLDEN_ID) needs an update for this Ubuntu release; tell your Gigabrain contact."
    dpkg --compare-versions "$(upstream_of "$CAND")" gt "$PIN_DRIVER" || die "apt offers $PKG $CAND, older than the golden $PIN_DRIVER. Run: sudo apt-get update, then this step again."
    [[ ${GF_GOLDEN_STRICT:-0} == 1 ]] && die "The golden driver build $PIN_DRIVER is no longer offered by Ubuntu (it now offers $CAND, a newer build of the same branch). GF_GOLDEN_STRICT=1 is set, so nothing was installed."
    warn "The golden driver build $PIN_DRIVER is no longer in the Ubuntu archive; installing Ubuntu's newer build of the same branch, $CAND (security updates). 'sudo ./gigafrost golden' reports it as NEWER."
  fi
  info "Golden driver: $PKG $CAND (golden config $GOLDEN_ID)"

  if [[ $(dpkg-query -W -f='${Version}' "$PKG" 2>/dev/null || true) == "$CAND" ]]; then
    info "$PKG $CAND is already installed."
  else
    held=$(apt-mark showhold | grep -E '^(nvidia|libnvidia|xserver-xorg-video-nvidia)-' || true)
    [[ -n $held ]] && run apt-mark unhold $held
    old=$(dpkg-query -W -f='${Package} ${source:Package}\n' 2>/dev/null | awk -v keep="nvidia-graphics-drivers-$BR-server" '$2 ~ /^nvidia-graphics-drivers-/ && $2 != keep {print $1}')
    if [[ -n $old ]]; then info "Removing other driver branch packages first."; run apt_quiet purge $old; fi
    run apt_quiet install --allow-downgrades "$PKG=$CAND"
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

  want=$(upstream_of "$CAND")
  if [[ $(loaded_version) != "$want" ]]; then
    reboot_if_needed x "driver $want is installed but not loaded yet"
  fi
  run systemctl restart nvidia-persistenced
fi

head1 "Checking: driver"
PCI=$(gpu_count_pci)
USR=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1 || true)
check "nvidia-smi runs"                                   nvidia-smi -L
check "GPUs seen by driver = GPUs on PCI bus ($PCI)"      bash -c "[ \$(nvidia-smi -L | wc -l) -eq $PCI ]"
check "At least $GF_MIN_GPUS GPUs with >= 48 GB class memory" bash -c "[ \$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits | awk -v m=$GF_MIN_GPU_MIB '\$1>=m' | wc -l) -ge $GF_MIN_GPUS ]"
check "Kernel module $(loaded_version) = userspace $USR"  test "$(loaded_version)" = "$USR"
check "nouveau not loaded"                                bash -c "! lsmod | grep -q '^nouveau'"
check "Persistence mode enabled on every GPU"             bash -c "! nvidia-smi --query-gpu=persistence_mode --format=csv,noheader | grep -vq Enabled"
check "Driver is the golden branch $PIN_DRIVER_BRANCH, build $PIN_DRIVER or a newer Ubuntu security build" bash -c "v=\$(dpkg-query -W -f='\${Version}' nvidia-driver-$PIN_DRIVER_BRANCH-server-open) && dpkg --compare-versions \"\${v%%-*}\" ge $PIN_DRIVER"
check "Driver packages held against auto-upgrade"         bash -c "[ \$(apt-mark showhold | grep -c nvidia) -ge 5 ]"
check "No GPU reporting an error state"                   bash -c "! nvidia-smi -q | grep -qiE 'Pending *: *Yes|Retired Pages.*Yes'"
gate
nvidia-smi --query-gpu=index,name,memory.total,driver_version,persistence_mode --format=csv
