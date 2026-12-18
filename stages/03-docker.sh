#!/usr/bin/env bash
# STEP: docker
# TITLE: Install Docker with GPU support
# TIME: ~3 min
# WHY: Installs the golden (pinned) versions of Docker and the NVIDIA Container Toolkit so the inference engines can run in containers and use the GPUs, with log rotation so logs cannot fill the disk.
# Proven on: GigaForge_DevQuadGPU1, ledger steps S2.1-S2.5.
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
load_conf; start_log
require_stage driver

if [[ ${GF_MODE:-run} == run ]]; then
  head1 "Step docker · Docker with GPU support"
  . /etc/os-release
  install -m 0755 -d /etc/apt/keyrings
  run_sh "curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --batch --yes --dearmor -o /etc/apt/keyrings/docker.gpg"
  # Release codename read from the OS (resolute on 26.04, noble on 24.04): never hardcoded.
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $VERSION_CODENAME stable" > /etc/apt/sources.list.d/docker.list
  run_sh "curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey | gpg --batch --yes --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg"
  run_sh "curl -fsSL https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list | sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' > /etc/apt/sources.list.d/nvidia-container-toolkit.list"
  run apt_quiet update
  # Exact golden versions (golden.lock), held so 'apt upgrade' cannot move them. Older Docker versions stay in
  # Docker's and NVIDIA's repositories, so these pins keep working for new servers.
  info "Golden versions (config $GOLDEN_ID): Docker $PIN_DOCKER_CE, containerd $PIN_CONTAINERD, NVIDIA Container Toolkit $PIN_NVIDIA_CTK"
  # shellcheck disable=SC2046
  apt_install_golden $(golden_apt_docker) $(golden_apt_ctk)
  # Restart Docker only if its config really changes: a restart stops every running container (engines, gateway).
  before=$(sha256sum /etc/docker/daemon.json 2>/dev/null || true)
  run nvidia-ctk runtime configure --runtime=docker
  # Log rotation: unbounded container logs are the classic disk-full outage.
  run_sh "python3 - <<'PY'
import json, os
p='/etc/docker/daemon.json'; d=json.load(open(p)) if os.path.exists(p) else {}
d['log-driver']='json-file'; d['log-opts']={'max-size':'50m','max-file':'3'}
json.dump(d, open(p,'w'), indent=2)
PY"
  if [[ $(sha256sum /etc/docker/daemon.json) != "$before" ]] || ! docker info 2>/dev/null | grep -qi 'Runtimes:.*nvidia'; then
    running=$(docker ps -q | wc -l || true)
    if [[ $running -gt 0 ]] && ! confirm "Docker must restart to apply its config; $running running container(s) will stop and restart. Continue?" y; then
      die "Not restarting Docker. Re-run stage 02 in a maintenance window."
    fi
    run systemctl restart docker
  else
    info "Docker config unchanged; no restart needed."
  fi
  [[ -n ${SUDO_USER-} ]] && run usermod -aG docker "$SUDO_USER"
  record_version docker "$(docker --version | awk '{print $3}' | tr -d ,)"
  record_version docker-compose "$(docker compose version --short)"
  record_version nvidia-container-toolkit "$(nvidia-ctk --version | awk '/version/{print $NF; exit}')"
  # Docker Hub sometimes times out for a moment: try 3 times before giving up.
  image_ensure "$IMG_HELPER" "small test (Ubuntu)"
fi

head1 "Checking: docker"
N=$(nvidia-smi -L | wc -l || true)
check "Docker daemon active"                         systemctl is-active docker
check "docker compose available"                     docker compose version
check "NVIDIA runtime registered with Docker"        bash -c "docker info 2>/dev/null | grep -qi 'Runtimes:.*nvidia'"
check "Docker, containerd and the NVIDIA toolkit are the golden versions, held" bash -c "for p in $(golden_apt_docker) $(golden_apt_ctk); do v=\$(dpkg-query -W -f='\${Version}' \${p%%=*}) && v=\${v#*:} && [ \"\${v%%-*}\" = \"\${p#*=}\" ] && apt-mark showhold | grep -qx \${p%%=*} || exit 1; done"
check "Log rotation configured"                      bash -c "jq -e '.\"log-opts\".\"max-size\"' /etc/docker/daemon.json"
check "Container sees all $N GPUs"                   bash -c "[ \$(docker run --rm --gpus all $IMG_HELPER nvidia-smi -L | wc -l) -eq $N ]"
check "Container limited to GPU 0 sees exactly one"  bash -c "[ \$(docker run --rm --gpus '\"device=0\"' $IMG_HELPER nvidia-smi -L | wc -l) -eq 1 ]"
gate
