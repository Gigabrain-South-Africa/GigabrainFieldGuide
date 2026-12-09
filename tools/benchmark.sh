#!/usr/bin/env bash
# Not a setup step. Separate, optional tool: sudo tools/benchmark.sh (stops the engine for ~25 min).
# STEP: benchmark
# TITLE: Measure speed: one GPU pair against two pairs
# TIME: ~25 min (the engine is stopped while this runs)
# OPTIONAL: yes
# WHY: Measures how fast the engine answers with one GPU pair (the normal setup) and with two engine copies working side by side on all four cards, at 1, 8 and 32 users at once, and writes the results to a report. Needs four GPU cards. The normal engine is stopped during the second measurement and started again afterwards.
# Proven on: GigaForge_DevQuadGPU1, ledger steps S13.x.
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
source "$(dirname "$(readlink -f "$0")")/../lib/engine.sh"
load_conf; load_engine_env; start_log
require_stage selftest

BENCH=gf-bench                                   # the temporary two-copy engine (same private network)
LEVELS=${GF_BENCH_LEVELS:-"1 8 32"}              # how many users at once
IN_LEN=${GF_BENCH_INPUT_TOKENS:-1024}; OUT_LEN=${GF_BENCH_OUTPUT_TOKENS:-256}
TOOL_IMG=${GF_ENGINE_IMAGE-}; [[ ${GF_ENGINE_NAME-} == sglang ]] && TOOL_IMG=$GF_VLLM_IMAGE   # the load tool (vllm bench serve) ships in the vLLM image
RES=$GF_STATE_DIR/benchmark; REPORT=

wait_healthy() {  # wait_healthy CONTAINER SECONDS
  local c=$1 limit=$2 t0 el; t0=$(date +%s)
  until docker exec "$c" python3 -c "import urllib.request;urllib.request.urlopen('http://127.0.0.1:8000/health',timeout=3)" >/dev/null 2>&1; do
    el=$(( $(date +%s) - t0 ))
    [[ $(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null) == true ]] || { docker logs --tail 20 "$c" 2>&1 | sed 's/^/    | /'; return 1; }
    (( el > limit )) && return 1
    printf '  ... %d:%02d  waiting for %s\n' $((el/60)) $((el%60)) "$c"; sleep 15
  done
}
# Put everything back the way it was, whatever happens (also on Ctrl+C or an error).
restore_engine() {
  docker rm -f "$BENCH" >/dev/null 2>&1 || true
  if ! container_running; then
    info "Starting the normal engine again."
    docker start "$GF_CONTAINER" >/dev/null 2>&1 || true
    wait_healthy "$GF_CONTAINER" 1200 || warn "The normal engine did not come back by itself. Run: sudo ./gigafrost setup engine"
  fi
}
# bench_run LABEL TARGET_CONTAINER: run the load at every level and keep one JSON file per level
bench_run() {
  local label=$1 target=$2 c n
  for c in $LEVELS; do
    n=$(( c * 4 )); (( n < 8 )) && n=8
    info "$label: $c user(s) at once, $n requests of about $IN_LEN tokens in and $OUT_LEN tokens out ..."
    docker run --rm --network "$GF_NET" -v "$GF_ENGINE_MODEL:/model:ro" -v "$RES:/out" --entrypoint vllm "$TOOL_IMG" bench serve \
      --backend openai-chat --endpoint /v1/chat/completions --base-url "http://$target:8000" \
      --model "$GF_ENGINE_MODEL_NAME" --tokenizer /model --trust-remote-code \
      --dataset-name random --random-input-len "$IN_LEN" --random-output-len "$OUT_LEN" --ignore-eos \
      --max-concurrency "$c" --num-prompts "$n" --percentile-metrics ttft,tpot,e2el --metric-percentiles 50,95 \
      --save-result --result-dir /out --result-filename "$label-$c.json" >"$RES/$label-$c.log" 2>&1 \
      || { tail -15 "$RES/$label-$c.log" | sed 's/^/    | /'; die "The load tool failed (log above). Nothing else was changed; the normal engine is restored. Run: sudo ./gigafrost setup benchmark"; }
  done
}

