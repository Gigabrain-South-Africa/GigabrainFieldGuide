# shellcheck shell=bash
# GigaFrost runbook: helpers for the GPU half (gpu-link, models, engine, selftest, benchmark).
# Sourced by those steps after lib/common.sh. Nothing here changes the system by itself.

GF_MODELS_DIR=${GF_MODELS_DIR:-/opt/models}
GF_VENV=${GF_VENV:-/opt/gf/venv}
GF_ENGINE_ENV=${GF_ENGINE_ENV:-$GF_ETC/engine.env}   # the engine's chosen settings; survives resets of gigafrost.env
GF_NET=${GF_NET:-gf-backend}                          # private Docker network: the engine lives here, the gateway joins it
GF_CONTAINER=${GF_CONTAINER:-gf-engine}               # the gateway reaches the engine as http://gf-engine:8000
GF_VLLM_IMAGE=${GF_VLLM_IMAGE:-$IMG_VLLM}             # golden.lock: exact vLLM release, pinned by digest
GF_SGLANG_IMAGE=${GF_SGLANG_IMAGE-}                   # not part of the golden config: only if set by hand, with a digest
GF_MIN_BUSBW=${GF_MIN_BUSBW:-5}                       # GB/s: below this the two cards talk too slowly to be a useful pair

# ---- the two supported models ------------------------------------------------
# model_info 27b|qwen4  -> sets M_REPO (Hugging Face name), M_DIR (folder), M_NAME (name the API serves), M_LABEL
model_info() {
  case ${1,,} in
    27b)   M_REPO=Qwen/Qwen3.8-27B-FP8;     M_DIR=$GF_MODELS_DIR/Qwen3.8-27B-FP8;     M_NAME=qwen3.8-27b;     M_LABEL="Qwen3.8-27B (FP8, about 29 GB)" ;;
    qwen4) M_REPO=Qwen/Qwen4-35B-A3B-FP8;   M_DIR=$GF_MODELS_DIR/Qwen4-35B-A3B-FP8;   M_NAME=qwen4-35b-a3b;   M_LABEL="Qwen4-35B-A3B (FP8, about 57 GB)" ;;
    small) M_REPO=Qwen/Qwen3.5-0.8B;        M_DIR=$GF_MODELS_DIR/Qwen3.5-0.8B;        M_NAME=qwen3.5-0.8b;    M_LABEL="Qwen3.5-0.8B (quick test only, about 2 GB)" ;;
    *) return 1 ;;
  esac
}

# forget_answer KEY: drop a saved answer that turned out to be unusable, so the question is asked again.
forget_answer() { [[ -f $GF_CONF ]] && sed -i "/^$1=/d" "$GF_CONF"; unset "$1"; }

