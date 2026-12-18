# shellcheck shell=bash
# GigaFrost runbook: shared helpers. Sourced by ./gigafrost and every step in stages/.
# Design rules:
#   - Every stage is idempotent: re-running a finished stage only re-checks it.
#   - Every stage ends in a gate (PASS/FAIL per check). A stage is "done" only when its gate passes.
#   - Nothing is hardcoded to a version: install steps resolve the newest release at run time
#     and write what they resolved to $GF_STATE_DIR/versions.lock.
#   - Every command that changes the system goes through `run`, so it lands in the log verbatim.

set -Eeuo pipefail
# Never stop without saying why: any unexpected failure prints where it happened and what to send us.
trap 'rc=$?; printf "\nx The step stopped unexpectedly (%s, line %s, exit code %s). Nothing after this ran.\n  Run the same command again; if this repeats, send this line and the newest log in /var/log/gigafrost/ to Gigabrain.\n" "$(basename "${BASH_SOURCE[0]:-$0}")" "$LINENO" "$rc" >&2' ERR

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

# The step this script is (read from its own "# STEP:" header). Progress is stored by step NAME,
# so steps can be renumbered without losing a server's progress.
STEP=$(sed -n 's/^# STEP: //p' "$0" 2>/dev/null | head -1 || true)

if [[ -t 1 ]]; then C_OK=$'\e[32m'; C_BAD=$'\e[31m'; C_WARN=$'\e[33m'; C_HEAD=$'\e[1;36m'; C_OFF=$'\e[0m'; C_ASK=$'\e[1;33m'; C_BOK=$'\e[1;32m'; C_BBAD=$'\e[1;31m'
else C_OK=; C_BAD=; C_WARN=; C_HEAD=; C_OFF=; C_ASK=; C_BOK=; C_BBAD=; fi
GF_RULE='------------------------------------------------------------------------'
# A question waiting for the person: blank line, then a bold yellow ">>" line, so it never blends into the text above.
pr() { printf '\n  %s>> %s%s ' "$C_ASK" "$1" "$C_OFF"; }

info()  { printf '%s\n' "  $*"; }
head1() { printf '\n%s== %s ==%s\n' "$C_HEAD" "$*" "$C_OFF"; }
warn()  { printf '%s! %s%s\n' "$C_WARN" "$*" "$C_OFF" >&2; }
die()   {
  printf '%sx %s%s\n' "$C_BAD" "$*" "$C_OFF" >&2
  # Inside a step: tell people how to change a saved answer (guided mode reuses answers).
  [[ -n ${STEP-} && ${GF_MODE:-run} == run && -z ${GF_NO_ANSWER_HINT-} && ${GF_AGENT-} != 1 ]] && printf '  To change any answer you gave, run: sudo ./gigafrost setup %s\n' "$STEP" >&2
  exit 1
}

require_root() { [[ $EUID -eq 0 ]] || die "Run with sudo: sudo $0 $*"; }

# Start logging for a stage: everything printed also goes to the stage log.
start_log() {
  mkdir -p "$GF_LOG_DIR" "$GF_STATE_DIR" "$GF_ETC"
  GF_LOG="$GF_LOG_DIR/$STEP-$(date -u +%Y%m%dT%H%M%SZ).log"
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
  local q; if [[ $v =~ ^[A-Za-z0-9_.,/:@+=-]*$ ]]; then q=$v; else q=$(printf '%q' "$v"); fi   # 0,1 stays 0,1 (not 0\,1)
  if grep -q "^$k=" "$GF_CONF"; then
    local tmp; tmp=$(mktemp); K=$k Q=$q awk -F= -v OFS== '$1==ENVIRON["K"]{print ENVIRON["K"], ENVIRON["Q"]; next} {print}' "$GF_CONF" > "$tmp"
    cat "$tmp" > "$GF_CONF"; rm -f "$tmp"     # rewrite in place: keeps mode 600 and any bind mount
  else printf '%s=%s\n' "$k" "$q" >> "$GF_CONF"; fi
  printf -v "$k" '%s' "$v"; export "${k?}"
}

