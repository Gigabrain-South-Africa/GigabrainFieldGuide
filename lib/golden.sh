# shellcheck shell=bash
# GigaFrost runbook: the golden config (golden.lock). Sourced by lib/common.sh.
# Every install goes through these helpers, so nothing is installed at "latest" and every server gets the same bits.

GF_GOLDEN=${GF_GOLDEN:-$GF_ROOT/golden.lock}
if [[ -f $GF_GOLDEN ]]; then
  # shellcheck source=/dev/null
  source "$GF_GOLDEN"
else
  echo "golden.lock is missing next to this tool ($GF_GOLDEN). Download the tool again." >&2; exit 1
fi

# The packages each apt pin covers (golden.lock key -> packages).
golden_apt_docker() { echo "docker-ce=$PIN_DOCKER_CE docker-ce-cli=$PIN_DOCKER_CE containerd.io=$PIN_CONTAINERD docker-buildx-plugin=$PIN_BUILDX docker-compose-plugin=$PIN_COMPOSE"; }
golden_apt_ctk() { echo "nvidia-container-toolkit=$PIN_NVIDIA_CTK nvidia-container-toolkit-base=$PIN_NVIDIA_CTK libnvidia-container1=$PIN_NVIDIA_CTK libnvidia-container-tools=$PIN_NVIDIA_CTK"; }

# upstream_of VERSION: the upstream part of a Debian version (5:29.10.2-1~ubuntu.24.04~noble -> 29.10.2).
upstream_of() { local v=${1#*:}; echo "${v%%-*}"; }

# apt_golden PKG UPSTREAM: the full apt version of PKG whose upstream part is UPSTREAM, or nothing.
apt_golden() {
  apt-cache madison "$1" 2>/dev/null | awk -F'|' '{gsub(/ /,"",$2); print $2}' |
    while read -r v; do [[ $(upstream_of "$v") == "$2" ]] && { echo "$v"; break; }; done
}

# apt_matches "pkg=UPSTREAM ...": all of them are installed at exactly that upstream version.
apt_matches() {
  local spec have
  for spec in "$@"; do
    have=$(dpkg-query -W -f='${Version}' "${spec%%=*}" 2>/dev/null) || return 1
    [[ $(upstream_of "$have") == "${spec#*=}" ]] || return 1
  done
}

# apt_install_golden "pkg=UPSTREAM ...": installs exactly those versions (downgrading if needed) and holds them.
apt_install_golden() {
  local spec pkg want full args=() held=()
  if apt_matches "$@"; then
    info "Already the golden versions."
    for spec in "$@"; do held+=("${spec%%=*}"); done
    run apt-mark hold "${held[@]}"; return 0
  fi
  if command -v docker >/dev/null 2>&1 && [[ $(docker ps -q 2>/dev/null | wc -l) -gt 0 ]]; then
    confirm "Some of these packages change version, which restarts Docker: $(docker ps -q | wc -l) running container(s) stop and restart. Continue?" y ||
      die "Nothing was changed. Run this step again in a maintenance window."
  fi
  for spec in "$@"; do
    pkg=${spec%%=*}; want=${spec#*=}
    full=$(apt_golden "$pkg" "$want")
    [[ -n $full ]] || die "The golden version $want of $pkg is not offered by apt on this server (Ubuntu $(. /etc/os-release; echo "$VERSION_ID")). Nothing was installed. Tell your Gigabrain contact: the golden config ($GOLDEN_ID) needs an update for this Ubuntu release."
    args+=("$pkg=$full"); held+=("$pkg")
  done
  run apt-mark unhold "${held[@]}" >/dev/null 2>&1 || true
  run apt_quiet install --allow-downgrades "${args[@]}"
  run apt-mark hold "${held[@]}"
}

# ---- images -----------------------------------------------------------------------------
digest_of() { [[ $1 =~ @(sha256:[0-9a-f]{64})$ ]] && echo "${BASH_REMATCH[1]}"; }
is_pinned() { [[ -n $(digest_of "$1") ]]; }

# require_pinned NAME REF: an override (e.g. GF_VLLM_IMAGE in the answers file) must also name a digest.
require_pinned() {
  is_pinned "$2" || die "$1=$2 is not pinned. Images must name an exact digest (name:tag@sha256:...), so the server runs exactly what was checked. Use the golden value (see golden.lock) or add the digest, then run the step again."
  [[ $2 == "$(golden_value_for "$1")" ]] || warn "$1 is set by hand to $2, not the golden image. This server is off the golden config ($GOLDEN_ID)."
}
golden_value_for() { case $1 in GF_VLLM_IMAGE) echo "$IMG_VLLM" ;; GF_VLLM_QWEN4_IMAGE) echo "$IMG_VLLM_QWEN4" ;; GF_GATEWAY_IMAGE) echo "$IMG_GATEWAY" ;; GF_PROXY_IMAGE) echo "$IMG_PROXY" ;; esac; }

# image_present REF: the image with exactly this digest is on the server.
image_present() {
  local d; d=$(digest_of "$1")
  [[ -n $d ]] || return 1
  docker image inspect --format '{{.Id}} {{range .RepoDigests}}{{.}} {{end}}' "$1" 2>/dev/null | grep -q "$d" && return 0
  # Loaded from a file without its name: found by digest alone. Give it its name back so it runs by name:tag@digest.
  docker image inspect --format '{{.Id}}' "$d" 2>/dev/null | grep -q "$d" || return 1
  docker tag "$d" "${1%@*}" >/dev/null 2>&1 || true
  docker image inspect "$1" >/dev/null 2>&1
}

