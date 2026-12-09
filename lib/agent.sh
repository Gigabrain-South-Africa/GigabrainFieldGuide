# lib/agent.sh: "sudo ./gigafrost agent ..." , the simplest possible interface for an AI agent.
#
#   agent set KEY=value ...   save the person's answers (checked; secrets are refused)
#   agent run                 run or resume the setup in the background, show progress for up to 8 minutes,
#                             then print ONE "NEXT" block that says exactly what to do
#
# The setup runs in a systemd unit, so it survives a dropped SSH session and an agent's command time limit.
# Running "agent run" again never starts a second copy: it re-attaches to the one already running.

AGENT_UNIT=gf-agent
AGENT_LOG=$GF_LOG_DIR/agent.log
AGENT_KEYS="GF_PUBLIC_IP GF_SSH_EXTRA_CIDR GF_VPN_FIRST_PERSON GF_ENGINE_NAME GF_ENGINE_MODEL_KEY GF_ENGINE_MODELS GF_ENGINE_GPUS GF_HTTPS GF_API_URL GF_TLS_CERT_SRC GF_TLS_KEY_SRC GF_AUTO_REBOOT GF_ADMIN_PASSWORD_SAVED GF_HOSTNAME GF_MODELS_DIR"

agent_next() {  # agent_next STATUS "what you do" ["what you tell the person"]
  printf '\n==================== NEXT ====================\n'
  printf 'STATUS: %s\n' "$1"
  printf 'YOU DO: %s\n' "$2"
  [[ -n ${3-} ]] && printf 'TELL THE PERSON: %s\n' "$3"
  printf '==============================================\n'
}

agent_set() {
  [[ $# -gt 0 ]] || die "Give answers as KEY=value, e.g. sudo ./gigafrost agent set GF_PUBLIC_IP=1.2.3.4"
  local kv k v bad=0
  for kv in "$@"; do
    k=${kv%%=*}; v=${kv#*=}; v=$(xargs <<<"$v" 2>/dev/null || echo "$v")
    [[ $kv == *=* ]] || { warn "'$kv' is not KEY=value."; bad=1; continue; }
    case $k in GF_ADMIN_PASSWORD|GF_HF_TOKEN|*KEY_PEM*) warn "$k is a secret. Never pass secrets to this command."; bad=1; continue ;; esac
    [[ " $AGENT_KEYS " == *" $k "* ]] || { warn "Unknown answer '$k'. Allowed: $AGENT_KEYS"; bad=1; continue; }
    case $k in
      GF_PUBLIC_IP) is_ipv4 "$v" && ! is_private_ip "$v" || { warn "GF_PUBLIC_IP must be the PUBLIC (floating) IPv4 from the cloud console, not 10.x/172.16-31.x/192.168.x. Ask the person."; bad=1; continue; } ;;
      GF_HTTPS|GF_AUTO_REBOOT) case ${v,,} in y|yes|1|true) v=$([[ $k == GF_HTTPS ]] && echo yes || echo 1) ;; n|no|0|false) v=$([[ $k == GF_HTTPS ]] && echo no || echo 0) ;; *) warn "$k must be yes or no."; bad=1; continue ;; esac ;;
      GF_API_URL) [[ $v == http* ]] || v="https://$v"; v=${v%/} ;;
      GF_ENGINE_NAME) v=${v,,}; [[ $v =~ ^(vllm|sglang)$ ]] || { warn "GF_ENGINE_NAME must be vllm or sglang."; bad=1; continue; } ;;
      GF_ENGINE_MODEL_KEY) v=${v,,}; [[ $v =~ ^(27b|qwen4|small)$ ]] || { warn "GF_ENGINE_MODEL_KEY must be 27b, qwen4 or small."; bad=1; continue; } ;;
      GF_ENGINE_GPUS) v=${v// /}; [[ $v =~ ^[0-9]+(,[0-9]+){1}$|^[0-9]+(,[0-9]+){3}$|^[0-9]+(,[0-9]+){7}$ ]] || { warn "GF_ENGINE_GPUS must be 2, 4 or 8 card numbers like 0,1 or 0,1,2,3."; bad=1; continue; } ;;
      GF_ADMIN_PASSWORD_SAVED) [[ ${v,,} == saved ]] || { warn "GF_ADMIN_PASSWORD_SAVED only accepts the word saved, and only after the PERSON confirmed it."; bad=1; continue; }; v=saved ;;
      GF_VPN_FIRST_PERSON) v=${v,,}; v=${v// /-} ;;
    esac
    save_conf "$k" "$v"; printf '  saved %s=%s\n' "$k" "$v"
  done
  [[ $bad == 0 ]] || { agent_next "FIX-ANSWERS" "Correct the answers named above with: sudo ./gigafrost agent set KEY=value . Ask the person if you do not know the right value."; exit 1; }
  agent_next "ANSWERS-SAVED" "Run: sudo ./gigafrost agent run"
}