# ask KEY "Question" DEFAULT [regex] [hint shown when the answer is not valid]
# Guided/continue mode reuses a saved answer without asking. "setup <step>" (GF_EXPLICIT=1) asks again
# with the saved answer as the suggestion, so a wrong answer can always be corrected by re-running the step.
ask() {
  local k=$1 q=$2 def=${3-} re=${4-} hint=${5-} ans tries=0
  if [[ -n ${!k-} ]]; then
    if [[ ${GF_EXPLICIT:-0} != 1 || $GF_NONINTERACTIVE == 1 ]]; then
      # An answer given in the environment is saved too, so later runs need no variables.
      grep -q "^$k=" "$GF_CONF" 2>/dev/null || save_conf "$k" "${!k}"
      info "$q -> ${!k} (saved answer)"; return 0
    fi
    def=${!k}
  fi
  # Fast mode (chosen once in guided mode): take the suggested answer without asking.
  if [[ ${GF_ACCEPT_DEFAULTS:-0} == 1 && -n $def && ${GF_EXPLICIT:-0} != 1 && $GF_NONINTERACTIVE != 1 ]]; then
    save_conf "$k" "$def"; info "$q -> $def (suggested answer, fast mode)"; return 0
  fi
  if [[ $GF_NONINTERACTIVE == 1 ]]; then
    [[ -n $def ]] || die "$k is required in $GF_CONF (non-interactive mode): $q"
    save_conf "$k" "$def"; info "$q -> $def (default)"; return 0
  fi
  while true; do
    if [[ -n $def ]]; then { pr "$q [press Enter for: $def]: "; read -r ans </dev/tty; } 2>/dev/null || die "No answer received (the input closed). Nothing was changed by this question. Run the command again in a normal terminal."
    else { pr "$q: "; read -r ans </dev/tty; } 2>/dev/null || die "No answer received (the input closed). Nothing was changed by this question. Run the command again in a normal terminal."; fi
    ans=$(xargs <<<"$ans" 2>/dev/null || echo "$ans")   # trim spaces around the answer
    ans=${ans:-$def}
    if [[ -n $ans && -n $re && ! $ans =~ $re ]]; then   # forgive capitals and stray spaces: "VLLM", " 0 , 1 "
      local alt=${ans,,}; alt=${alt// /}; [[ $alt =~ $re ]] && { info "Saved as: $alt"; ans=$alt; }
    fi
    if [[ -n $ans ]] && [[ -z $re || $ans =~ $re ]]; then save_conf "$k" "$ans"; return 0; fi
    tries=$((tries+1))
    [[ $tries -ge 3 ]] && die "Stopped after 3 tries. Nothing was changed by this question. Run the step again when you have the answer."
    if [[ -z $ans ]]; then warn "This question has no default: type an answer, then press Enter."
    else warn "'$ans' is not valid here.${hint:+ $hint}"; fi
  done
}

# confirm "Question" [default y|n]  -> returns 0 for yes
confirm() {
  local q=$1 def=${2:-y} ans tries=0
  if [[ $GF_NONINTERACTIVE == 1 ]]; then [[ $def == y ]]; return; fi
  while true; do
    { pr "$q [$( [[ $def == y ]] && echo 'Enter = yes, n = no' || echo 'Enter = no, y = yes' )]: "; read -r ans </dev/tty; } 2>/dev/null || die "No answer received (the input closed). Nothing more was changed. Run the command again in a normal terminal."
    ans=$(xargs <<<"$ans" 2>/dev/null || echo "$ans"); ans=${ans:-$def}
    case ${ans,,} in y|yes) return 0 ;; n|no) return 1 ;; esac
    tries=$((tries+1))
    [[ $tries -ge 3 ]] && die "Stopped after 3 tries: this question needs y or n. Nothing more was changed. Run the step again."
    warn "Please type y or n."
  done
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
gate() {  # records the step as done, or exits non-zero
  if [[ $GF_FAILS -eq 0 ]]; then
    rm -f "$GF_STATE_DIR/$STEP.skipped" "$GF_STATE_DIR/$STEP.restarted"; date -u +%FT%TZ > "$GF_STATE_DIR/$STEP.passed"
    printf '\n%s%s\n  DONE: step %s  (%s of %s checks passed)\n%s%s\n' "$C_BOK" "${GF_RULE//-/=}" "$STEP" "$((GF_CHECKS-GF_FAILS))" "$GF_CHECKS" "${GF_RULE//-/=}" "$C_OFF"
    [[ ${GF_MODE:-run} == run && -z ${GF_GUIDED-} ]] && printf '  Next: sudo gigafrost\n'
    return 0
  else
    rm -f "$GF_STATE_DIR/$STEP.passed"
    printf '\n%s%s\n  NOT DONE: step %s  (%s of %s checks failed)\n%s%s\n' "$C_BBAD" "${GF_RULE//-/=}" "$STEP" "$GF_FAILS" "$GF_CHECKS" "${GF_RULE//-/=}" "$C_OFF"
    printf '  Fix the FAIL lines above (each says what is wrong), then run: sudo gigafrost setup %s\n' "$STEP"
    exit 1
  fi
}
# Optional steps the user declines are recorded as skipped (counts as done; "setup <step>" turns them on later).
skip_step() {
  date -u +%FT%TZ > "$GF_STATE_DIR/$STEP.skipped"; rm -f "$GF_STATE_DIR/$STEP.passed"
  printf '  %sStep %s skipped.%s %s Turn it on later with: sudo ./gigafrost setup %s\n' "$C_WARN" "'$STEP'" "$C_OFF" "$1" "$STEP"
  exit 0
}
stage_passed()  { [[ -f $GF_STATE_DIR/$1.passed ]]; }
stage_skipped() { [[ -f $GF_STATE_DIR/$1.skipped ]]; }
stage_done()    { stage_passed "$1" || stage_skipped "$1"; }
require_stage() { stage_passed "$1" || GF_NO_ANSWER_HINT=1 die "Step '$1' is not done yet. Do it first: sudo ./gigafrost setup $1"; }