# image_ensure REF "nice name": pull by digest if missing; refuse anything that does not carry the digest.
image_ensure() {
  is_pinned "$1" || die "Internal error: image $1 has no digest."
  if image_present "$1"; then info "$2 image is already on this server (${1##*@sha256:}); matches the golden config."; return 0; fi
  info "Downloading the $2 image (${1%@*}, pinned by digest). Large images (about 10 GB) can take up to ~10 minutes."
  local i; for i in 1 2 3; do run docker pull "$1" && break
    [[ $i == 3 ]] && die "Could not download the $2 image ($1) after 3 tries. Check the server can reach the registry (outbound HTTPS), wait a minute and run the step again."
    warn "The registry did not answer; trying again in 20 seconds ($i of 3)."; sleep 20; done
  image_present "$1" || die "The downloaded $2 image does not match the golden digest. Nothing was started."
}

# load_pinned_tar FILE REF: an offline image file is accepted only if it holds exactly the golden image.
load_pinned_tar() {
  run docker load -i "$1"
  image_present "$2" && return 0
  die "The image file $1 does not contain the golden image ($2). It was loaded but will not be used. Ask your Gigabrain contact for the file that matches golden config $GOLDEN_ID."
}

# ---- report: what is installed versus golden.lock (used by 'gigafrost golden' and the self-test) ----
# golden_report: prints one line per component; returns 1 if anything is off golden.
golden_report() {
  local bad=0 line
  g_line() {  # g_line STATUS NAME WANT HAVE
    printf '  %-6s %-26s golden %-22s installed %s\n' "$1" "$2" "$3" "$4"
    [[ $1 == OK || $1 == n/a || $1 == NEWER ]] || bad=1
  }
  g_pkg() {  # g_pkg PKG UPSTREAM
    local have; have=$(dpkg-query -W -f='${Version}' "$1" 2>/dev/null || true)
    if [[ -z $have ]]; then g_line n/a "$1" "$2" "not installed"
    elif [[ $(upstream_of "$have") == "$2" ]]; then
      if apt-mark showhold | grep -qx "$1"; then g_line OK "$1" "$2" "$have (held)"; else g_line NOHOLD "$1" "$2" "$have (not held)"; fi
    else g_line DRIFT "$1" "$2" "$have"; fi
  }
  echo "Golden config $GOLDEN_ID (reviewed $GOLDEN_REVIEWED)"
  for line in $(golden_apt_docker) $(golden_apt_ctk); do g_pkg "${line%%=*}" "${line#*=}"; done
  local drv; drv=$(dpkg-query -W -f='${Version}' "nvidia-driver-$PIN_DRIVER_BRANCH-server-open" 2>/dev/null || true)
  if [[ -z $drv ]]; then g_line n/a "nvidia-driver-$PIN_DRIVER_BRANCH" "$PIN_DRIVER" "not installed"
  elif [[ $(upstream_of "$drv") == "$PIN_DRIVER" ]]; then g_line OK "nvidia-driver-$PIN_DRIVER_BRANCH" "$PIN_DRIVER" "$drv"
  else g_line NEWER "nvidia-driver-$PIN_DRIVER_BRANCH" "$PIN_DRIVER" "$drv (Ubuntu security build, same branch)"; fi
  if command -v docker >/dev/null 2>&1; then
    local name ref c used
    for name in IMG_VLLM IMG_VLLM_QWEN4 IMG_HELPER IMG_GATEWAY IMG_PROXY; do
      ref=${!name}
      if image_present "$ref"; then g_line OK "${name,,}" "${ref##*:}" "on server"; else g_line n/a "${name,,}" "${ref##*:}" "not on server"; fi
    done
    for c in gf-engine giga-frost gigafrost-https; do
      used=$(docker inspect -f '{{.Config.Image}}' "$c" 2>/dev/null) || continue
      if [[ $used == *@sha256:* ]] && grep -qF "${used##*@}" "$GF_GOLDEN"; then g_line OK "container $c" "pinned" "${used##*@}"
      else g_line DRIFT "container $c" "pinned" "$used"; fi
    done
  fi
  local k rev
  for k in 27b qwen4 small; do
    model_info "$k" 2>/dev/null || continue
    [[ -d $M_DIR ]] || continue
    rev=$(head -1 "$M_DIR/.cache/huggingface/download/config.json.metadata" 2>/dev/null || true)
    local want_rev=REV_$k
    if [[ $rev == "${!want_rev}" ]]; then g_line OK "model $k" "${!want_rev:0:12}" "${rev:0:12}"; else g_line DRIFT "model $k" "${!want_rev:0:12}" "${rev:0:12}"; fi
  done
  if [[ -x ${GF_VENV:-/opt/gf/venv}/bin/pip ]]; then
    local hv; hv=$("${GF_VENV:-/opt/gf/venv}/bin/pip" show huggingface_hub 2>/dev/null | awk '/^Version:/{print $2}')
    if [[ $hv == "$PIN_HF_HUB" ]]; then g_line OK huggingface_hub "$PIN_HF_HUB" "$hv"; else g_line DRIFT huggingface_hub "$PIN_HF_HUB" "${hv:-missing}"; fi
  fi
  return $bad
}
