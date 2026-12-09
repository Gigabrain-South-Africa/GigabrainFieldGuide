# shellcheck shell=bash
# GigaFrost runbook: helpers for the gateway step (stages/07-gateway.sh).
# Owned by the gateway step. Sourced after lib/common.sh.
#
# Contract with the other steps (agreed 2026-12-09, working/HARDENING-PLAN.md):
#   - The gateway publishes ONLY 127.0.0.1:$GF_GATEWAY_PORT. Caddy (step https, host network)
#     and the admin's SSH tunnel both reach it there. Nothing listens on a LAN address.
#   - Engines sit on the internal Docker network gf-backend with no host ports, no API key,
#     base URL http://gf-engine:8000/v1. The gateway joins gf-backend.
#   - Variables kept across test resets start with GF_GATEWAY_, GF_ADMIN_, GF_SELFTEST_KEY.

GF_GATEWAY_PORT=${GF_GATEWAY_PORT:-8080}
GF_GATEWAY_DIR=${GF_GATEWAY_DIR:-$GF_ETC/gateway}              # compose.yaml, config.json, gateway.env
GF_GATEWAY_DATA=${GF_GATEWAY_DATA:-$GF_STATE_DIR/gateway}      # Bifrost's SQLite config + logs
GF_GATEWAY_NAME=${GF_GATEWAY_NAME:-gf-gateway}                 # container name
GF_GATEWAY_BACKEND_NET=${GF_GATEWAY_BACKEND_NET:-gf-backend}   # created by the engine step
GF_ENGINE_URL=${GF_ENGINE_URL:-http://gf-engine:8000}           # base URL without /v1
GW_URL="http://127.0.0.1:$GF_GATEWAY_PORT"

# ---- admin password -----------------------------------------------------------------
# Bifrost's own rule is 12+ characters with upper, lower, digit and special.
# Ours is stricter: 16+, and none of the obvious words.
password_problems() {  # password_problems PASSWORD -> prints one line per problem
  local p=$1 low=${1,,} w
  [[ ${#p} -ge 16 ]]          || echo "it must be at least 16 characters long"
  [[ $p =~ [A-Z] ]]           || echo "it needs an upper-case letter"
  [[ $p =~ [a-z] ]]           || echo "it needs a lower-case letter"
  [[ $p =~ [0-9] ]]           || echo "it needs a number"
  [[ $p =~ [^A-Za-z0-9] ]]    || echo "it needs a special character (for example ! # % or -)"
  [[ $p =~ [[:space:]] ]]     && echo "it must not contain spaces"
  for w in admin gigafrost bifrost password "$(hostname -s)"; do
    [[ -n $w && $low == *"${w,,}"* ]] && echo "it must not contain the word '$w'"
  done
  return 0
}

# ask_admin_password: asks twice, never echoes, saves GF_ADMIN_PASSWORD with save_conf.
ask_admin_password() {
  local p1 p2 probs tries=0
  if [[ $GF_NONINTERACTIVE == 1 ]]; then
    if [[ -z ${GF_ADMIN_PASSWORD-} ]]; then
      # Agent/unattended install: generate a strong password, store it root-only, never print it.
      local gen; gen="Gf-$(openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | head -c 24)-$(( RANDOM % 90 + 10 ))!"
      save_conf GF_ADMIN_PASSWORD "$gen"; forget_password_saved
      info "Generated a strong admin password and stored it in $GF_CONF (root only). It is not shown here."
      info "To see it: sudo grep ^GF_ADMIN_PASSWORD= $GF_CONF   To choose your own: sudo ./gigafrost setup gateway (in a normal terminal)."
      return 0
    fi
    probs=$(password_problems "$GF_ADMIN_PASSWORD")
    [[ -z $probs ]] || die "GF_ADMIN_PASSWORD in $GF_CONF is too weak: ${probs//$'\n'/; }"
    return 0
  fi
  info "Choose the password for the gateway console (user '$GF_ADMIN_USER')."
  info "At least 16 characters, with upper case, lower case, a number and a special character."
  info "It is not shown while you type. Keep it in your password manager."
  while true; do
    { printf '%s' "  ? Admin password: " >/dev/tty; read -r -s p1 </dev/tty; } 2>/dev/null || die "No answer received (the input closed). Nothing was changed. Run the command again in a normal terminal."; echo
    probs=$(password_problems "$p1")
    if [[ -z $probs ]]; then
      { printf '%s' "  ? Type it again: " >/dev/tty; read -r -s p2 </dev/tty; } 2>/dev/null || die "No answer received. Nothing was changed."; echo
      [[ $p1 == "$p2" ]] && { save_conf GF_ADMIN_PASSWORD "$p1"; forget_password_saved; return 0; }
      warn "The two passwords are different."
    else
      warn "That password is not strong enough: ${probs//$'\n'/; }."
    fi
    tries=$((tries+1)); [[ $tries -ge 3 ]] && die "Stopped after 3 tries. Nothing was changed. Run the step again when you are ready."
  done
}

forget_password_saved() { sed -i '/^GF_ADMIN_PASSWORD_SAVED=/d' "$GF_CONF" 2>/dev/null; unset GF_ADMIN_PASSWORD_SAVED; }

# confirm_password_saved: the step is not done until a PERSON confirms the admin password is stored safely.
# Interactive: they must type "saved". Unattended: the step stops at this checkpoint (see AGENTS.md).
confirm_password_saved() {
  [[ ${GF_ADMIN_PASSWORD_SAVED-} == saved ]] && { save_conf GF_ADMIN_PASSWORD_SAVED saved; return 0; }
  head1 "IMPORTANT: save the admin password now"
  info "You need this password to sign in to the Giga Frost console (user '$GF_ADMIN_USER')."
  info "Store it in your password manager NOW. If you lose it, nobody can sign in until it is reset on this server."
  info "To see the password on this server:  sudo grep ^GF_ADMIN_PASSWORD= $GF_CONF"
  if [[ $GF_NONINTERACTIVE == 1 ]]; then
    die "Human checkpoint: a person must read the admin password with the command above, store it safely, and confirm. Then run this step again with GF_ADMIN_PASSWORD_SAVED=saved. Nothing else is needed; the gateway is already running."
  fi
  local ans tries=0
  while true; do
    { printf '%s' "  ? Type the word saved once the password is in your password manager: " >/dev/tty; read -r ans </dev/tty; } 2>/dev/null \
      || die "No answer received (the input closed). The gateway runs, but this step is not done until you confirm the password is saved: sudo ./gigafrost setup gateway"
    [[ ${ans,,} =~ ^[[:space:]]*saved[[:space:]]*$ ]] && { save_conf GF_ADMIN_PASSWORD_SAVED saved; info "Thank you. Password confirmed as saved."; return 0; }
    tries=$((tries+1))
    [[ $tries -ge 3 ]] && die "Stopped: the password must be saved before you continue. The gateway runs. Save the password, then run: sudo ./gigafrost setup gateway"
    warn "Please save the password first, then type the word saved (not y or yes)."
  done
}

# ---- generated secrets ----------------------------------------------------------------
rand_hex() { openssl rand -hex "${1:-32}"; }
# ensure_secret VAR PREFIX: generate once, keep forever (the encryption key must never change,
# or Bifrost can no longer read its own database).
ensure_secret() {
  local k=$1 prefix=${2-}
  [[ -n ${!k-} ]] && return 0
  save_conf "$k" "${prefix}$(rand_hex 24)"
}

# ---- engine discovery ------------------------------------------------------------------
# The served model name: engine.env if the engine step wrote it, else ask the engine itself
# from inside gf-backend (the engine has no host port).
engine_model_name() {
  [[ -f $GF_ETC/engine.env ]] && { set -a; source "$GF_ETC/engine.env"; set +a; }
  if [[ -n ${GF_ENGINE_MODEL_NAME-} ]]; then echo "$GF_ENGINE_MODEL_NAME"; return 0; fi
  local i name
  for i in 1 2 3 4 5 6; do   # the engine may still be starting: try for about 30 s
    name=$(docker run --rm --network "$GF_GATEWAY_BACKEND_NET" --entrypoint wget "$GF_GATEWAY_IMAGE_REF" \
      -qO- -T 10 "$GF_ENGINE_URL/v1/models" 2>/dev/null \
      | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"][0]["id"])' 2>/dev/null) && [[ -n $name ]] && { echo "$name"; return 0; }
    sleep 5
  done
  return 1
}

# ---- files ---------------------------------------------------------------------------------
write_gateway_env() {  # secrets the container reads; root only
  local f=$GF_GATEWAY_DIR/gateway.env
  umask 077
  cat > "$f" <<EOF
# Written by the gateway step. Root only. Do not copy into tickets, chats or the repo.
BIFROST_ENCRYPTION_KEY=$GF_GATEWAY_ENCRYPTION_KEY
BIFROST_SETUP_TOKEN=$GF_GATEWAY_SETUP_TOKEN
GF_ADMIN_USER=$GF_ADMIN_USER
GF_ADMIN_PASSWORD=$GF_ADMIN_PASSWORD
GF_SELFTEST_KEY=$GF_SELFTEST_KEY
GF_GATEWAY_RATECHECK_KEY=$GF_GATEWAY_RATECHECK_KEY
GF_GATEWAY_ENGINE_KEY=none
EOF
  chmod 600 "$f"
}

write_gateway_config() {  # write_gateway_config MODEL
  local model=$1
  MODEL=$model ENGINE=$GF_ENGINE_URL ORIGIN=${GF_GATEWAY_PUBLIC_ORIGIN-} python3 - "$GF_GATEWAY_DIR/config.json" <<'PY'
import json, os, sys
m, eng, origin = os.environ["MODEL"], os.environ["ENGINE"], os.environ.get("ORIGIN", "")
cfg = {
  "source_of_truth": "config.json",
  "encryption_key": "env.BIFROST_ENCRYPTION_KEY",
  "setup_token": "env.BIFROST_SETUP_TOKEN",
  "client": {
    "enforce_auth_on_inference": True,
    "allow_direct_keys": False,
    "allowed_origins": [origin] if origin else [],   # the public console address (https step), plus localhost
    "enable_logging": True,
    "disable_content_logging": True,  # usage and timings only, never prompts or answers
    "log_retention_days": 30,
    "max_request_body_size_mb": 16,
    "drop_excess_requests": False
  },
  "config_store": {"enabled": True, "type": "sqlite", "config": {"path": "/app/data/config.db"}},
  "logs_store":   {"enabled": True, "type": "sqlite", "config": {"path": "/app/data/logs.db"}},
  "providers": {
    "vllm": {
      "keys": [{
        "name": "gf-engine", "value": "env.GF_GATEWAY_ENGINE_KEY", "models": [m], "weight": 1.0,
        "vllm_key_config": {"url": eng, "model_name": m}
      }],
      "network_config": {"allow_private_network": True, "default_request_timeout_in_seconds": 900,
                         "stream_idle_timeout_in_seconds": 300, "max_retries": 0},
      "concurrency_and_buffer_size": {"concurrency": 64, "buffer_size": 256}
    }
  },
  "governance": {
    "auth_config": {"admin_username": "env.GF_ADMIN_USER", "admin_password": "env.GF_ADMIN_PASSWORD", "is_enabled": True},
    "rate_limits": [
      {"id": "rl-selftest",  "request_max_limit": 600, "request_reset_duration": "1m",
                             "token_max_limit": 2000000, "token_reset_duration": "1m"},
      {"id": "rl-ratecheck", "request_max_limit": 2, "request_reset_duration": "1m"}
    ],
    "virtual_keys": [
      {"id": "vk-selftest", "name": "selftest", "value": "env.GF_SELFTEST_KEY", "is_active": True,
       "rate_limit_id": "rl-selftest",
       "provider_configs": [{"provider": "vllm", "key_ids": ["*"], "allowed_models": [m]}]},
      {"id": "vk-ratecheck", "name": "ratecheck", "value": "env.GF_GATEWAY_RATECHECK_KEY", "is_active": True,
       "rate_limit_id": "rl-ratecheck",
       "provider_configs": [{"provider": "vllm", "key_ids": ["*"], "allowed_models": [m]}]}
    ]
  }
}
json.dump(cfg, open(sys.argv[1], "w"), indent=2)
PY
  chmod 640 "$GF_GATEWAY_DIR/config.json"   # root:root; the container runs as uid 1000 in group 0
}

write_gateway_compose() {
  cat > "$GF_GATEWAY_DIR/compose.yaml" <<EOF
# Written by the gateway step. Change answers with: sudo ./gigafrost setup gateway
name: gf-gateway
services:
  gateway:
    image: $GF_GATEWAY_IMAGE_REF
    container_name: $GF_GATEWAY_NAME
    restart: unless-stopped
    env_file: $GF_GATEWAY_DIR/gateway.env
    environment:
      APP_PORT: "8080"
    user: "1000:0"
    read_only: true
    tmpfs: [/tmp]
    cap_drop: [ALL]
    security_opt: ["no-new-privileges:true"]
    mem_limit: 2g
    pids_limit: 512
    cpus: 4
    volumes:
      - $GF_GATEWAY_DATA:/app/data
      - $GF_GATEWAY_DIR/config.json:/app/data/config.json:ro
    ports:
      - "127.0.0.1:$GF_GATEWAY_PORT:8080"   # loopback only: Caddy and the SSH tunnel
    networks: [frontend, backend]
    logging: { driver: json-file, options: { max-size: "20m", max-file: "5" } }
networks:
  frontend:
    name: gf-frontend
  backend:
    name: $GF_GATEWAY_BACKEND_NET
    external: true
EOF
}

# ---- runtime helpers -----------------------------------------------------------------------------
gw_wait_healthy() {  # up to 120 s: the API answers, and Docker's own health probe agrees
  local i
  for i in $(seq 1 60); do
    curl -fsS -m 2 "$GW_URL/health" >/dev/null 2>&1 \
      && [[ $(docker inspect "$GF_GATEWAY_NAME" --format '{{.State.Health.Status}}' 2>/dev/null) == healthy ]] && return 0
    sleep 2
  done
  return 1
}
gw_code() {  # gw_code METHOD PATH [curl args...] -> HTTP status
  local m=$1 p=$2; shift 2
  curl -s -o /dev/null -w '%{http_code}' -m 30 -X "$m" "$@" "$GW_URL$p"
}
gw_admin() { curl -fsS -m 15 -u "$GF_ADMIN_USER:$GF_ADMIN_PASSWORD" "$@"; }
chat_body() {  # chat_body MODEL PROMPT MAX_TOKENS
  python3 -c 'import json,sys; print(json.dumps({"model":sys.argv[1],"messages":[{"role":"user","content":sys.argv[2]}],"max_tokens":int(sys.argv[3]),"chat_template_kwargs":{"enable_thinking":False}}))' "$@"
}
# check() runs its command in a child bash: make the helpers visible there.
export -f password_problems chat_body

# ghcr_pull_with_login IMAGE: one-off login to GitHub's registry, pull, forget the login.
# The token is read without echo (or from GF_GHCR_TOKEN in the environment) and is never saved.
# A throwaway Docker client config is used, so the credential never touches ~/.docker/config.json.
ghcr_pull_with_login() {
  local img=$1 tok rc=1 cfg
  if [[ $GF_NONINTERACTIVE == 1 ]]; then
    [[ -n ${GF_GHCR_USER-} && -n ${GF_GHCR_TOKEN-} ]] || { warn "Set GF_GHCR_USER and GF_GHCR_TOKEN in the environment (not in the answers file) to download the private image."; return 1; }
    tok=$GF_GHCR_TOKEN
  else
    ask GF_GHCR_USER "GitHub user name" "" '^[A-Za-z0-9-]{1,39}$' "Letters, numbers and dashes only."
    { printf '%s' "  ? GitHub token with read:packages (not shown, not saved): " >/dev/tty; read -r -s tok </dev/tty; } 2>/dev/null \
      || { warn "No token received."; return 1; }; echo
  fi
  cfg=$(mktemp -d)
  if printf '%s' "$tok" | DOCKER_CONFIG=$cfg docker login ghcr.io -u "$GF_GHCR_USER" --password-stdin >/dev/null 2>&1; then
    info "+ docker pull -q $img   (logged in to ghcr.io as $GF_GHCR_USER for this pull only)"
    DOCKER_CONFIG=$cfg docker pull -q "$img" && rc=0
    DOCKER_CONFIG=$cfg docker logout ghcr.io >/dev/null 2>&1 || true
  else
    warn "GitHub refused that user name and token. Check the token has read:packages and your account can see Gigabrain-South-Africa."
  fi
  rm -rf "$cfg"; unset tok
  docker logout ghcr.io >/dev/null 2>&1 || true   # belt and braces: nothing stored in the normal config either
  return $rc
}

# gw_set_public_url URL: called by the https step once the public address is known. The console
# is served at that address, so its origin must be allowed; everything else is unchanged.
gw_set_public_url() {
  local origin
  origin=$(python3 -c 'import sys,urllib.parse as u; p=u.urlsplit(sys.argv[1]); print(f"{p.scheme}://{p.netloc}" if p.scheme=="https" and p.netloc else "")' "$1")
  [[ -n $origin ]] || die "Internal error: '$1' is not an https:// address."
  save_conf GF_GATEWAY_PUBLIC_ORIGIN "$origin"
  [[ -f $GF_GATEWAY_DIR/config.json ]] || return 0   # gateway not set up yet: picked up when it is
  python3 - "$GF_GATEWAY_DIR/config.json" "$origin" <<'PY'
import json, sys
p, o = sys.argv[1], sys.argv[2]
c = json.load(open(p)); c["client"]["allowed_origins"] = [o]
json.dump(c, open(p + ".new", "w"), indent=2)
PY
  # Replace by rename is wrong for a bind-mounted file (the container keeps the old inode): copy over it.
  cat "$GF_GATEWAY_DIR/config.json.new" > "$GF_GATEWAY_DIR/config.json"; rm -f "$GF_GATEWAY_DIR/config.json.new"
  run docker compose -f "$GF_GATEWAY_DIR/compose.yaml" restart gateway
  gw_wait_healthy || die "The gateway did not come back after setting its public address. See: docker logs $GF_GATEWAY_NAME"
  info "Gateway console allowed at $origin"
}

# gw_console_login BASE_URL [curl args...]: logs in with the admin password, prints the HTTP code;
# leaves the session cookie in $GW_COOKIES. Password goes via stdin, never on the command line.
gw_console_login() {
  local base=$1; shift
  GW_COOKIES=${GW_COOKIES:-$(mktemp)}
  python3 -c 'import json,os; print(json.dumps({"username":os.environ["GF_ADMIN_USER"],"password":os.environ["GF_ADMIN_PASSWORD"]}))' \
    | curl -s -o /dev/null -w '%{http_code}' -m 15 -c "$GW_COOKIES" -H 'content-type: application/json' \
        -H "origin: $base" --data-binary @- "$@" "$base/api/session/login"
}
export -f gw_console_login
