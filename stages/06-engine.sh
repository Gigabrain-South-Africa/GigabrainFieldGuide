#!/usr/bin/env bash
# STEP: engine
# TITLE: Start the AI engine
# TIME: ~3 to 10 min (first start of a model is the slowest)
# WHY: Starts the inference engine (vLLM or SGLang) with the model you chose, split across your two GPU cards. It runs in a container on a private Docker network with no internet access and no ports open to the outside; only the gateway (next step) can talk to it. It restarts by itself after a reboot, and the settings are saved so a re-run gives the same result.
# Proven on: GigaForge_DevQuadGPU1, ledger steps S10.x and S11.x.
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
source "$(dirname "$(readlink -f "$0")")/../lib/engine.sh"
load_conf; load_engine_env; start_log
require_stage models
require_stage gpu-link

# engine_unsupported ENGINE MODELKEY: prints why a combination is refused (and returns 0), or returns 1 when it is allowed.
engine_unsupported() {
  case "$1/$2" in
    # Tested on L40S (SM89), 2026-12-09, ledger S11.27-S11.33: SGLang's Qwen4 build crashes while compiling its
    # FlashAttention-4 kernel (needs SM90 or newer; the Qwen4 cookbook flags are for H200/B200).
    sglang/qwen4) [[ $(nvidia-smi --query-gpu=compute_cap --format=csv,noheader | sort -V | head -1) == [0-8].* ]] || return 1
      echo "the current SGLang build for Qwen4 does not run on L40S cards yet (its attention kernel needs newer GPUs, such as H100 or B200). Use vllm for Qwen4, or sglang with the 27b model." ;;
    *) return 1 ;;
  esac
}

# default_flags ENGINE MODELKEY: the engine's own command-line flags, proven on this server (ledger S11.x).
default_flags() {
  local f
  case "$1/$2" in
    vllm/27b)    f="--tensor-parallel-size 2 --max-model-len 131072 --gpu-memory-utilization 0.90 --reasoning-parser qwen3 --enable-auto-tool-choice --tool-call-parser qwen3_xml" ;;
    vllm/small)  f="--tensor-parallel-size 2 --max-model-len 32768 --gpu-memory-utilization 0.90 --reasoning-parser qwen3 --enable-auto-tool-choice --tool-call-parser qwen3_coder" ;;
    vllm/qwen4)  f="--tensor-parallel-size 2 --max-model-len 131072 --gpu-memory-utilization 0.90 --reasoning-parser qwen4 --enable-auto-tool-choice --tool-call-parser qwen4 --trust-remote-code" ;;
    sglang/27b)  f="--tp-size 2 --context-length 131072 --mem-fraction-static 0.88 --reasoning-parser qwen3 --tool-call-parser qwen3_coder --grammar-backend xgrammar --constrained-json-max-whitespace-cnt 10" ;;
    sglang/qwen4) f="--tp-size 2 --context-length 131072 --mem-fraction-static 0.88 --reasoning-parser qwen4 --tool-call-parser qwen4 --trust-remote-code --linear-attn-prefill-backend triton --linear-attn-decode-backend triton --mamba-ssm-dtype bfloat16" ;;   # refused above on L40S; kept for newer GPUs
  esac
  echo "$f"
}

# The command that starts the engine inside the image.
engine_cmd() {  # engine_cmd ENGINE ; reads GF_ENGINE_MODEL_NAME GF_ENGINE_FLAGS ; model is mounted at /model
  case $1 in
    vllm)   echo "--model /model --served-model-name $GF_ENGINE_MODEL_NAME --host 0.0.0.0 --port 8000 $GF_ENGINE_FLAGS" ;;
    sglang) echo "python3 -m sglang.launch_server --model-path /model --served-model-name $GF_ENGINE_MODEL_NAME --host 0.0.0.0 --port 8000 $GF_ENGINE_FLAGS" ;;
  esac
}