if [[ ${GF_MODE:-run} == run ]]; then
  head1 "Step benchmark · speed test"
  gpus=$(nvidia-smi --query-gpu=index --format=csv,noheader | wc -l)
  (( gpus >= 4 )) || skip_step "This test needs four GPU cards (this server has $gpus)."
  confirm "This stops the normal engine for about 20 minutes and uses all four cards. Run the speed test now?" n || skip_step "You chose not to run the speed test."
  rm -rf "$RES"; mkdir -p "$RES" "$GF_LOG_DIR"
  trap restore_engine EXIT
  ALL=0,1,2,3
  info "Measurement 1 of 2: the normal engine, one pair of cards ($GF_ENGINE_GPUS)."
  bench_run one-pair "$GF_CONTAINER"

  info "Measurement 2 of 2: two copies of the engine side by side on all four cards."
  run docker stop "$GF_CONTAINER"
  case $GF_ENGINE_NAME in
    vllm)   DP="--data-parallel-size 2"; CMD="--model /model --served-model-name $GF_ENGINE_MODEL_NAME --host 0.0.0.0 --port 8000 $GF_ENGINE_FLAGS $DP" ;;
    sglang) DP="--dp-size 2";            CMD="python3 -m sglang.launch_server --model-path /model --served-model-name $GF_ENGINE_MODEL_NAME --host 0.0.0.0 --port 8000 $GF_ENGINE_FLAGS $DP" ;;
  esac
  EXTRA_ENV=(); [[ ${GF_ENGINE_NCCL_P2P_DISABLE-} == 1 ]] && EXTRA_ENV+=(-e NCCL_P2P_DISABLE=1)
  # shellcheck disable=SC2206
  CMD_ARR=($CMD)
  run docker rm -f "$BENCH" >/dev/null 2>&1 || true
  run docker run -d --name "$BENCH" --network "$GF_NET" --gpus "$(gpu_device_arg "$ALL")" --ipc=host --shm-size 16g \
    --memory "${GF_ENGINE_MEMORY_LIMIT:-52g}" --memory-swap "${GF_ENGINE_MEMORY_LIMIT:-52g}" -e HF_HUB_OFFLINE=1 -e TRANSFORMERS_OFFLINE=1 "${EXTRA_ENV[@]}" \
    -v "$GF_ENGINE_MODEL:/model:ro" \
    $( [[ $GF_ENGINE_NAME == sglang ]] && echo "--entrypoint ${CMD_ARR[0]}" ) \
    "$GF_ENGINE_IMAGE" $( [[ $GF_ENGINE_NAME == sglang ]] && echo "${CMD_ARR[*]:1}" || echo "${CMD_ARR[*]}" )
  info "Loading two engine copies (a few minutes)."
  wait_healthy "$BENCH" 1500 || die "The two-copy engine did not start (lines above). The normal engine will be started again. Run: sudo ./gigafrost setup benchmark"
  bench_run two-pairs "$BENCH"
  restore_engine; trap - EXIT

  REPORT=$GF_LOG_DIR/benchmark-$(date -u +%Y%m%dT%H%M%SZ).md
  python3 - "$RES" "$REPORT" "$LEVELS" <<'PY'
import json, sys, datetime, os
res, out, levels = sys.argv[1], sys.argv[2], sys.argv[3].split()
e = os.environ
def load(l, c):
    d = json.load(open(f"{res}/{l}-{c}.json")); return d
def g(d, *keys):
    for k in keys:
        if k in d and d[k] is not None: return d[k]
    return float("nan")
rows = []; md = [f"# GigaFrost speed test, {datetime.datetime.utcnow():%Y-%m-%d %H:%M} UTC", "",
  f"Engine: {e.get('GF_ENGINE_NAME')}, model: {e.get('GF_ENGINE_MODEL_NAME')}, image: {e.get('GF_ENGINE_IMAGE_DIGEST')}",
  f"Load: random text, {e.get('GF_BENCH_INPUT_TOKENS','1024')} tokens in, {e.get('GF_BENCH_OUTPUT_TOKENS','256')} tokens out per request.", "",
  "One pair = the normal engine on 2 cards. Two pairs = two engine copies on 4 cards (data parallel 2).", "",
  "| Users at once | Setup | Total tokens/s | Tokens/s per user | First token, median (ms) | First token, 1 in 20 slowest (ms) | Full answer, median (s) |",
  "|---|---|---|---|---|---|---|"]
tot = {}
for c in levels:
    for l, name in (("one-pair", "one pair"), ("two-pairs", "two pairs")):
        d = load(l, c)
        t = g(d, "output_throughput"); tot[(l, c)] = t
        tpot = g(d, "median_tpot_ms")
        md.append(f"| {c} | {name} | {t:.0f} | {1000/tpot if tpot==tpot and tpot>0 else float('nan'):.1f} | {g(d,'median_ttft_ms'):.0f} | {g(d,'p95_ttft_ms'):.0f} | {g(d,'median_e2el_ms')/1000:.1f} |")
md += ["", "Scaling (two pairs divided by one pair, total tokens/s):", ""]
for c in levels: md.append(f"- {c} users: {tot[('two-pairs', c)]/tot[('one-pair', c)]:.2f}x")
open(out, "w").write("\n".join(md) + "\n"); print("\n".join(md))
PY
  info "Report saved: $REPORT"
fi

head1 "Checking: benchmark"
LAST=$(ls -t "$GF_LOG_DIR"/benchmark-*.md 2>/dev/null | head -1 || true)
check "A speed report exists ($LAST)" test -s "${LAST:-/nonexistent}"
check "The report has a row for every user level ($LEVELS), for both setups" bash -c "[ \$(grep -c '^| [0-9]' '${LAST:-/nonexistent}') -eq \$(( $(wc -w <<<"$LEVELS") * 2 )) ]"
check "The normal engine is running again and healthy" bash -c "docker exec $GF_CONTAINER python3 -c \"import urllib.request;urllib.request.urlopen('http://127.0.0.1:8000/health',timeout=3)\""
check "The temporary two-copy engine is gone" bash -c "! docker inspect $BENCH >/dev/null 2>&1"
gate
