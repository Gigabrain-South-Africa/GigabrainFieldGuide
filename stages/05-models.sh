#!/usr/bin/env bash
# STEP: models
# TITLE: Download the AI models
# TIME: ~15 to 40 min (27B is ~29 GB, Qwen4 is ~57 GB); seconds when they are already there
# WHY: Downloads the model files you chose from Hugging Face, at the exact revision in the golden config (golden.lock). The download runs as a background service, so a dropped connection or a closed terminal cannot ruin it, and running this step again carries on where it stopped. Afterwards every file is checked for presence and size.
# Proven on: GigaForge_DevQuadGPU1, ledger steps S4.1, S4.2 and S10.x.
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
source "$(dirname "$(readlink -f "$0")")/../lib/engine.sh"
load_conf; start_log
require_stage docker

selected_models() {  # which models this step looks after
  case ${GF_ENGINE_MODELS-} in
    27b) echo 27b ;; qwen4) echo qwen4 ;; small) echo small ;; both) echo "27b qwen4" ;;
    *) local k out=; for k in 27b qwen4 small; do model_info $k && [[ -d $M_DIR ]] && out+="$k "; done; echo "${out:-27b qwen4}" ;;
  esac
}
gb() { awk -v b="$1" 'BEGIN{printf "%.1f", b/1073741824}'; }
unit_state() { systemctl show -p ActiveState --value "$1" 2>/dev/null || echo inactive; }
unit_busy() { case $(unit_state "$1") in active|activating|reloading|deactivating) return 0 ;; *) return 1 ;; esac; }

# Ask Hugging Face for the size of every file in the golden revision of the model: prints "SHA TOTAL_BYTES".
golden_revision() {  # golden_revision REPO MANIFEST_PATH REVISION
  HF_TOKEN=${GF_ENGINE_HF_TOKEN-} "$GF_VENV/bin/python" - "$1" "$2" "$3" <<'PY'
import json, os, sys
from huggingface_hub import HfApi
i = HfApi().model_info(sys.argv[1], revision=sys.argv[3], files_metadata=True)
sizes = {s.rfilename: s.size for s in i.siblings if s.size is not None}
os.makedirs(os.path.dirname(sys.argv[2]), exist_ok=True)
json.dump(sizes, open(sys.argv[2], "w"))
print(i.sha, sum(sizes.values()))
PY
}