agent_missing() {  # prints the required answers that are still missing
  load_conf; local k m=""
  for k in GF_PUBLIC_IP GF_SSH_EXTRA_CIDR GF_HTTPS GF_AUTO_REBOOT; do [[ -n ${!k-} ]] || m+=" $k"; done
  [[ ${GF_HTTPS-} == yes && -z ${GF_API_URL-} ]] && m+=" GF_API_URL"
  echo "${m# }"
}

agent_run() {
  local miss; miss=$(agent_missing)
  if [[ -n $miss ]]; then
    agent_next "ASK-HUMAN" "These answers are missing: $miss. Get them from the person (AGENTS.md section 1), save them with: sudo ./gigafrost agent set KEY=value ... , then run: sudo ./gigafrost agent run"; exit 0
  fi
  load_conf
  [[ -n ${GF_ENGINE_MODELS-} ]] || save_conf GF_ENGINE_MODELS "${GF_ENGINE_MODEL_KEY:-27b}"   # download only the model that will run
  mkdir -p "$GF_LOG_DIR"; touch "$AGENT_LOG"

  local start
  if systemctl is-active -q "$AGENT_UNIT" 2>/dev/null; then
    info "The setup is already running in the background. Showing its progress (nothing is started twice)."
    start=$(wc -l < "$AGENT_LOG")
    start=$(( start > 15 ? start - 15 : 0 ))
  else
    if [[ -z $(next_file_agent) ]]; then agent_finish; return; fi
    systemctl reset-failed "$AGENT_UNIT" >/dev/null 2>&1 || true
    printf '\n#### agent run started %s\n' "$(date -u +%FT%TZ)" >> "$AGENT_LOG"
    start=$(wc -l < "$AGENT_LOG")
    systemd-run --quiet --unit "$AGENT_UNIT" --collect -p StandardOutput=append:"$AGENT_LOG" -p StandardError=append:"$AGENT_LOG" \
      --setenv=GF_NONINTERACTIVE=1 --setenv=GF_AGENT=1 --setenv=GF_SSH_CLIENT_IP="$(ssh_client_ip)" --setenv=NO_COLOR=1 \
      "$GF_ROOT/gigafrost" continue --all
    info "Started the setup in the background (log: $AGENT_LOG)."
  fi

  # Follow for up to 8 minutes (agents' commands usually time out at 10).
  local t=0 shown=$start n
  while (( t < 480 )); do
    sleep 5; t=$((t+5))
    n=$(wc -l < "$AGENT_LOG")
    (( n > shown )) && { sed -n "$((shown+1)),${n}p" "$AGENT_LOG" | tr -d '\r' | sed 's/\x1b\[[0-9;]*m//g' | grep -v '^\s*$' | cut -c1-240 | tail -40; shown=$n; }
    systemctl is-active -q "$AGENT_UNIT" 2>/dev/null || break
  done

  if systemctl is-active -q "$AGENT_UNIT" 2>/dev/null; then
    local cur; cur=$(grep -o '^== Step [^=]*\|^== [^=]*' "$AGENT_LOG" | tail -1 || true)
    agent_next "STILL-RUNNING" "Nothing is wrong. Run exactly the same command again now: sudo ./gigafrost agent run . It re-attaches; it does not start anything twice. (Current: ${cur#== }. The models step can take 40 minutes.)"
    return
  fi
  agent_result "$start"
}

next_file_agent() { local f; for f in $(step_files); do stage_done "$(step_name "$f")" || { echo "$f"; return 0; }; done; echo ""; }

