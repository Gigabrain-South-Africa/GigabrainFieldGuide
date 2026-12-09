#!/usr/bin/env bash
# STEP: gateway
# TITLE: Start the GigaFrost gateway (API keys, limits, admin console)
# TIME: ~3 min
# WHY: Puts the GigaFrost gateway in front of the engine so every request needs an API key, each key has its own limits, prompts are never logged, and the admin console is only reachable through an SSH tunnel.
# Proven on: GigaForge_DevQuadGPU1, ledger steps S9.x. Hardening plan: working/HARDENING-PLAN.md.
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
source "$GF_ROOT/lib/gateway.sh"
load_conf; start_log
require_stage engine

if [[ ${GF_MODE:-run} == run ]]; then
  head1 "Step gateway · GigaFrost gateway"
  docker network inspect "$GF_GATEWAY_BACKEND_NET" >/dev/null 2>&1 \
    || die "The engine network '$GF_GATEWAY_BACKEND_NET' does not exist. Finish the engine step first: sudo ./gigafrost setup engine"

  # 1. Questions. The password is read without echo; ask() is never used for secrets.
  ask GF_ADMIN_USER "Admin user name for the gateway console" admin '^[a-z][a-z0-9._-]{2,31}$' "Use 3 to 32 lower-case letters, numbers, dots, dashes or underscores."
  if [[ -n ${GF_ADMIN_PASSWORD-} && -n $(password_problems "$GF_ADMIN_PASSWORD") ]]; then
    # A saved password that no longer meets the rule is never applied.
    [[ $GF_NONINTERACTIVE == 1 ]] && die "GF_ADMIN_PASSWORD in $GF_CONF is too weak: $(password_problems "$GF_ADMIN_PASSWORD" | paste -sd ';'). Nothing was changed."
    warn "The saved admin password is too weak; choose a new one."
    unset GF_ADMIN_PASSWORD
  fi
  if [[ -z ${GF_ADMIN_PASSWORD-} ]]; then
    ask_admin_password
  elif [[ ${GF_EXPLICIT:-0} == 1 && $GF_NONINTERACTIVE != 1 ]] && info "An admin password is already saved (user '$GF_ADMIN_USER')." \
       && confirm "Change the admin password?" n; then
    unset GF_ADMIN_PASSWORD; ask_admin_password
  fi

  # 2. Secrets generated once and kept (the encryption key must never change).
  if [[ -z ${GF_GATEWAY_ENCRYPTION_KEY-} && -f $GF_GATEWAY_DATA/config.db ]]; then
    # The key that encrypts the gateway's database is gone (answers file lost or reset), so that database
    # can never be read again and the gateway would crash-loop on "failed to decrypt". Keys, limits and
    # providers are rebuilt from config.json; only the old usage logs are lost. Keep them aside, start fresh.
    old_data="$GF_GATEWAY_DATA.unreadable-$(date -u +%Y%m%dT%H%M%SZ)"
    warn "The gateway's saved encryption key is missing, so its old database cannot be read. Moving it to $old_data and starting a fresh one (API keys and settings are recreated; old usage logs stay in that folder)."
    docker compose -f "$GF_GATEWAY_DIR/compose.yaml" down >/dev/null 2>&1 || true
    run mv "$GF_GATEWAY_DATA" "$old_data"
  fi
  ensure_secret GF_GATEWAY_ENCRYPTION_KEY
  ensure_secret GF_GATEWAY_SETUP_TOKEN
  ensure_secret GF_SELFTEST_KEY sk-bf-
  ensure_secret GF_GATEWAY_RATECHECK_KEY sk-bf-

  # 3. Image: the Gigabrain build of Bifrost ("Giga Frost": GB console + our defaults).
  #    Default: pulled from GitHub Packages and pinned by digest. Offline fallback: the newest
  #    gigaforge/giga-frost tag already on this server, else an image file (images/giga-frost*.tar
  #    next to this tool, or /tmp). GF_GATEWAY_IMAGE in the answers file overrides all of this.
  GF_GATEWAY_PUBLISHED=${GF_GATEWAY_PUBLISHED:-ghcr.io/gigabrain-south-africa/giga-frost:v2.4.0-skin5}
  GF_GATEWAY_LOCAL_REPO=${GF_GATEWAY_LOCAL_REPO:-gigaforge/giga-frost}
  newest_local() { docker images --format '{{.Repository}}:{{.Tag}}' "$GF_GATEWAY_LOCAL_REPO" | { grep -v '<none>' || true; } | sort -V | tail -1; }
  if [[ -n ${GF_GATEWAY_IMAGE-} ]]; then
    docker image inspect "$GF_GATEWAY_IMAGE" >/dev/null 2>&1 || run docker pull -q "$GF_GATEWAY_IMAGE"
  elif docker image inspect "$GF_GATEWAY_PUBLISHED" >/dev/null 2>&1 || run docker pull -q "$GF_GATEWAY_PUBLISHED"; then
    GF_GATEWAY_IMAGE=$GF_GATEWAY_PUBLISHED
  else
    warn "Could not download $GF_GATEWAY_PUBLISHED without logging in (the image is private, or this server cannot reach ghcr.io). Looking for a copy on this server instead."
    GF_GATEWAY_IMAGE=$(newest_local)
    if [[ -z $GF_GATEWAY_IMAGE ]]; then
      tarball=$(ls -1 "$GF_ROOT"/images/giga-frost*.tar /tmp/giga-frost*.tar 2>/dev/null | sort -V | tail -1 || true)
      if [[ -n $tarball ]]; then
        info "Loading the Giga Frost gateway image from $tarball"
        run docker load -i "$tarball"
        GF_GATEWAY_IMAGE=$(newest_local)
      fi
    fi
    if [[ -z $GF_GATEWAY_IMAGE ]]; then
      info "No copy on this server either. Log in to GitHub to download it."
      info "You need a GitHub account with access to Gigabrain-South-Africa and a classic personal access token with read:packages."
      ghcr_pull_with_login "$GF_GATEWAY_PUBLISHED" && GF_GATEWAY_IMAGE=$GF_GATEWAY_PUBLISHED
    fi
    [[ -n $GF_GATEWAY_IMAGE ]] || die "The Giga Frost gateway image could not be downloaded and is not on this server. Either log in with a GitHub token that has read:packages (run this step again), or copy the file giga-frost-<version>.tar from your Gigabrain contact to /tmp on this server (scp ... ubuntu@<server>:/tmp/). Then run: sudo ./gigafrost setup gateway"
  fi
  ref=$(docker image inspect "$GF_GATEWAY_IMAGE" --format '{{index .RepoDigests 0}}' 2>/dev/null || true)
  [[ -n $ref ]] || ref=$(docker image inspect "$GF_GATEWAY_IMAGE" --format '{{.Id}}')   # locally built image
  save_conf GF_GATEWAY_IMAGE_REF "$ref"
  record_version gateway-image "$GF_GATEWAY_IMAGE ($ref)"
  info "Gateway image: $GF_GATEWAY_IMAGE"
  [[ $GF_GATEWAY_IMAGE == maximhq/bifrost:* ]] && warn "This is upstream Bifrost, not the Gigabrain Giga Frost build."

  # 4. Which model the engine serves.
  model=$(engine_model_name) || true
  [[ -n $model ]] || die "Could not find the engine's model name (engine.env has no GF_ENGINE_MODEL_NAME and $GF_ENGINE_URL/v1/models did not answer). Check the engine: sudo ./gigafrost verify engine"
  save_conf GF_GATEWAY_MODEL "$model"
  info "Engine serves: $model"

  # 5. Files. Secrets file and config are root-only; the data folder belongs to the container user.
  install -d -m 0750 "$GF_GATEWAY_DIR"
  install -d -m 0700 "$GF_GATEWAY_DATA"
  [[ $EUID -eq 0 ]] && run chown 1000:0 "$GF_GATEWAY_DATA"
  write_gateway_env
  write_gateway_config "$model"
  write_gateway_compose
  run docker compose -f "$GF_GATEWAY_DIR/compose.yaml" config -q

  # 6. Start (up -d re-reads the env file; restart re-reads config.json).
  run docker compose -f "$GF_GATEWAY_DIR/compose.yaml" up -d --remove-orphans
  run docker compose -f "$GF_GATEWAY_DIR/compose.yaml" restart gateway
  gw_wait_healthy || die "The gateway did not become healthy in 2 minutes. See: docker logs $GF_GATEWAY_NAME"
  record_version gateway-version "$(curl -fsS -m 5 "$GW_URL/api/version" 2>/dev/null | tr -d '"\n' || echo unknown)"

  head1 "Admin console"
  if [[ -n ${GF_GATEWAY_PUBLIC_ORIGIN-} ]]; then
    info "Open $GF_GATEWAY_PUBLIC_ORIGIN in a browser and sign in as '$GF_ADMIN_USER' with the admin password."
  else
    info "The console opens in a browser at the address the next step (https) sets up."
    info "Sign in there as '$GF_ADMIN_USER' with the admin password."
  fi
  info "Forgot the password? On this server: sudo grep ^GF_ADMIN_PASSWORD= $GF_CONF"
  info "Change it: sudo ./gigafrost setup gateway (answer y to 'Change the admin password?')."
  confirm_password_saved