download_model() {  # download_model KEY
  model_info "$1"
  local base unit rev sha total have remaining free local_sha want_var=REV_$1
  local want=${!want_var}
  [[ $want =~ ^[0-9a-f]{40}$ ]] || die "golden.lock has no pinned revision for model $1 (REV_$1). Download the tool again."
  base=$(basename "$M_DIR"); unit=gf-dl-$1
  head1 "Model: $M_LABEL"
  mkdir -p "$M_DIR"
  if ! rev=$(golden_revision "$M_REPO" "$GF_STATE_DIR/models/$base.sizes.json" "$want" 2>/dev/null); then
    if ! unit_busy "$unit" && ! model_problem "$1" >/dev/null && [[ $(head -1 "$M_DIR/.cache/huggingface/download/config.json.metadata" 2>/dev/null) == "$want" ]]; then
      warn "Could not reach Hugging Face. The copy on this server is the golden revision and complete, so it is kept."
      return 0
    fi
    die "Could not reach Hugging Face (huggingface.co) to look up $M_REPO. Check this server's internet connection (and the token, if you gave one), then run: sudo ./gigafrost setup models"
  fi
  read -r sha total <<<"$rev"
  local_sha=$(head -1 "$M_DIR/.cache/huggingface/download/config.json.metadata" 2>/dev/null || true)
  info "Golden revision: ${sha:0:12} ($(gb "$total") GB, golden config $GOLDEN_ID)"
  if ! unit_busy "$unit" && [[ $local_sha == "$sha" ]] && ! model_problem "$1" >/dev/null; then
    info "Already downloaded, complete and at the golden revision. Nothing to download."
    record_version "model-$1" "$M_REPO@$sha"; return 0
  fi
  if unit_busy "$unit"; then
    info "A download of this model is already running in the background (started earlier). Watching it."
  else
    have=$(du -sb "$M_DIR" | cut -f1); remaining=$(( total > have ? total - have : 0 ))
    free=$(df --output=avail -B1 "$GF_MODELS_DIR" | tail -1)
    info "Still to download: about $(gb "$remaining") GB. Free disk space: $(gb "$free") GB."
    (( free > remaining + 20*1073741824 )) || die "Not enough disk space: about $(gb "$remaining") GB to download, plus 20 GB to keep free for the engine images and logs, but only $(gb "$free") GB is free on $GF_MODELS_DIR. Free up space or add a disk, then run: sudo ./gigafrost setup models"
    systemctl reset-failed "$unit" 2>/dev/null || true
    run systemd-run --unit="$unit" --description="GigaFrost model download $M_REPO" \
      --property=Restart=on-failure --property=RestartSec=15 --property=EnvironmentFile=-/etc/gigafrost/hf.env \
      "$GF_VENV/bin/hf" download "$M_REPO" --revision "$want" --local-dir "$M_DIR"
  fi
  info "The download runs as a background service ($unit). You can close this window; run this step again to carry on watching."
  local t0 prev cur now speed pct left idle=0 last_t
  prev=$(du -sb "$M_DIR" | cut -f1); last_t=$(date +%s); t0=$last_t
  trap 'echo; info "Stopped watching. The download keeps running in the background. Run: sudo ./gigafrost setup models"; exit 130' INT
  while unit_busy "$unit"; do
    sleep 10
    cur=$(du -sb "$M_DIR" | cut -f1); now=$(date +%s)
    speed=$(( (cur - prev) / (now - last_t > 0 ? now - last_t : 1) ))
    if (( cur > prev )); then idle=0; else idle=$((idle + now - last_t)); fi
    pct=$(( total > 0 ? 100 * cur / total : 0 )); (( pct > 100 )) && pct=100
    left=$( (( speed > 0 && total > cur )) && echo "about $(( (total - cur) / speed / 60 + 1 )) min left" || echo "working out the time left" )
    printf '  %s: %s of %s GB (%s%%), %s MB/s, %s\n' "$1" "$(gb "$cur")" "$(gb "$total")" "$pct" "$((speed / 1048576))" "$left"
    prev=$cur; last_t=$now
    if (( idle >= 600 )); then
      journalctl -u "$unit" -n 8 --no-pager 2>/dev/null | sed 's/^/    /'
      systemctl stop "$unit" 2>/dev/null || true
      die "The download of $M_LABEL made no progress for 10 minutes, so it was stopped. Check the server's internet connection, then run: sudo ./gigafrost setup models (it carries on from where it stopped)."
    fi
  done
  trap - INT
  if [[ $(unit_state "$unit") == failed ]]; then
    journalctl -u "$unit" -n 8 --no-pager 2>/dev/null | sed 's/^/    /'
    die "The download of $M_LABEL failed (see the lines above). Run: sudo ./gigafrost setup models to try again; it carries on from where it stopped."
  fi
  if msg=$(model_problem "$1"); then die "$msg"; fi
  record_version "model-$1" "$M_REPO@$sha"
  info "Done in $(( ($(date +%s) - t0) / 60 )) min: $M_LABEL is complete."
}