# Plain-English reading of the engine's last log lines.
explain_failure() {
  local log=$1
  if grep -qiE 'out of memory|OutOfMemory|CUDA out of memory|Not enough free memory|free memory on device' <<<"$log"; then
    warn "The engine ran out of GPU memory. Something else may be using the chosen cards (check 'nvidia-smi'), or the model needs more room. Lower GF_ENGINE_FLAGS memory use (the memory fraction, e.g. 0.90 to 0.85, or a shorter --max-model-len) in $GF_ENGINE_ENV, then run: sudo ./gigafrost setup engine"
  elif grep -qiE 'died unexpectedly|Killed|exit code: 137|cgroup memory' <<<"$log"; then
    warn "The engine was stopped because it used more of the server's normal memory (RAM) than its safety limit (${GF_ENGINE_MEMORY_LIMIT-52g}). Raise GF_ENGINE_MEMORY_LIMIT in $GF_ENGINE_ENV (for example 56g; the server needs room for itself), then run: sudo ./gigafrost setup engine"
  elif grep -qiE 'unrecognized arguments|invalid choice|no such option|unknown argument|expected one argument|error: argument' <<<"$log"; then
    warn "The engine did not understand one of the settings in GF_ENGINE_FLAGS ($GF_ENGINE_ENV). Remove the line GF_ENGINE_FLAGS from that file to go back to the proven settings, then run: sudo ./gigafrost setup engine"
  elif grep -qiE 'not supported|unsupported|does not recognize|Unrecognized model|model type .* not|KeyError: .qwen|No module named' <<<"$log"; then
    warn "This engine version does not support this model yet. Try the other engine (vllm or sglang), or the other model, with: sudo ./gigafrost setup engine"
  elif grep -qiE 'No such file|FileNotFound|offline|Connection' <<<"$log"; then
    warn "The engine could not find a file it needs (it has no internet on purpose). Check the model download with: sudo ./gigafrost verify models"
  else
    warn "The engine stopped without a clear reason. The last lines of its log are shown above; send them to support if you cannot tell what is wrong."
  fi
}