fi

head1 "Checking: gateway"
check "A person confirmed the admin password is saved"  bash -c "grep -q '^GF_ADMIN_PASSWORD_SAVED=saved$' '$GF_CONF'"
M=${GF_GATEWAY_MODEL-}
C=$GF_GATEWAY_NAME
export GF_ADMIN_USER GF_ADMIN_PASSWORD GF_SELFTEST_KEY GF_GATEWAY_RATECHECK_KEY
insp() { docker inspect "$C" --format "$1" 2>/dev/null; }

# Container posture
check "Gateway container is running and healthy"     bash -c "[ \"\$(docker inspect $C --format '{{.State.Health.Status}}')\" = healthy ]"
check "Runs as a normal user, not root"              bash -c "u=\$(docker inspect $C --format '{{.Config.User}}'); [ -n \"\$u\" ] && [ \"\${u%%:*}\" != 0 ] && [ \"\${u%%:*}\" != root ]"
check "Root filesystem is read-only"                 bash -c "[ \"\$(docker inspect $C --format '{{.HostConfig.ReadonlyRootfs}}')\" = true ]"
check "All Linux capabilities dropped"               bash -c "docker inspect $C --format '{{.HostConfig.CapDrop}}' | grep -qi all"
check "Cannot gain new privileges"                   bash -c "docker inspect $C --format '{{.HostConfig.SecurityOpt}}' | grep -q no-new-privileges"
check "Memory and process limits set"                bash -c "[ \$(docker inspect $C --format '{{.HostConfig.Memory}}') -gt 0 ] && [ \$(docker inspect $C --format '{{.HostConfig.PidsLimit}}') -gt 0 ]"
check "Image pinned to the resolved version"         bash -c "[ \"\$(docker inspect $C --format '{{.Config.Image}}')\" = '${GF_GATEWAY_IMAGE_REF-}' ]"
check "No GitHub login is left stored on this server" bash -c "! grep -q 'ghcr.io' \"\${DOCKER_CONFIG:-\$HOME/.docker}/config.json\" 2>/dev/null"
check "Gateway runs the Gigabrain Giga Frost build"   bash -c "docker image inspect \"\$(docker inspect $C --format '{{.Image}}')\" --format '{{join .RepoTags \" \"}}' | grep -qE 'gigaforge/giga-frost:|ghcr.io/gigabrain-south-africa/giga-frost:'"
# Network exposure
check "Published only on 127.0.0.1:$GF_GATEWAY_PORT" bash -c "out=\$(docker port $C); [ \"\$(echo \"\$out\" | grep -c .)\" -ge 1 ] && ! echo \"\$out\" | grep -v -E '^8080/tcp -> 127\.0\.0\.1:$GF_GATEWAY_PORT\$'"
check "Nothing else listens on port $GF_GATEWAY_PORT" bash -c "! ss -Htln \"sport = :$GF_GATEWAY_PORT\" | awk '{print \$4}' | grep -v '^127\.0\.0\.1:'"
check "Joined the engine network"                    bash -c "docker inspect $C --format '{{json .NetworkSettings.Networks}}' | grep -q '\"$GF_GATEWAY_BACKEND_NET\"'"
# Secrets on disk
check "Secrets files are root-only"                  bash -c "[ \"\$(stat -c %a $GF_GATEWAY_DIR/gateway.env)\" = 600 ] && [ \"\$(stat -c %a $GF_CONF)\" = 600 ] && [ \"\$(stat -c %a $GF_GATEWAY_DIR/config.json)\" = 640 ]"
check "Config file holds no secrets in clear text"   bash -c "! grep -q 'sk-bf-' $GF_GATEWAY_DIR/config.json && ! grep -qF -- \"\$GF_ADMIN_PASSWORD\" $GF_GATEWAY_DIR/config.json"
check "Container logs hold no keys or passwords"     bash -c "! docker logs $C 2>&1 | grep -qF -e \"\$GF_SELFTEST_KEY\" -e \"\$GF_ADMIN_PASSWORD\""
# Admin side
check "Admin login is switched on"                   bash -c "curl -fsS -m 5 $GW_URL/api/session/is-auth-enabled | grep -q true"
check "Admin API refuses calls without login (401)"  bash -c "[ \$(curl -s -o /dev/null -w '%{http_code}' -m 5 $GW_URL/api/config) = 401 ]"
check "Key list refuses calls without login (401)"   bash -c "[ \$(curl -s -o /dev/null -w '%{http_code}' -m 5 $GW_URL/api/governance/virtual-keys) = 401 ]"
check "Metrics refuse calls without login (401)"     bash -c "[ \$(curl -s -o /dev/null -w '%{http_code}' -m 5 $GW_URL/metrics) = 401 ]"
check "Wrong admin password is refused"              bash -c "[ \$(curl -s -o /dev/null -w '%{http_code}' -m 5 -H 'content-type: application/json' -d '{\"username\":\"$GF_ADMIN_USER\",\"password\":\"wrong-Passw0rd-123!\"}' $GW_URL/api/session/login) = 401 ]"
check "Admin password works"                         bash -c "curl -fsS -m 5 -o /dev/null -u \"\$GF_ADMIN_USER:\$GF_ADMIN_PASSWORD\" $GW_URL/api/config"
check "Console sign-in page loads"                   bash -c "curl -fsS -m 10 $GW_URL/ | grep -q '<title>Giga Frost'"
check "Console sign-in with the admin password works" bash -c "GW_COOKIES=\$(mktemp); trap 'rm -f \$GW_COOKIES' EXIT; [ \$(gw_console_login $GW_URL) = 200 ] && grep -q 'token' \$GW_COOKIES && [ \$(curl -s -o /dev/null -w '%{http_code}' -m 10 -b \$GW_COOKIES $GW_URL/api/config) = 200 ]"
check "Admin password meets the strength rule"       bash -c "[ -z \"\$(password_problems \"\$GF_ADMIN_PASSWORD\")\" ]"
check "Web pages from other sites are refused (CORS)" bash -c "! curl -s -m 5 -i -X OPTIONS -H 'Origin: https://evil.example' -H 'Access-Control-Request-Method: POST' $GW_URL/v1/chat/completions | grep -qi '^access-control-allow-origin: https://evil.example'"
# API side
check "API refuses requests without a key (401)"     bash -c "[ \$(curl -s -o /dev/null -w '%{http_code}' -m 10 -H 'content-type: application/json' -d \"\$(chat_body '$M' hi 5)\" $GW_URL/v1/chat/completions) = 401 ]"
check "API refuses a wrong key (401)"                bash -c "[ \$(curl -s -o /dev/null -w '%{http_code}' -m 10 -H 'authorization: Bearer sk-bf-0000000000000000' -H 'content-type: application/json' -d \"\$(chat_body '$M' hi 5)\" $GW_URL/v1/chat/completions) = 401 ]"
check "Self-test key lists the model"                bash -c "curl -fsS -m 10 -H \"authorization: Bearer \$GF_SELFTEST_KEY\" $GW_URL/v1/models | grep -qF '$M'"
check "Self-test key gets an answer from the engine" bash -c "curl -fsS -m 120 -H \"authorization: Bearer \$GF_SELFTEST_KEY\" -H 'content-type: application/json' -d \"\$(chat_body '$M' 'What is 17 times 23? Reply with the number only.' 64)\" $GW_URL/v1/chat/completions | grep -q 391"
check "A model the key may not use is refused"       bash -c "c=\$(curl -s -o /dev/null -w '%{http_code}' -m 10 -H \"authorization: Bearer \$GF_SELFTEST_KEY\" -H 'content-type: application/json' -d \"\$(chat_body 'vllm/not-a-served-model' hi 5)\" $GW_URL/v1/chat/completions); [ \"\$c\" -ge 400 ] && [ \"\$c\" -lt 500 ]"
check "Per-key rate limit trips (429)"               bash -c "for i in 1 2 3 4; do c=\$(curl -s -o /dev/null -w '%{http_code}' -m 60 -H \"authorization: Bearer \$GF_GATEWAY_RATECHECK_KEY\" -H 'content-type: application/json' -d \"\$(chat_body '$M' hi 1)\" $GW_URL/v1/chat/completions); [ \"\$c\" = 429 ] && exit 0; done; exit 1"
check "Oversized requests are refused (413)"         bash -c "head -c 17000000 /dev/zero | tr '\\0' a | curl -s -o /dev/null -w '%{http_code}' -m 30 -H \"authorization: Bearer \$GF_SELFTEST_KEY\" -H 'content-type: application/json' --data-binary @- $GW_URL/v1/chat/completions | grep -q 413"
check "Prompts are not written to the container log" bash -c "canary=gfcanary\$RANDOM\$RANDOM; curl -s -o /dev/null -m 120 -H \"authorization: Bearer \$GF_SELFTEST_KEY\" -H 'content-type: application/json' -d \"\$(chat_body '$M' \"Repeat: \$canary\" 16)\" $GW_URL/v1/chat/completions; sleep 1; ! docker logs $C 2>&1 | grep -q \"\$canary\""
check "Content logging is off in the config"         bash -c "python3 -c 'import json,sys; c=json.load(open(sys.argv[1]))[\"client\"]; sys.exit(0 if c[\"disable_content_logging\"] and c[\"enforce_auth_on_inference\"] and not c[\"allow_direct_keys\"] else 1)' $GF_GATEWAY_DIR/config.json"
check "No MCP tools are configured"                  bash -c "! grep -q '\"mcp\"' $GF_GATEWAY_DIR/config.json"
gate
