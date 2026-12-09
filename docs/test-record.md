# Test record

Server: GigaForge_DevQuadGPU1 (4x L40S, Ubuntu 26.04). All commands are in the ledger (working/STEPLOG.md, step IDs in brackets).

## MVP end to end (2026-12-09 05:53 UTC) [S12.90]

| Check | Result |
|---|---|
| Gateway on the GB Giga Frost build (skin5) [S9.10, S12.91] | gateway 32/32, https 16/16, public chat "391", console title "Giga Frost" |
| Self-test, all 10 setup steps done [S12.20] | selftest 15/15 (engine + gateway path, restart survival); progress 10 of 10 |
| Steps 0 to 8 gates | preflight 11/11, vpn 8/8, driver 8/8, docker 6/6, gpu-link 4/4, models 4/4, engine 10/10, gateway 31/31, https 16/16 |
| Public URL without key | 401 |
| `/v1/models` with self-test key | `vllm/qwen3.8-27b` |
| Chat through Cloudflare, HTTPS proxy, gateway, vLLM (TP2, cards 0,1) | "391" for 17*23 (correct) |
| Streaming through the same path | 57 SSE chunks |
| Direct IP:443 bypassing Cloudflare | blocked |

## Dry run round 1: two simulated testers (steps preflight, vpn, driver, docker, https)

| Tester | Persona | Outcome | Red tests | Blockers/majors found |
|---|---|---|---|---|
| A | Junior sysadmin, Windows | all steps done | 6 PASS, 2 partial | saved answers could not be changed; first-login/private-repo route; VPN file had no route before VPN; vague "not valid" prompts |
| B | Literal project manager, Mac | all steps done | 7 PASS, 1 FAIL (troubleshooting table coverage) | `setup` skipping saved cross-step answers confused answer order; `Y`/`YES` rejected; table missed real messages |

Key red tests that passed: no sudo, wrong folder, unknown step, mismatched/expired/wrong-host/broken certificates, **Cloudflare Origin certificate on a grey record refused with a plain-language fix**, private IP as floating IP, duplicate/missing VPN users, one-time link reused (410), share before https, running out of answers.

All blockers and majors were fixed (commits b4b9107, 23bc02b). Round 2 runs in the refinement sweep.

## Dry run round 2: full flow from the GitHub page, red team

| Tester | Route | Outcome | Main findings, all fixed |
|---|---|---|---|
| A | Windows, GitHub one-liner | 10 of 10 steps | endless y/n prompt; `0.0.0.0/0` accepted as SSH network; bad certificate path offered again as the default; `0,1` saved as `0\,1` |
| B | Mac, offline zip | 10 of 10 steps | proxy image fallback stopped silently; answers given on the command line were not saved; untested VPN not shown in progress |

## Console round (public address and admin console)

Passed: sign-in page at the address, admin sign-in, 5 wrong passwords give 429 (and work again after a minute), a forged `CF-Connecting-IP` does not get around the limit, no data without signing in (401), gateway stopped gives a friendly 503, switch to VPN-only and back.
Found and fixed: re-running `setup vpn` removed the step 8 HTTPS firewall rules (public address timed out at Cloudflare, error 522). The VPN step now keeps them, and step 8 checks port 443 is open.

## Agent-only runs (weakest model: Claude Haiku), one-line prompt only

The agent got only: "Set up my GPU server with the Gigabrain Field Guide: read https://raw.githubusercontent.com/Gigabrain-South-Africa/GigabrainFieldGuide/main/AGENTS.md and follow it exactly." A facilitator answered its questions as the customer would.

| Run | Result | What stopped it | Fix |
|---|---|---|---|
| 1 (14:19 UTC) | asked the 8 questions correctly; steps 0 to 2 done | Docker Hub timed out once in the docker step; the agent then tried to edit `/etc/docker/daemon.json` by hand (its permissions refused it); `sudo -E` drops answers on Ubuntu 26.04 (sudo-rs) | docker step retries 3 times; new `gigafrost agent set` / `agent run` mode (answers checked and saved by the tool, setup runs in the background, every run ends in one STATUS / YOU DO / TELL THE PERSON block); AGENTS.md rewritten as 4 fixed steps |
| 2 (14:32 UTC) | **10 of 10 steps run, selftest 15/15, https on the public address**, about 30 minutes plus the wait for the person | stopped as designed at the admin password checkpoint until the person confirmed "saved"; the final check then failed one VPN check ("SSH not open to the whole internet") caused by a temporary public SSH rule the facilitator added for remote access | the agent guessed the wrong cause, so the final message now quotes each failed check and points to the fix table; new table row for that check |

What held up under the weak model: it asked before acting, never guessed an answer, never read or printed the admin password, recovered from a passing Ubuntu mirror 404 by simply running again, and stopped (rather than improvising) when a check failed.

## Not yet tested

- A real device connecting to the server's WireGuard VPN (testers could not run the app). The cloud security group must allow UDP 51820.
- A run from the raw snapshot since the shared helpers changed (driver install and reboot, Docker install, full model download).
- First-time admin password choice in a terminal (resets kept the saved password).