if [[ ${GF_MODE:-run} == run ]]; then
  head1 "Step models · download the AI models"
  info "Which AI model do you want?"
  info "  27b    Qwen3.8-27B: the recommended model (about 29 GB, 15 to 30 min to download)"
  info "  qwen4  Qwen4-35B-A3B: larger and faster per user, needs a special engine build (about 57 GB)"
  info "  small  Qwen3.5-0.8B: a tiny model for a quick test of the whole setup only (about 2 GB, 1 min)"
  info "  (You can download another one later: sudo gigafrost setup models)"
  GF_ACCEPT_DEFAULTS=0 ask GF_ENGINE_MODELS "Type 27b, qwen4 or small" "${GF_ENGINE_MODEL_KEY:-27b}" '^(27b|qwen4|small|both|all)$' "Type 27b, qwen4 or small."
  [[ $GF_ENGINE_MODELS == all ]] && save_conf GF_ENGINE_MODELS both
  # The token is optional (both models are public) and is typed hidden: never through ask(), never echoed, never logged.
  if [[ $GF_NONINTERACTIVE != 1 && ( -z ${GF_ENGINE_HF_TOKEN-} || ${GF_EXPLICIT:-0} == 1 ) ]]; then
    info "A Hugging Face token is optional (both models are public). It only helps if downloads get rate-limited. What you type is hidden."
    keep=; [[ -n ${GF_ENGINE_HF_TOKEN-} ]] && keep=", Enter keeps the saved one"
    { pr "Hugging Face token (starts with hf_, Enter to skip$keep): "; read -r -s tok </dev/tty; } 2>/dev/null || die "No answer received (the input closed). Nothing was changed. Run the command again in a normal terminal."
    echo
    if [[ -z $tok ]]; then info "No new token."
    elif [[ $tok =~ ^hf_[A-Za-z0-9]{10,}$ ]]; then save_conf GF_ENGINE_HF_TOKEN "$tok"; info "Token saved (mode 600)."
    else warn "That does not look like a Hugging Face token (they start with hf_). It was ignored."; fi
    unset tok
  fi
  if [[ -n ${GF_ENGINE_HF_TOKEN-} ]]; then ( umask 077; printf 'HF_TOKEN=%s\n' "$GF_ENGINE_HF_TOKEN" > "$GF_ETC/hf.env" ); else rm -f "$GF_ETC/hf.env"; fi

  mkdir -p "$GF_MODELS_DIR" "$GF_STATE_DIR/models"
  if [[ ! -x $GF_VENV/bin/hf ]]; then
    info "Installing the Hugging Face download tool (hf) in its own Python environment."
    python3 -m venv "$GF_VENV" 2>/dev/null || { run apt_quiet install python3-venv; run python3 -m venv "$GF_VENV"; }
  fi
  # Exact versions with their hashes (tools/requirements-hf.txt): pip refuses any file that does not match.
  run "$GF_VENV/bin/pip" install -q --require-hashes -r "$GF_ROOT/tools/requirements-hf.txt"
  record_version hf-cli "$("$GF_VENV/bin/hf" version | awk '/version/{print $2; exit}')"
  for k in $(selected_models); do download_model "$k"; done
fi

head1 "Checking: models"
check "Hugging Face download tool (hf) is installed" "$GF_VENV/bin/hf" version
check "The download tool is the golden version ($PIN_HF_HUB)" bash -c "[ \"\$('$GF_VENV/bin/pip' show huggingface_hub 2>/dev/null | awk '/^Version:/{print \$2}')\" = '$PIN_HF_HUB' ]"
for k in $(selected_models); do
  model_info "$k"
  check "$M_LABEL: config, tokenizer and every weight file are present at the right size" model_ok "$k"
  rv=REV_$k; check "$M_LABEL: is the golden revision ${!rv:0:12}" bash -c "[ \"\$(head -1 '$M_DIR/.cache/huggingface/download/config.json.metadata' 2>/dev/null)\" = '${!rv}' ]"
  check "$M_LABEL: no download of it is still running" bash -c "! systemctl is-active --quiet gf-dl-$k"
done
check "At least 20 GB of disk space is still free" bash -c "[ \$(df --output=avail -B1 $GF_MODELS_DIR | tail -1) -gt 21474836480 ]"
gate
