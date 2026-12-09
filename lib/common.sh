# shellcheck shell=bash
# GigaFrost runbook: shared helpers. Sourced by ./gigafrost and every step in stages/.
# Design rules:
#   - Every stage is idempotent: re-running a finished stage only re-checks it.
#   - Every stage ends in a gate (PASS/FAIL per check). A stage is "done" only when its gate passes.
#   - Nothing is hardcoded to a version: install steps resolve the newest release at run time
#     and write what they resolved to $GF_STATE_DIR/versions.lock.
#   - Every command that changes the system goes through `run`, so it lands in the log verbatim.

set -Eeuo pipefail

GF_ROOT=${GF_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
GF_ETC=${GF_ETC:-/etc/gigafrost}
GF_CONF=${GF_CONF:-$GF_ETC/gigafrost.env}
GF_STATE_DIR=${GF_STATE_DIR:-/var/lib/gigafrost}
GF_LOG_DIR=${GF_LOG_DIR:-/var/log/gigafrost}
GF_NONINTERACTIVE=${GF_NONINTERACTIVE:-0}   # 1 = never prompt; answers come from $GF_CONF or env
GF_AUTO_REBOOT=${GF_AUTO_REBOOT:-0}         # 1 = reboot without asking when a stage needs it

# Minimum hardware this guide supports (checked in preflight and again after the driver):
GF_MIN_GPUS=${GF_MIN_GPUS:-2}               # two GPUs: every model in this guide runs split across a pair
GF_MIN_GPU_MIB=${GF_MIN_GPU_MIB:-45000}     # 48 GB class cards (an L40S reports 46068 MiB)
GF_REQUIREMENT="This guide needs at least two NVIDIA L40S GPUs (48 GB each) in one server. Both models run split across a pair of cards (tensor parallel 2)."

# Friendly name of a step from its number, read from the step's header.
step_name_of() { sed -n 's/^# STEP: //p' "$GF_ROOT"/stages/"$1"-*.sh 2>/dev/null | head -1; }
GF_SELF_NAME=$(sed -n 's/^# STEP: //p' "$0" 2>/dev/null | head -1)

if [[ -t 1 ]]; then C_OK=$'\e[32m'; C_BAD=$'\e[31m'; C_WARN=$'\e[33m'; C_HEAD=$'\e[1;36m'; C_OFF=$'\e[0m'
else C_OK=; C_BAD=; C_WARN=; C_HEAD=; C_OFF=; fi

info()  { printf '%s\n' "  $*"; }
head1() { printf '\n%s== %s ==%s\n' "$C_HEAD" "$*" "$C_OFF"; }
warn()  { printf '%s! %s%s\n' "$C_WARN" "$*" "$C_OFF" >&2; }
die()   { printf '%sx %s%s\n' "$C_BAD" "$*" "$C_OFF" >&2; exit 1; }

require_root() { [[ $EUID -eq 0 ]] || die "Run with sudo: sudo $0 $*"; }

# Start logging for a stage: everything printed also goes to the stage log.
start_log() {
  local stage=$1
  mkdir -p "$GF_LOG_DIR" "$GF_STATE_DIR" "$GF_ETC"
  GF_LOG="$GF_LOG_DIR/$stage-$(date -u +%Y%m%dT%H%M%SZ).log"
  exec > >(tee -a "$GF_LOG") 2>&1
  info "log: $GF_LOG"
}

# run CMD...: print and execute a command that changes the system.
run() {
  printf '%s+ %s%s\n' "$C_HEAD" "$*" "$C_OFF"
  "$@"
}
# run_sh 'shell string': same, for pipelines.
run_sh() {
  printf '%s+ %s%s\n' "$C_HEAD" "$1" "$C_OFF"
  bash -o pipefail -c "$1"
}

# ---- configuration and guided questions -----------------------------------
# shellcheck disable=SC1090
load_conf() { [[ -f $GF_CONF ]] && { set -a; source "$GF_CONF"; set +a; }; return 0; }

save_conf() {  # save_conf KEY VALUE
  local k=$1 v=$2
  mkdir -p "$GF_ETC"; touch "$GF_CONF"; chmod 600 "$GF_CONF"
  if grep -q "^$k=" "$GF_CONF"; then sed -i "s|^$k=.*|$k=$(printf '%q' "$v")|" "$GF_CONF"
  else printf '%s=%q\n' "$k" "$v" >> "$GF_CONF"; fi
  printf -v "$k" '%s' "$v"; export "${k?}"
}

# ask KEY "Question" DEFAULT [regex]
# Uses an existing value (env or config) without prompting; in non-interactive mode uses the default.
ask() {
  local k=$1 q=$2 def=${3-} re=${4-} ans
  if [[ -n ${!k-} ]]; then info "$q -> ${!k} (from config)"; return 0; fi
  if [[ $GF_NONINTERACTIVE == 1 ]]; then
    [[ -n $def ]] || die "$k is required in $GF_CONF (non-interactive mode): $q"
    save_conf "$k" "$def"; info "$q -> $def (default)"; return 0
  fi
  while true; do
    read -r -p "  ? $q [${def}]: " ans </dev/tty || true
    ans=${ans:-$def}
    if [[ -z $re || $ans =~ $re ]]; then save_conf "$k" "$ans"; return 0; fi
    warn "'$ans' is not valid here, try again."
  done
}

# confirm "Question" [default y|n]  -> returns 0 for yes
confirm() {
  local q=$1 def=${2:-y} ans
  if [[ $GF_NONINTERACTIVE == 1 ]]; then [[ $def == y ]]; return; fi
  read -r -p "  ? $q [$( [[ $def == y ]] && echo Y/n || echo y/N )]: " ans </dev/tty || true
  ans=${ans:-$def}; [[ $ans =~ ^[Yy] ]]
}

# ---- checks and gates ----------------------------------------------------------
GF_FAILS=0; GF_CHECKS=0
# check "description" CMD...   (command must exit 0 to pass; output hidden unless it fails)
check() {
  local d=$1; shift; local out
  GF_CHECKS=$((GF_CHECKS+1))
  if out=$("$@" 2>&1); then printf '  %sPASS%s  %s\n' "$C_OK" "$C_OFF" "$d"
  else GF_FAILS=$((GF_FAILS+1)); printf '  %sFAIL%s  %s\n' "$C_BAD" "$C_OFF" "$d"; [[ -n $out ]] && printf '        %s\n' "${out//$'\n'/$'\n        '}"; fi
  return 0
}
gate() {  # gate STAGE_ID  -> records pass, or exits non-zero
  local s=$1
  head1 "Result for step '$(step_name_of "$s")': $((GF_CHECKS-GF_FAILS)) of $GF_CHECKS checks passed"
  if [[ $GF_FAILS -eq 0 ]]; then
    date -u +%FT%TZ > "$GF_STATE_DIR/$s.passed"
    printf '  %sStep %s is done.%s' "$C_OK" "'$(step_name_of "$s")'" "$C_OFF"
    [[ ${GF_MODE:-run} == run ]] && printf ' Next: sudo ./gigafrost continue'; printf '\n'
  else
    rm -f "$GF_STATE_DIR/$s.passed"
    printf '  %sStep %s is NOT done.%s  fix the FAIL lines above (each says what is wrong), then redo this step: sudo ./gigafrost setup %s\n' "$C_BAD" "$s" "$C_OFF" "$(step_name_of "$s")"
    exit 1
  fi
}
stage_passed() { [[ -f $GF_STATE_DIR/$1.passed ]]; }
require_stage() { stage_passed "$1" || die "Step '$(step_name_of "$1")' is not done yet. Do it first: sudo ./gigafrost setup $(step_name_of "$1")"; }

# record_version COMPONENT VALUE: what "latest" resolved to on this run.
record_version() {
  local f=$GF_STATE_DIR/versions.lock
  touch "$f"; sed -i "/^$1\t/d" "$f"
  printf '%s\t%s\t%s\n' "$1" "$2" "$(date -u +%FT%TZ)" >> "$f"
}

# ---- reboots ---------------------------------------------------------------------
# reboot_if_needed STAGE "reason": a stage that needs a reboot stops here; re-running the stage after boot continues.
reboot_if_needed() {
  local s=$1 why=$2
  head1 "Reboot needed: $why"
  info "After the reboot, log in again and carry on with: sudo ./gigafrost continue"
  if [[ $GF_AUTO_REBOOT == 1 ]] || confirm "Reboot now?" y; then run systemctl reboot; exit 0
  else die "Reboot when you are ready (sudo reboot), then carry on with: sudo ./gigafrost continue"; fi
}

apt_quiet() { DEBIAN_FRONTEND=noninteractive apt-get -y -q -o Dpkg::Options::=--force-confold "$@"; }
gpu_count_pci()  { lspci -nn | grep -iE '(3D|VGA) controller.*\[10de:' -c || true; }
gpu_count_l40s() { lspci -nn | grep -c '\[10de:26b9\]' || true; }   # 10de:26b9 = NVIDIA L40S