agent_result() {  # look at what the finished background run printed
  local from=$1 tail xline
  tail=$(sed -n "$((from+1)),\$p" "$AGENT_LOG" | sed 's/\x1b\[[0-9;]*m//g')
  if grep -q 'AGENT-REBOOTING' <<<"$tail"; then
    agent_next "REBOOTING" "The server is restarting (expected). Wait 2 minutes, then reconnect with the same SSH command and run: cd ~/GigabrainFieldGuide && sudo ./gigafrost agent run . If SSH does not answer yet, wait 1 more minute and try again (up to 10 times)." "The server is restarting as part of the setup; this is normal."
    return
  fi
  [[ -z $(next_file_agent) ]] && { agent_finish; return; }
  xline=$(grep '^x ' <<<"$tail" | tail -1 || true); xline=${xline#x }
  local step; step=$(step_name "$(next_file_agent)")
  if [[ $xline == *"Human checkpoint"* && $step == gateway ]]; then
    agent_next "ASK-HUMAN" "Send the person the message below, then WAIT for their reply. Only when they say it is saved, run: sudo ./gigafrost agent set GF_ADMIN_PASSWORD_SAVED=saved && sudo ./gigafrost agent run . Never read, print or ask for the password yourself." \
      "Your admin console password has been created. On the server, run: sudo grep ^GF_ADMIN_PASSWORD= /etc/gigafrost/gigafrost.env . Copy the part after the = sign into your password manager, then reply 'saved'. You cannot sign in to the console without it."
    return
  fi
  if [[ $xline == *"Human checkpoint"* ]]; then
    agent_next "ASK-HUMAN" "Read the x line below, ask the person for what it needs, save their answer with sudo ./gigafrost agent set KEY=value , then run: sudo ./gigafrost agent run" "$xline"
    return
  fi
  local fails=$GF_STATE_DIR/agent-fail-$step; local prev; prev=$(cat "$fails" 2>/dev/null || true)
  printf '%s' "$xline" > "$fails"
  if [[ -n $prev && $prev == "$xline" ]]; then
    agent_next "ASK-HUMAN" "Step '$step' failed twice with the same message. Stop. Send the person the message below and the newest log file name (ls -t /var/log/gigafrost | head -3). Do not try other fixes yourself." "Step '$step' failed: $xline"
  else
    agent_next "FAILED-ONCE" "Step '$step' failed with: $xline . If that message names an answer to change, fix it with sudo ./gigafrost agent set KEY=value . Otherwise change nothing. Then run: sudo ./gigafrost agent run (once more)."
  fi
}

agent_finish() {
  rm -f "$GF_STATE_DIR"/agent-fail-* 2>/dev/null || true
  info "All steps are done. Checking the whole server:"
  local out rc=0; out=$("$GF_ROOT/gigafrost" verify all 2>&1) || rc=$?
  printf '%s\n' "$out" | sed 's/\x1b\[[0-9;]*m//g' | grep -E 'PASS|FAIL|^x |^! ' | tail -80
  local vpn=""; [[ -f $GF_STATE_DIR/vpn.untested ]] && vpn=" The VPN has not been tested from a device yet: import the VPN file in the WireGuard app (sudo cat /etc/gigafrost/vpn/clients/${GF_VPN_FIRST_PERSON:-admin-laptop}.conf), connect, then run sudo ./gigafrost verify vpn."
  load_conf
  local url=${GF_API_URL:-https://10.66.0.1}
  if [[ $rc == 0 ]]; then
    agent_next "DONE" "Setup is finished. Send the person the message below and the PASS/FAIL list above. You are done; do not change anything else." \
      "Your server is ready. Admin console: $url (user ${GF_ADMIN_USER:-admin}, the password you saved). API: $url/v1 (OpenAI format, model qwen3.8-27b or qwen4-35b-a3b). Create API keys in the console under Virtual Keys.$vpn"
  else
    local fails; fails=$(printf '%s\n' "$out" | sed 's/\x1b\[[0-9;]*m//g' | grep -E '^\s*FAIL' | sed 's/^\s*FAIL\s*//' | paste -sd ';' | sed 's/;/; /g' || true)
    agent_next "ASK-HUMAN" "Send the person the text below word for word and wait. Do NOT guess the cause and do not fix anything yourself: each failed check has its own row, with the fix, in the field guide's 'If something goes wrong' table." \
      "Setup finished, but these checks failed: $fails. Look each one up in the field guide's 'If something goes wrong' table (https://github.com/Gigabrain-South-Africa/GigabrainFieldGuide/blob/main/docs/field-guide.md). After fixing, tell me and I will check again."
  fi
}