if [[ ${GF_MODE:-run} == run ]]; then
  head1 "Step engine · start the AI engine"
  # The engine is vLLM. (SGLang still works when GF_ENGINE_NAME=sglang is set by hand, but it is not offered.)
  [[ -n ${GF_ENGINE_NAME-} ]] || { save_conf GF_ENGINE_NAME vllm; GF_ENGINE_NAME=vllm; }
  # Serve the model that was downloaded; only ask when more than one is on the server.
  if [[ ${GF_ENGINE_MODELS-} =~ ^(27b|qwen4|small)$ ]]; then
    [[ ${GF_EXPLICIT:-0} == 1 ]] || { [[ -n ${GF_ENGINE_MODEL_KEY-} ]] || save_conf GF_ENGINE_MODEL_KEY "$GF_ENGINE_MODELS"; GF_ENGINE_MODEL_KEY=${GF_ENGINE_MODEL_KEY:-$GF_ENGINE_MODELS}; }
  fi
  ask GF_ENGINE_MODEL_KEY "Which model should it serve (27b, qwen4 or small)?" "${GF_ENGINE_MODELS:-27b}" '^(27b|qwen4|small)$' "Type 27b, qwen4 or small."
  [[ $GF_ENGINE_MODEL_KEY == both ]] && { save_conf GF_ENGINE_MODEL_KEY 27b; GF_ENGINE_MODEL_KEY=27b; }
  model_info "$GF_ENGINE_MODEL_KEY"
  if why=$(engine_unsupported "$GF_ENGINE_NAME" "$GF_ENGINE_MODEL_KEY"); then
    en=$GF_ENGINE_NAME; forget_answer GF_ENGINE_NAME; forget_answer GF_ENGINE_MODEL_KEY
    die "$en cannot serve $M_LABEL: $why Nothing was changed. Run: sudo ./gigafrost setup engine and choose another combination."
  fi
  if msg=$(model_problem "$GF_ENGINE_MODEL_KEY"); then forget_answer GF_ENGINE_MODEL_KEY; die "$msg"; fi
  # The image comes from the golden config (pinned by digest); it changes only when golden.lock is updated.
  IMAGE=$(image_for "$GF_ENGINE_NAME" "$GF_ENGINE_MODEL_KEY") || exit 1
  pull_image_if_missing "$IMAGE" "$GF_ENGINE_NAME"
  DIGEST=$(image_digest "$IMAGE")
  record_version "engine-image-$GF_ENGINE_NAME" "$DIGEST"

  # Saved flags are reused (reproducible, and hand-editable in engine.env) as long as engine + model are unchanged.
  FLAGS=$(default_flags "$GF_ENGINE_NAME" "$GF_ENGINE_MODEL_KEY")
  if [[ ${GF_ENGINE_FLAGS_FOR-} == "$GF_ENGINE_NAME/$GF_ENGINE_MODEL_KEY" && -n ${GF_ENGINE_FLAGS-} ]]; then FLAGS=$GF_ENGINE_FLAGS; info "Using the settings saved in $GF_ENGINE_ENV."; fi
  # Split the model across every chosen card (tensor parallel = number of cards), also in saved settings.
  TP=$(gpu_list_count "$GF_ENGINE_GPUS")
  FLAGS=$(sed -E "s/--tensor-parallel-size [0-9]+/--tensor-parallel-size $TP/; s/--tp-size [0-9]+/--tp-size $TP/" <<<"$FLAGS")
  info "The model is split across $TP cards ($GF_ENGINE_GPUS)."
  save_engine_env GF_ENGINE_NAME "$GF_ENGINE_NAME"
  save_engine_env GF_ENGINE_MODEL_KEY "$GF_ENGINE_MODEL_KEY"
  save_engine_env GF_ENGINE_MODEL "$M_DIR"
  save_engine_env GF_ENGINE_MODEL_NAME "$M_NAME"
  save_engine_env GF_ENGINE_GPUS "$GF_ENGINE_GPUS"
  save_engine_env GF_ENGINE_IMAGE "$IMAGE"
  save_engine_env GF_ENGINE_IMAGE_DIGEST "$DIGEST"
  save_engine_env GF_ENGINE_FLAGS_FOR "$GF_ENGINE_NAME/$GF_ENGINE_MODEL_KEY"
  save_engine_env GF_ENGINE_FLAGS "$FLAGS"
  save_engine_env GF_ENGINE_MEMORY_LIMIT "${GF_ENGINE_MEMORY_LIMIT:-52g}"
  info "Engine settings saved in $GF_ENGINE_ENV"

  ensure_network
  CMD=$(engine_cmd "$GF_ENGINE_NAME")
  # Identity of what is running: if it already matches, leave it alone.
  WANT=$(printf '%s' "$IMAGE|$DIGEST|$CMD|$GF_ENGINE_GPUS|$GF_ENGINE_MEMORY_LIMIT|${GF_ENGINE_NCCL_P2P_DISABLE-}|$M_DIR" | sha256sum | cut -c1-16)
  HAVE=$(docker inspect -f '{{index .Config.Labels "gigafrost.config"}}' "$GF_CONTAINER" 2>/dev/null || true)
  if container_running && [[ $HAVE == "$WANT" ]]; then
    info "The engine container is already running with these settings."
  else
    if docker inspect "$GF_CONTAINER" >/dev/null 2>&1; then
      info "Replacing the existing engine container (settings or model changed, or it was not running)."
      run docker rm -f "$GF_CONTAINER"
    fi
    EXTRA_ENV=()
    [[ ${GF_ENGINE_NCCL_P2P_DISABLE-} == 1 ]] && EXTRA_ENV+=(-e NCCL_P2P_DISABLE=1)
    # No -p: nothing is published on the host. The gateway reaches the engine as http://gf-engine:8000 on the private network.
    # --memory: a safety cap so a runaway engine can never take the whole server (62 GB host RAM).
    # shellcheck disable=SC2206
    CMD_ARR=($CMD)
    run docker run -d --name "$GF_CONTAINER" --restart unless-stopped --network "$GF_NET" \
      --gpus "$(gpu_device_arg "$GF_ENGINE_GPUS")" --ipc=host --shm-size 16g --memory "$GF_ENGINE_MEMORY_LIMIT" --memory-swap "$GF_ENGINE_MEMORY_LIMIT" \
      -e HF_HUB_OFFLINE=1 -e TRANSFORMERS_OFFLINE=1 "${EXTRA_ENV[@]}" \
      --label "gigafrost.config=$WANT" -v "$M_DIR:/model:ro" \
      $( [[ $GF_ENGINE_NAME == sglang ]] && echo "--entrypoint ${CMD_ARR[0]}" ) \
      "$IMAGE" $( [[ $GF_ENGINE_NAME == sglang ]] && echo "${CMD_ARR[*]:1}" || echo "${CMD_ARR[*]}" )
  fi

  info "Waiting for the engine to load the model onto the GPUs. The first start takes the longest (up to ~15 minutes); later starts are faster."
  t0=$(date +%s); limit=${GF_ENGINE_START_TIMEOUT:-1500}
  while true; do
    el=$(( $(date +%s) - t0 ))
    if ! container_running || [[ $(docker inspect -f '{{.State.Restarting}}' "$GF_CONTAINER") == true ]] || (( $(docker inspect -f '{{.RestartCount}}' "$GF_CONTAINER") >= 2 )); then
      docker update --restart=no "$GF_CONTAINER" >/dev/null 2>&1 || true; docker stop -t 5 "$GF_CONTAINER" >/dev/null 2>&1 || true
      head1 "The engine container stopped"
      LOG=$(docker logs --tail 40 "$GF_CONTAINER" 2>&1 || true); printf '%s\n' "$LOG" | sed 's/^/    | /'
      explain_failure "$LOG"; die "The engine did not start and was stopped (it kept crashing). Fix the cause above, then run: sudo ./gigafrost setup engine"
    fi
    if docker exec "$GF_CONTAINER" python3 -c "import urllib.request;urllib.request.urlopen('http://127.0.0.1:8000/health',timeout=3)" >/dev/null 2>&1; then
      info "Ready after $((el/60)) min $((el%60)) s."; save_engine_env GF_ENGINE_LOAD_SECONDS "$el"; break; fi
    if (( el > limit )); then
      LOG=$(docker logs --tail 30 "$GF_CONTAINER" 2>&1 || true); printf '%s\n' "$LOG" | sed 's/^/    | /'
      die "The engine was still not ready after $((limit/60)) minutes. See its log lines above, or watch it with: docker logs -f $GF_CONTAINER. When it says it is ready, run: sudo ./gigafrost setup engine"
    fi
    last=$(docker logs --tail 3 "$GF_CONTAINER" 2>&1 | tail -1 | sed 's/\x1b\[[0-9;]*m//g' | cut -c1-110 || true)
    printf '  ... %d:%02d  loading  %s\n' $((el/60)) $((el%60)) "$last"
    sleep 15
  done
