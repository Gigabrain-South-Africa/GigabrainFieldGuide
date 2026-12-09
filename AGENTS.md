# AGENTS.md · Agentic deployment of the Giga Frost stack

This file is for an AI agent (Claude Code, Codex, Qwen Code or similar). A person has asked you to set up their GPU server with this repository, probably with one short sentence pointing here. **Everything you need is in this file.** You learn the server details by asking the person (section 0), then you drive the setup tool, `./gigafrost`, and stop for the person only at the points listed under **Human checkpoints** (section 5).

The human guide is [docs/field-guide.md](docs/field-guide.md). Both describe the same tool, so the commands and checks are identical.

## 0. Start here: ask the person

You start with no details. That is expected: **do not refuse and do not guess.** Send the person ONE message with the questions below, numbered, each with its short explanation, and wait for the answers. Use the defaults for anything they leave blank. Never invent values, never use example values from this file, and never auto-detect the floating IP.

1. **How do I reach the server?** The SSH command you use to log in, e.g. `ssh -i <key file> ubuntu@<address>`. (If you are already running on the server itself, say so.)
2. **The server's floating (public) IP**, as shown in your cloud console. The VPN uses it.
3. **Which private network should keep SSH access** once the firewall is on, as a backup if the VPN is down. Default: the private /24 your SSH session comes from (you can work this out after connecting; confirm it with the person).
4. **A short name for the first VPN user** (lower-case, digits, dashes). Default: `admin-laptop`.
5. **Engine and model:** `vllm` or `sglang`, and `27b` (Qwen3.8-27B) or `qwen4` (Qwen4-35B-A3B). Default: `vllm` + `27b`. (`sglang` + `qwen4` does not run on L40S.)
6. **Which two GPU cards** to use. Default: `0,1`.
7. **Public HTTPS address?** `no` (default) = the API and admin console are at `https://10.66.0.1`, reachable over the VPN only. `yes` = your own web address: then give the address, confirm its DNS A record points at the floating IP, and copy the certificate (full chain) and private key to the server as `/tmp/fullchain.pem` and `/tmp/privkey.pem`.
8. **May the server reboot** when a step needs it (new kernel, NVIDIA driver)? Default: ask me each time.

When you have the answers:

- Test the SSH command once. If it fails, tell the person the exact error and ask for a corrected command. Do not continue without working SSH.
- Get the tool on the server (public, no token needed):
  `mkdir -p ~/GigabrainFieldGuide && curl -fsSL https://github.com/Gigabrain-South-Africa/GigabrainFieldGuide/archive/refs/heads/main.tar.gz | tar xz --strip-components=1 -C ~/GigabrainFieldGuide`
- Map the answers to the variables in section 3 and follow section 4.

## 0b. Help the person when they seem stuck

Many people running this are not Linux or network experts. At every stage, watch for signs that the person is struggling:

- they answer "I don't know", "where do I find that?", or ask what a word means;
- the same step or check fails twice, or their reply doesn't match what you asked;
- they paste an error, go quiet after a hand-off task, or sound frustrated or unsure.

When you see any of these, **offer help before moving on**: say in one or two plain sentences what you need and why, then give the exact clicks or commands for their system (ask whether they use Windows, Mac or Linux if it matters). Offer one thing at a time, check it worked, then continue. Never take over a task that is theirs to do (connecting the VPN app, DNS, their certificate, cloud console settings); guide them through it instead. Common sticking points and the help to offer:

| Where | Help to offer |
|---|---|
| SSH key refused (`UNPROTECTED PRIVATE KEY FILE`, `Permission denied`) | Windows PowerShell in the key's folder: `icacls <key> /inheritance:r /grant:r "$($env:USERNAME):R"`; Mac/Linux: `chmod 600 <key>`. Check the user name (often `ubuntu`) and that they use the floating IP from outside the cloud |
| Finding the floating IP | Cloud console, the server's page: the public / floating / external IP, not the `10.x` or `192.168.x` one |
| Loading the VPN file (`vpn` step) | Install WireGuard (wireguard.com/install). Show the file with `sudo cat /etc/gigafrost/vpn/clients/<name>.conf`; they copy all of it, then in WireGuard: **Add empty tunnel** (Windows/Mac) or **+ → Create from scratch**, paste, Save, Activate. Phone: `sudo ./gigafrost vpn show <name>` prints a QR code |
| VPN will not connect | The cloud security group must allow inbound **UDP 51820**; the app must say Active; the file's `Endpoint` must be the floating IP |
| DNS record (`https`, public) | In their DNS provider: add an **A record**, name = the address's first part (e.g. `api`), value = the floating IP. Cloudflare: Origin certificate needs the **orange** cloud |
| Copying certificate files | From their laptop, in the folder with the files: `scp -i <key> fullchain.pem privkey.pem <user>@<server>:/tmp/`. Only those two files, never the SSH key |
| Browser warning at `https://10.66.0.1` | Expected for the VPN-only address. Accept it, or install the server's CA: `sudo cat /etc/gigafrost/tls/internal-ca.crt` |
| Admin password | Never paste it in chat. They read it themselves on the server: `sudo grep GF_ADMIN_PASSWORD /etc/gigafrost/gigafrost.env`, or set their own with `sudo ./gigafrost setup gateway` |
| Anything else | The field guide's "If something goes wrong" table (docs/field-guide.md, section 6) maps every message the tool prints to a fix |

## 1. Goal and definition of done

Deploy, on one Ubuntu server with **at least two NVIDIA L40S (48 GB)**:

- an inference engine (vLLM or SGLang) serving Qwen3.8-27B or Qwen4-35B-A3B across two GPUs (tensor parallel 2);
- the Giga Frost gateway in front of it (API keys, limits, no prompt logging);
- an admin VPN, and one HTTPS address for the API and the admin console: public with the customer's own certificate, or VPN-only.

**Done** means both of these hold:

- `sudo ./gigafrost progress` shows every required step as `[done]`;
- `sudo ./gigafrost verify all` ends with no FAIL line.

Report the output of `verify all` to the human as evidence. Never claim done from your own reading of the logs.

## 2. Rules

1. **Use the tool, not ad-hoc commands.** Every change goes through `sudo ./gigafrost setup <step>`. Don't edit files in `/etc/gigafrost`, firewall rules, containers or packages by hand. If a step fails, read its FAIL lines and its log, fix the cause (usually an answer or a missing file), and re-run the step.
2. **One step at a time, in order.** Run `continue`, or `setup <step>` for the next step `progress` shows. Don't skip a step that is not marked optional.
3. **Non-interactive mode.** Export `GF_NONINTERACTIVE=1`. Every question is then answered from the environment or from `/etc/gigafrost/gigafrost.env`, and a missing answer with no default stops the step with a message naming the key. Provide answers as environment variables (table below).
4. **Secrets.** Never print, log, commit or echo the admin password, API keys, HF token or the TLS private key. They live in `/etc/gigafrost/gigafrost.env` (root, mode 600) and `/etc/gigafrost/tls`. To test the API, read the key inside a single remote command, as the self-test does. Never copy it into your own output.
5. **Do not lock yourself out.** The `vpn` step turns on a firewall that allows SSH only from the VPN range and from `GF_SSH_EXTRA_CIDR`. Set `GF_SSH_EXTRA_CIDR` to the private network your SSH session comes from (e.g. `10.0.0.0/24`). The step refuses to enable the firewall if your session would be blocked. Treat that refusal as a stop: don't work around it.
6. **Reboots.** `preflight` (new kernel) and `driver` may reboot the server. In non-interactive mode (or with `GF_AUTO_REBOOT=1`) the tool reboots **by itself without asking**, so get the human's OK before running those two steps. After a reboot, wait until SSH answers again, then run `continue`.
7. **Latest releases.** The tool resolves the newest driver, Docker, engine images and model revisions at run time and records them in `/var/lib/gigafrost/versions.lock`. Never pin a version yourself.
8. **Never inspect generated content beyond the self-test's pass/fail.**

