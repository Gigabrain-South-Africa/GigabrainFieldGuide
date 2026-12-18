#!/usr/bin/env bash
# STEP: gpu-link
# TITLE: Choose the GPU cards and test the link between them
# TIME: ~3 min (+ about 10 min the first time, to download the engine image)
# WHY: Each model is split across two GPU cards that must exchange data all the time. This step asks which two cards to use, then proves inside a container that both cards are visible and that they can pass data to each other quickly and correctly, before anything is built on top.
# Proven on: GigaForge_DevQuadGPU1, ledger steps S3.1 and S10.x (17 GB/s without peer-to-peer).
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
source "$(dirname "$(readlink -f "$0")")/../lib/engine.sh"
load_conf; start_log
require_stage docker

# Runs the all-reduce test on the chosen pair inside the vLLM image (it carries torch + NCCL).
link_test() {  # link_test [extra docker args]
  timeout 300 docker run --rm --gpus "$(gpu_device_arg "$GF_ENGINE_GPUS")" --ipc=host "$@" \
    -v "$GF_ROOT/tools/gpu-link-test.py:/t.py:ro" --entrypoint torchrun "$GF_VLLM_IMAGE" --standalone --nproc-per-node "$(gpu_list_count "$GF_ENGINE_GPUS")" /t.py 2>&1
}

if [[ ${GF_MODE:-run} == run ]]; then
  head1 "Step gpu-link · choose the GPU cards"
  info "Cards in this server:"; nvidia-smi --query-gpu=index,name,memory.total --format=csv,noheader | sed 's/^/    card /'
  tries=0
  while true; do
    info "The model is split evenly across 2, 4 or 8 cards. The suggestion uses every card in this server (most speed)."
    ask GF_ENGINE_GPUS "Which GPU cards should serve the model (card numbers, comma between)?" "$(gpus_suggest)" '^[0-9]+(,[0-9]+)*$' "Type card numbers with commas between them, for example 0,1 or 0,1,2,3."
    _s=$(tr ',' '\n' <<<"$GF_ENGINE_GPUS" | sort -n | paste -sd, || true)   # ascending order: 1,0 -> 0,1
    [[ -n $_s && $_s != "$GF_ENGINE_GPUS" ]] && save_conf GF_ENGINE_GPUS "$_s"
    why=$(gpus_problem "$GF_ENGINE_GPUS") || break
    warn "$why"; forget_answer GF_ENGINE_GPUS; tries=$((tries+1))
    [[ $GF_NONINTERACTIVE == 1 || $tries -ge 3 ]] && die "No usable set of GPU cards was chosen. Nothing was changed. Run again and type 2 or 4 different card numbers from the list above, for example 0,1,2,3."
  done
  require_pinned GF_VLLM_IMAGE "$GF_VLLM_IMAGE"
  pull_image_if_missing "$GF_VLLM_IMAGE" "vLLM"
  record_version vllm-image "$(image_digest "$GF_VLLM_IMAGE")"
fi

head1 "Checking: gpu-link"
if why=$(gpus_problem "${GF_ENGINE_GPUS-}"); then
  check "A usable set of GPU cards is chosen (2, 4 or 8)" fail_msg "$why Run: sudo ./gigafrost setup gpu-link"
  gate
fi
check "All $(gpu_list_count "${GF_ENGINE_GPUS-}") chosen cards are visible inside a container" \
  bash -c "[ \$(docker run --rm --gpus '$(gpu_device_arg "$GF_ENGINE_GPUS")' $IMG_HELPER nvidia-smi -L | wc -l) -eq $(gpu_list_count "${GF_ENGINE_GPUS-}") ]"
check "The golden engine image is on this server (pinned by digest)" image_present "$GF_VLLM_IMAGE"
info "Testing the link between the cards (about 15 seconds): both cards add up a 256 MB block of numbers together, 10 times."
LINK=$(link_test || true)
if ! grep -q 'result ' <<<"$LINK"; then
  warn "The link test did not finish. Trying once more with direct card-to-card transfers switched off (NCCL_P2P_DISABLE=1), which some virtual servers need."
  LINK2=$(link_test -e NCCL_P2P_DISABLE=1 || true)
  if grep -q 'result correct' <<<"$LINK2"; then
    LINK=$LINK2; save_conf GF_ENGINE_NCCL_P2P_DISABLE 1
    warn "It works with direct transfers switched off. The engine step will use this setting automatically."
  fi
fi
grep -E '^p2p|world=' <<<"$LINK" | sed 's/^/  measured: /' || true
check "The chosen cards add up numbers together correctly (all-reduce)" grep -q 'result correct' <<<"$LINK"
BW=$(sed -n 's/.*bus bandwidth \([0-9.]*\) GB\/s.*/\1/p' <<<"$LINK" | head -1)
check "Card-to-card speed is at least $GF_MIN_BUSBW GB/s (measured ${BW:-none})" \
  bash -c "awk -v b='${BW:-0}' -v m=$GF_MIN_BUSBW 'BEGIN{exit !(b>=m)}'"
if grep -q 'p2p .*: no' <<<"$LINK"; then
  info "Note: the cards cannot read each other's memory directly (normal for virtual servers); data goes through the host. This is fine: the speed above is what counts."
fi
gate