fi

head1 "Checking: engine"
load_engine_env
IMG=${GF_ENGINE_IMAGE-}; NM=${GF_ENGINE_MODEL_NAME-}
check "Engine settings are saved ($GF_ENGINE_ENV)" bash -c "[ -n '$NM' ] && [ -n '$IMG' ]"
check "The engine runs a golden image, pinned by digest" bash -c "u=\$(docker inspect -f '{{.Config.Image}}' $GF_CONTAINER) && [[ \$u == *@sha256:* ]] && grep -qF \"\${u##*@}\" '$GF_GOLDEN'"
check "The private network $GF_NET exists and has no internet access" bash -c "[ \"\$(docker network inspect -f '{{.Internal}}' $GF_NET)\" = true ]"
check "The engine container ($GF_CONTAINER) is running and set to restart by itself" bash -c "[ \"\$(docker inspect -f '{{.State.Running}} {{.HostConfig.RestartPolicy.Name}}' $GF_CONTAINER)\" = 'true unless-stopped' ]"
check "The engine is attached to the private network only" bash -c "[ \"\$(docker inspect -f '{{range \$k,\$v := .NetworkSettings.Networks}}{{\$k}} {{end}}' $GF_CONTAINER)\" = '$GF_NET ' ]"
check "No port of the engine is published on this server" bash -c "[ -z \"\$(docker port $GF_CONTAINER)\" ] && ! ss -ltn | grep -qE ':(8000|30000)\\b'"
check "The engine answers its health check" probe_in_net "$IMG" "$NM" health
check "The engine lists the model name '$NM'" probe_in_net "$IMG" "$NM" models
check "A chat question gets a correct answer" probe_in_net "$IMG" "$NM" chat
check "A streamed answer arrives piece by piece" probe_in_net "$IMG" "$NM" stream
check "A tool (function) call is understood and returned correctly" probe_in_net "$IMG" "$NM" tools
gate