## 3. Answers (environment variables)

| Key | Step | Meaning | Default / example |
|---|---|---|---|
| `GF_HOSTNAME` | preflight | Server host name | current name |
| `GF_MODELS_DIR` | preflight | Where model files go | `/opt/models` |
| `GF_VPN_MODE` | vpn | `1` = WireGuard set up here, `2` = customer's own VPN | `1` |
| `GF_PUBLIC_IP` | vpn, https | Floating (public) IP. **Ask the person** (question 2); never auto-detect it (the outbound IP often differs) | (no default) |
| `GF_VPN_FIRST_PERSON` | vpn | Name of the first VPN user (mode 1) | `ops-laptop` |
| `GF_VPN_CIDR` | vpn | Customer VPN range (mode 2 only) | `10.8.0.0/24` |
| `GF_SSH_EXTRA_CIDR` | vpn | Private network that may still SSH in, or `none` | your session's /24 |
| `GF_ENGINE_GPUS` | gpu-link | Two card numbers | `0,1` |
| `GF_ENGINE_MODELS` | models | `27b`, `qwen4` or `both` | `both` |
| `GF_ENGINE_NAME` | engine | `vllm` or `sglang` | `vllm` |
| `GF_ENGINE_MODEL_KEY` | engine | `27b` or `qwen4` (SGLang + qwen4 is refused on L40S) | `27b` |
| `GF_ADMIN_USER` | gateway | Console admin user | `admin` |
| `GF_ADMIN_PASSWORD` | gateway | Optional. If unset in non-interactive mode a strong one is generated and stored, never printed | (generated) |
| `GF_HTTPS` | https | `yes` = public address with the customer's certificate; `no` = VPN-only address `https://10.66.0.1` (certificate made on the server) | `no` |
| `GF_API_URL` | https | Public address | `https://api.example.com` |
| `GF_TLS_CERT_SRC` / `GF_TLS_KEY_SRC` | https | Certificate (full chain) and key already copied to the server | `/tmp/fullchain.pem`, `/tmp/privkey.pem` |
| `GF_AUTO_REBOOT` | preflight, driver | `1` = reboot without asking, also in interactive mode (non-interactive mode always reboots) | `0` |

## 4. Procedure

```bash
# 0. On the server, as a sudo user, in the tool folder (downloaded in section 0)
cd ~/GigabrainFieldGuide
# Write the person's answers from section 0 into a file, one KEY=value per line, no spaces, no secrets:
#   GF_NONINTERACTIVE=1 GF_PUBLIC_IP GF_VPN_FIRST_PERSON GF_SSH_EXTRA_CIDR GF_ENGINE_GPUS GF_ENGINE_NAME
#   GF_ENGINE_MODEL_KEY GF_ENGINE_MODELS (same as GF_ENGINE_MODEL_KEY) GF_HTTPS GF_AUTO_REBOOT
#   and only if GF_HTTPS=yes: GF_API_URL GF_TLS_CERT_SRC=/tmp/fullchain.pem GF_TLS_KEY_SRC=/tmp/privkey.pem
nano ~/gf-answers.env; chmod 600 ~/gf-answers.env
sudo env $(cat ~/gf-answers.env) ./gigafrost progress

# 1. Run the next step, repeat until progress shows everything done
sudo env $(cat ~/gf-answers.env) ./gigafrost continue        # one step; read the PASS/FAIL list each time
#    after a reboot: reconnect, cd back, run continue again

# 2. Final evidence
sudo ./gigafrost verify all
```

Pass the answers with `sudo env $(cat ~/gf-answers.env) ./gigafrost ...`. Do not rely on `sudo -E`: Ubuntu 26.04 uses sudo-rs, which drops your exported variables. Once a step has run, its answers are saved, so later runs don't need the variables.

