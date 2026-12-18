#!/usr/bin/env bash
# golden-host-install: builds a stand-in for a set-up server inside a container, for the vulnerability scan in
# the "Golden config check" workflow. Same apt sources and the same golden versions as steps 0-3 and 5:
# OS fully updated, Docker + NVIDIA toolkit at the golden versions, the golden driver's userspace libraries
# (the kernel module itself cannot load in a container), WireGuard/ufw, and the hashed hf tool.
# Not for real servers: those use ./gigafrost.
set -euo pipefail
# Use the tool's own code (lib/golden.sh), with small stand-ins for the helpers from lib/common.sh.
GF_ROOT=$(cd "$(dirname "$0")/.." && pwd)
die()  { echo "x $*" >&2; exit 1; }
info() { echo "  $*"; }
warn() { echo "! $*" >&2; }
run()  { echo "+ $*"; "$@"; }
confirm() { return 0; }
export DEBIAN_FRONTEND=noninteractive
apt_quiet() { apt-get -y -q -o Dpkg::Options::=--force-confold "$@"; }
ag() { apt_quiet "$@"; }
# shellcheck source=../lib/golden.sh
source "$GF_ROOT/lib/golden.sh"
. /etc/os-release

ag update; ag full-upgrade
ag install curl ca-certificates gnupg python3-venv jq pciutils wireguard-tools qrencode ufw
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --batch --yes --dearmor -o /etc/apt/keyrings/docker.gpg
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $VERSION_CODENAME stable" > /etc/apt/sources.list.d/docker.list
curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey | gpg --batch --yes --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
curl -fsSL https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list | sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' > /etc/apt/sources.list.d/nvidia-container-toolkit.list
ag update

# Exactly what step 3 does.
# shellcheck disable=SC2046
apt_install_golden $(golden_apt_docker) $(golden_apt_ctk)
# Driver userspace from the golden branch: the golden build, or Ubuntu's newer security build of it (as step 2 does).
drv=nvidia-utils-$PIN_DRIVER_BRANCH-server
v=$(apt_golden "$drv" "$PIN_DRIVER"); [[ -n $v ]] || v=$(apt-cache policy "$drv" | awk '/Candidate:/{print $2}')
ag install --no-install-recommends "$drv=$v" "libnvidia-compute-$PIN_DRIVER_BRANCH-server=$v"

python3 -m venv /opt/gf/venv
/opt/gf/venv/bin/pip install -q --require-hashes -r "$GF_ROOT/tools/requirements-hf.txt"
GF_VENV=/opt/gf/venv golden_report   # the same report as 'gigafrost golden'; fails the build on any DRIFT
rm -rf /var/lib/apt/lists/*
echo "Stand-in server ready: Ubuntu $VERSION_ID, golden config $GOLDEN_ID"
