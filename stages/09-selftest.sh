#!/usr/bin/env bash
# STEP: selftest
# TITLE: Run the full self-test
# TIME: ~3 min
# WHY: Proves the whole setup works end to end: the engine answers questions, streams, calls tools, returns strict JSON, reads a long document, copes with 8 people at once, and comes back by itself after a restart. If the gateway is installed it is tested too. Run it again any time, for example after an update.
# Proven on: GigaForge_DevQuadGPU1, ledger steps S12.x.
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
source "$(dirname "$(readlink -f "$0")")/../lib/engine.sh"
load_conf; load_engine_env; start_log
require_stage engine

IMG=${GF_ENGINE_IMAGE-}; NM=${GF_ENGINE_MODEL_NAME-}
# Each engine test prints a PASS/FAIL line from tools/engine-probe.py; this turns one of them into a check.
etest() { local t=$1 out; out=$(probe_in_net "$IMG" "$NM" "$t" 2>&1) || { echo "$out"; return 1; }; echo "$out"; }

if [[ ${GF_MODE:-run} == run ]]; then
  head1 "Step selftest · full self-test"
  info "Testing the engine '$GF_ENGINE_NAME' serving '$NM' on cards $GF_ENGINE_GPUS."
  # The restart test is the only part that changes anything (it restarts the engine container, about 1-3 minutes).
  if confirm "The restart test stops and restarts the engine for a few minutes. Run it now?" y; then
    run docker restart "$GF_CONTAINER"
    info "Waiting for the engine to come back (it reloads the model)."
    t0=$(date +%s)
    until docker exec "$GF_CONTAINER" python3 -c "import urllib.request;urllib.request.urlopen('http://127.0.0.1:8000/health',timeout=3)" >/dev/null 2>&1; do
      container_running || break
      el=$(( $(date +%s) - t0 )); (( el > 1200 )) && break
      printf '  ... %d:%02d  reloading\n' $((el/60)) $((el%60)); sleep 15
    done
    save_conf GF_SELFTEST_RESTART_OK "$(container_running && echo 1 || echo 0)"
  else save_conf GF_SELFTEST_RESTART_OK skipped; fi
fi

head1 "Checking: selftest"
check "The engine container is running"                          container_running
check "Every installed component matches the golden config ($GOLDEN_ID)" golden_report
check "Engine health check answers"                              etest health
check "Engine lists the model name '$NM'"                        etest models
check "Chat: a question gets the right answer"                   etest chat
check "Streaming: the answer arrives piece by piece"             etest stream
check "Tools: a function call comes back with the right name and arguments" etest tools
check "JSON mode: the answer follows a strict JSON layout"       etest json
check "Long text: a fact hidden in a 10,000-word-token document is found" etest long
check "Load: 8 requests at the same time all get right answers"  etest concurrent
case ${GF_SELFTEST_RESTART_OK-} in
  1) check "Restart: after 'docker restart' the engine is healthy again" etest health ;;
  skipped) info "Restart test skipped. Run it with: sudo ./gigafrost setup selftest" ;;
  *) check "Restart: after 'docker restart' the engine is healthy again" fail_msg "The restart test did not finish. Run: sudo ./gigafrost setup selftest" ;;
esac

# ---- Gateway tests (only when the gateway step is done and the test key exists) ----------------------
# The same engine tests, but through the gateway with the self-test key, plus a no-key refusal.
if stage_passed gateway; then
  if [[ -n ${GF_SELFTEST_KEY-} ]]; then
    GWU=http://127.0.0.1:${GF_GATEWAY_PORT:-8080}
    gtest() { local t=$1 out; out=$(python3 "$GF_ROOT/tools/engine-probe.py" "$GWU" "$NM" "$t" --key "$GF_SELFTEST_KEY" 2>&1) || { echo "$out"; return 1; }; echo "$out"; }
    check "Gateway: refuses a request without a key" bash -c "[ \$(curl -s -o /dev/null -w '%{http_code}' -m 10 $GWU/v1/models) = 401 ]"
    check "Gateway: lists the model for the test key"          gtest models
    check "Gateway: a chat question gets a correct answer"     gtest chat
    check "Gateway: streaming works through the gateway"       gtest stream
    check "Gateway: a tool call works through the gateway"     gtest tools
  else
    info "Gateway is installed but GF_SELFTEST_KEY is not set in $GF_CONF, so the gateway tests were skipped."
  fi
fi
gate