| # | Step | Needs from the human | Typical time | Reboot |
|---|---|---|---|---|
| 0 | preflight | nothing | 10 min | maybe |
| 1 | vpn | floating IP; someone to load the VPN file on a device (optional) | 5 min | no |
| 2 | driver | nothing | 5 min | yes |
| 3 | docker | nothing | 3 min | no |
| 4 | gpu-link | nothing | 3 min (+10 min image download) | no |
| 5 | models | nothing (HF token optional) | 15 to 40 min | no |
| 6 | engine | nothing | 3 to 15 min | no |
| 7 | gateway | nothing (public image; file fallback, see 5) | 3 min | no |
| 8 | https | public address: address, DNS record, certificate + key files on the server; VPN only: nothing | 2 to 10 min | no |
| 9 | selftest | nothing | 3 min | no |

`sudo ./gigafrost steps` and `tools/describe-steps` (JSON) give every step's questions and checks. They are generated from the scripts and are always current.

## 5. Human checkpoints (stop and ask)

| When | Ask for |
|---|---|
| Before `vpn` | Nothing new if section 0 was answered. Confirm the private SSH network before the firewall goes on |
| `vpn` step, guided WireGuard | Optional: a person to import the VPN file and confirm it connects (`sudo cat /etc/gigafrost/vpn/clients/<name>.conf`) |
| Before `preflight` and `driver` | Permission for the server to reboot (non-interactive mode reboots automatically) |
| `gateway` cannot get the image | The image is public (`ghcr.io/gigabrain-south-africa/giga-frost`): the server needs outbound HTTPS to ghcr.io and pkg-containers.githubusercontent.com. If that is blocked, ask for the image file `giga-frost-<version>.tar` copied to `/tmp` |
| After `gateway` (**mandatory, never skip**) | The step stops with `Human checkpoint: a person must read the admin password`. Tell the person to run `sudo grep ^GF_ADMIN_PASSWORD= /etc/gigafrost/gigafrost.env` on the server themselves and store it in their password manager. Wait until they confirm in their own words that it is saved. Only then add `GF_ADMIN_PASSWORD_SAVED=saved` to the answers file and run `setup gateway` again. Never read, print or relay the password yourself, and never set this answer without their confirmation |
| Before `https` | Whether a public address is wanted. If yes: the address, confirmation that the DNS A record points to the floating IP, and the certificate + key copied to `/tmp` |
| Any step fails twice with the same FAIL line | The FAIL line and the newest log in `/var/log/gigafrost/` |

## 6. Interpreting failures

- Every FAIL line says what is wrong in plain words. The log of the run is printed at the start (`log: /var/log/gigafrost/<step>-<time>.log`).
- `x <message>` lines are hard stops. Nothing after them ran. They name the fix and usually the command to re-run.
- A wrong saved answer: export the corrected variable and run `sudo env $(cat ~/gf-answers.env) ./gigafrost setup <step>`. In non-interactive mode the environment value wins over the saved one only if you also remove the saved line, so do both: `sudo sed -i '/^GF_KEY=/d' /etc/gigafrost/gigafrost.env`.
- Engine failures: the step shows the engine's last log lines. Out of GPU memory means something else is on the cards (`nvidia-smi`), or `GF_ENGINE_FLAGS` in `/etc/gigafrost/engine.env` needs a lower memory fraction.
- Known traps on this hardware are recorded in the field guide's troubleshooting table and in the step scripts' comments.

## 7. Afterwards

- API: `http(s)://<address>/v1`, OpenAI format.
  - Model name: `qwen3.8-27b` or `qwen4-35b-a3b`.
  - Keys: send them in `Authorization: Bearer`.
  - `max_tokens`: use at least 2000, because both models think before answering.
- Admin console: open `GF_API_URL` (public address, or `https://10.66.0.1` over the VPN) in a browser and sign in with `GF_ADMIN_USER` and the admin password. The `https` step's checks prove this sign-in works; quote them as evidence. Sign-ins are limited to 5 per minute per address: never loop login attempts.
- Optional speed test, not part of setup and only when the server is idle: `sudo tools/benchmark.sh` (stops the engine for about 25 minutes).