# record_version COMPONENT VALUE: what was installed on this run, with the golden config it came from.
record_version() {
  local f=$GF_STATE_DIR/versions.lock
  touch "$f"; sed -i "/^$1\t/d" "$f"
  printf '%s\t%s\t%s\t%s\n' "$1" "$2" "golden ${GOLDEN_ID:-none}" "$(date -u +%FT%TZ)" >> "$f"
}

# ---- reboots ---------------------------------------------------------------------
# reboot_if_needed STAGE "reason": a stage that needs a reboot stops here; re-running the stage after boot continues.
reboot_if_needed() {
  local s=$1 why=$2
  head1 "The server must restart now"
  info "Why: $why."
  info "What happens: your connection closes. Wait about 1 minute, log in again with the same ssh command,"
  info "then run:  sudo gigafrost   (works from any folder; the login screen reminds you)"
  info "Your answers and progress are kept."
  if [[ ${GF_AGENT-} == 1 && $GF_AUTO_REBOOT != 1 ]]; then
    die "Human checkpoint: the server must reboot ($why). Ask the person if it may reboot now. If yes: sudo ./gigafrost agent set GF_AUTO_REBOOT=yes && sudo ./gigafrost agent run"
  fi
  if [[ $GF_AUTO_REBOOT == 1 ]] || confirm "Restart the server now?" y; then
    [[ ${GF_AGENT-} == 1 ]] && echo "AGENT-REBOOTING: the server restarts now. Wait 2 minutes, reconnect, run: sudo ./gigafrost agent run"
    info ""; info ">>> Restarting now. Log in again in about 1 minute and run: sudo gigafrost"
    mkdir -p "$GF_STATE_DIR"; touch "$GF_STATE_DIR/${STEP:-$s}.restarted"   # progress shows "run again to finish"
    run systemctl reboot; sleep 600; exit 0     # wait for the shutdown: never run on into the next step
  else die "Not restarted. When you are ready run: sudo reboot . Then log in again and run: sudo gigafrost"; fi
}

