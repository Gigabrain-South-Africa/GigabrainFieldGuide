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