# ---- GPU choice -----------------------------------------------------------------
# gpus_problem "0,1": prints what is wrong and returns 0 when the choice is NOT usable; returns 1 when it is fine.
gpu_list_count() { tr ',' '\n' <<<"$1" | grep -c . || true; }    # "0,1,2,3" -> 4
# The suggested cards: all of them (2, 4 or 8), so the model uses the whole server.
gpus_suggest() {
  local n; n=$(nvidia-smi --query-gpu=index --format=csv,noheader 2>/dev/null | grep -c . || true)
  if (( n >= 8 )); then echo 0,1,2,3,4,5,6,7; elif (( n >= 4 )); then echo 0,1,2,3; else echo 0,1; fi
}
gpus_problem() {  # prints what is wrong with a card list, or returns 1 when it is fine
  local list=$1 have shown g n seen=" "
  [[ $list =~ ^[0-9]+(,[0-9]+)*$ ]] || { echo "Type card numbers with commas between them, for example 0,1 or 0,1,2,3."; return 0; }
  n=$(gpu_list_count "$list")
  [[ $n == 2 || $n == 4 || $n == 8 ]] || { echo "Use 2, 4 or 8 cards (the model is split evenly across them); you typed $n."; return 0; }
  have=$(nvidia-smi --query-gpu=index --format=csv,noheader 2>/dev/null | tr -d ' ' | tr '\n' ' ' || true)
  shown=${have% }; shown=${shown// /, }
  for g in ${list//,/ }; do
    [[ $seen == *" $g "* ]] && { echo "Card $g was typed twice. Use different cards, for example 0,1."; return 0; }
    seen+="$g "
    [[ " $have" == *" $g "* ]] || { echo "This server has no GPU card number $g. The cards it has are: ${shown:-none found}."; return 0; }
  done
  return 1
}
gpu_device_arg() { printf '"device=%s"' "$1"; }   # for docker --gpus

# ---- container image helpers --------------------------------------------------------
# image_for ENGINE MODELKEY: the image to run, always pinned by digest (golden.lock). Qwen4 support is only in the
# model-specific vLLM build, which is pinned the same way. A hand-set image must name a digest too.
image_for() {
  local ref var
  case $1/${2-} in
    vllm/qwen4)   var=GF_VLLM_QWEN4_IMAGE; ref=${GF_VLLM_QWEN4_IMAGE:-$IMG_VLLM_QWEN4} ;;
    vllm/*)       var=GF_VLLM_IMAGE;       ref=$GF_VLLM_IMAGE ;;
    sglang/qwen4) var=GF_SGLANG_QWEN4_IMAGE; ref=${GF_SGLANG_QWEN4_IMAGE-} ;;
    sglang/*)     var=GF_SGLANG_IMAGE;     ref=$GF_SGLANG_IMAGE ;;
    *) return 1 ;;
  esac
  [[ -n $ref ]] || die "SGLang is not part of the golden config. Use vLLM, or set $var to an image pinned by digest (name:tag@sha256:...)."
  require_pinned "$var" "$ref" >&2
  echo "$ref"
}
image_digest() { docker image inspect --format '{{if .RepoDigests}}{{index .RepoDigests 0}}{{else}}{{.Id}}{{end}}' "$1" 2>/dev/null; }
pull_image_if_missing() { image_ensure "$@"; }   # pull_image_if_missing IMAGE "nice name": golden digest only

# ---- model files ----------------------------------------------------------------------
# model_problem KEY: prints what is wrong with the downloaded model and returns 0; returns 1 when the files are complete.
# Checks: config, tokenizer, and every weight file named in the index is there at the size Hugging Face reported
# (exact size when a manifest from the last download exists, otherwise within the total the index declares).
model_problem() {
  model_info "$1" || { echo "Unknown model '$1' (use 27b, qwen4 or small)."; return 0; }
  [[ -d $M_DIR ]] || { echo "$M_LABEL has not been downloaded (no folder $M_DIR). Run: sudo ./gigafrost setup models"; return 0; }
  local out
  if out=$(python3 - "$M_DIR" "$GF_STATE_DIR/models/$(basename "$M_DIR").sizes.json" <<'PY'
import glob, json, os, sys
d, manifest = sys.argv[1], sys.argv[2]
def bad(m): print(m); sys.exit(1)
if not os.path.isfile(d + "/config.json"): bad("config.json is missing")
if not os.path.isfile(d + "/tokenizer_config.json") or not any(os.path.isfile(d + "/" + t) for t in ("tokenizer.json", "tiktoken.model", "tokenizer.model", "vocab.json")):
    bad("the tokenizer files are missing")
idx = d + "/model.safetensors.index.json"
if not os.path.isfile(idx):
    bad("model.safetensors.index.json is missing")
wm = json.load(open(idx))
files = sorted(set(wm["weight_map"].values()))
exp = json.load(open(manifest)) if os.path.isfile(manifest) else {}
missing, wrong, total = [], [], 0
for f in files:
    p = os.path.join(d, f)
    if not os.path.isfile(p): missing.append(f); continue
    s = os.path.getsize(p); total += s
    if f in exp and exp[f] != s: wrong.append(f"{f} ({s} of {exp[f]} bytes)")
if missing: bad(f"{len(missing)} of {len(files)} weight files are missing, for example {missing[0]}")
if wrong: bad(f"{len(wrong)} weight files are the wrong size (a download was cut short), for example {wrong[0]}")
declared = wm.get("metadata", {}).get("total_size")
if not exp and declared and not (declared <= total <= declared * 1.02 + (64 << 20)):
    bad(f"the weight files add up to {total} bytes but the index says {declared}")
PY
  ); then return 1
  else echo "$M_LABEL: $out. Run: sudo ./gigafrost setup models"; return 0; fi
}

# ---- engine settings ----------------------------------------------------------------------
load_engine_env() { [[ -f $GF_ENGINE_ENV ]] && { set -a; source "$GF_ENGINE_ENV"; set +a; }; return 0; }
save_engine_env() {  # save_engine_env KEY VALUE   (its own file, no secrets in it)
  local k=$1 v=$2
  mkdir -p "$GF_ETC"; touch "$GF_ENGINE_ENV"; chmod 644 "$GF_ENGINE_ENV"
  sed -i "/^$k=/d" "$GF_ENGINE_ENV"
  # Readable for people: plain values as-is, values with spaces in single quotes, anything odder shell-quoted.
  if [[ $v =~ ^[A-Za-z0-9_.,/:@+=-]*$ ]]; then printf '%s=%s\n' "$k" "$v"
  elif [[ $v != *"'"* && $v != *$'\n'* ]]; then printf "%s='%s'\n" "$k" "$v"
  else printf '%s=%q\n' "$k" "$v"; fi >> "$GF_ENGINE_ENV"
  printf -v "$k" '%s' "$v"; export "${k?}"
}
# The private network the gateway will join. --internal: containers on it have no route to the internet.
ensure_network() {
  if docker network inspect "$GF_NET" >/dev/null 2>&1; then
    [[ $(docker network inspect -f '{{.Internal}}' "$GF_NET") == true ]] || die "Docker network $GF_NET exists but is not private (internal). Remove it with 'docker network rm $GF_NET' (stop its containers first) and run this step again."
  else run docker network create --internal "$GF_NET"; fi
}
# probe BASE_URL MODEL TEST...: run tools/engine-probe.py from a throwaway container on the private network
# (this proves the same path the gateway will use). Prints PASS/FAIL lines; exit 1 if any failed.
probe_in_net() {  # probe_in_net IMAGE MODEL TEST...
  local img=$1 model=$2; shift 2
  docker run --rm --network "$GF_NET" -v "$GF_ROOT/tools/engine-probe.py:/probe.py:ro" --entrypoint python3 "$img" /probe.py "http://$GF_CONTAINER:8000" "$model" "$@"
}
container_running() { [[ $(docker inspect -f '{{.State.Running}}' "$GF_CONTAINER" 2>/dev/null) == true ]]; }
# fail_msg "text": a check that always fails and shows this text (used when a precondition is missing).
fail_msg() { echo "$*"; return 1; }
# model_ok KEY: a check helper. Prints the problem and fails when the model files are not complete.
model_ok() { local msg; if msg=$(model_problem "$1"); then echo "$msg"; return 1; fi; return 0; }