apt_quiet() { DEBIAN_FRONTEND=noninteractive apt-get -y -q -o Dpkg::Options::=--force-confold "$@"; }
gpu_count_pci()  { lspci -nn | grep -iE '(3D|VGA) controller.*\[10de:' -c || true; }
gpu_count_l40s() { lspci -nn | grep -c '\[10de:26b9\]' || true; }   # 10de:26b9 = NVIDIA L40S

# ---- small validators used by questions ------------------------------------------
is_ipv4()   { [[ $1 =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] && python3 -c "import ipaddress,sys;ipaddress.IPv4Address(sys.argv[1])" "$1" 2>/dev/null; }
is_private_ip() { python3 -c "import ipaddress,sys;sys.exit(0 if ipaddress.ip_address(sys.argv[1]).is_private else 1)" "$1" 2>/dev/null; }
is_cidr()   { python3 -c "import ipaddress,sys;ipaddress.ip_network(sys.argv[1],strict=False)" "$1" 2>/dev/null; }
ip_in_cidr() { python3 -c "import ipaddress,sys;sys.exit(0 if ipaddress.ip_address(sys.argv[1]) in ipaddress.ip_network(sys.argv[2],strict=False) else 1)" "$1" "$2" 2>/dev/null; }
# The address the current SSH session comes from (empty only on a real console).
# sudo removes SSH_CLIENT from the environment, so walk up the process tree and read it
# from the first ancestor that still has it.
ssh_client_ip() {
  [[ -n ${GF_SSH_CLIENT_IP-} ]] && { echo "$GF_SSH_CLIENT_IP"; return 0; }   # set by "agent run" for its background unit
  local p=$$ c
  while [[ $p -gt 1 ]]; do
    c=$(tr '\0' '\n' < "/proc/$p/environ" 2>/dev/null | sed -n 's/^SSH_CONNECTION=//p;s/^SSH_CLIENT=//p' | head -1 || true)
    [[ -n $c ]] && { echo "${c%% *}"; return 0; }
    p=$(awk '{print $4}' "/proc/$p/stat" 2>/dev/null || echo 1)
  done
  echo ""
}
# Public DNS lookup (bypasses this server's resolver cache): prints A records.
public_dns_a() { curl -fsS -m 10 -H 'accept: application/dns-json' "https://cloudflare-dns.com/dns-query?name=$1&type=A" | jq -r '.Answer[]? | select(.type==1) | .data'; }
# Is this IP one of Cloudflare's proxy addresses? (ranges fetched live)
cloudflare_ranges() { curl -fsS -m 10 https://www.cloudflare.com/ips-v4; echo; }
is_cloudflare_ip() { python3 -c "
import ipaddress,sys
ip=ipaddress.ip_address(sys.argv[1]); nets=[ipaddress.ip_network(l.strip()) for l in sys.stdin if l.strip()]
sys.exit(0 if any(ip in n for n in nets) else 1)" "$1" < <(cloudflare_ranges); }
# True if the firewall lets the current SSH session's address in on port 22 (or we're on the console).
ssh_session_allowed() {
  local me; me=$(ssh_client_ip); [[ -z $me ]] && return 0
  ufw status | awk '$1=="22/tcp" && $2=="ALLOW" {print $3}' | { while read -r n; do ip_in_cidr "$me" "$n" && exit 0; done; exit 1; }
}

# ---- golden config: pinned versions of everything installed (golden.lock) ----
# shellcheck source=lib/golden.sh
source "$GF_ROOT/lib/golden.sh"
