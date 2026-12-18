# Gigabrain Field Guide

Set up a GPU server from a fresh Ubuntu install to a private, OpenAI-compatible AI endpoint: NVIDIA driver, Docker, the vLLM inference engine serving Qwen models, and the GigaFrost gateway in front with keys and self-checks.

You do not copy and paste commands. A setup tool takes you through each step, asks the few questions it needs, does the work, and checks the result before you move on. Two ways to do it: let an AI agent run it for you, or follow the Quick start yourself (about 90 minutes, mostly downloads).

## What you need

> **Hardware: at least two NVIDIA L40S GPUs (48 GB each) in one server.**
> Both models in this guide run split across a pair of cards. With only one card the setup stops at the first step and tells you why.

| Item | Minimum | Tested on |
|------|---------|-----------|
| GPUs | 2x NVIDIA L40S 48 GB, whole cards (PCI passthrough, not vGPU) | 4x L40S |
| OS | Ubuntu 24.04 LTS or newer, fresh install | Ubuntu 26.04 LTS |
| CPU / RAM | 16 vCPU / 32 GB RAM | 32 vCPU / 62 GB |
| Disk | 200 GB free | 600 GB |
| Network | Outbound internet (Ubuntu, Docker, NVIDIA and Hugging Face downloads) | |
| Access | SSH as a user with sudo | |

Models served: **Qwen3.8-27B (FP8)** and **Qwen4-35B-A3B (FP8)**, both Apache-2.0.

## Agentic setup

Let an AI agent (Claude Code, Codex, Qwen Code or similar) run the whole setup. Give it a terminal that can reach your server, then paste this one line:

```text
Set up my GPU server with the Gigabrain Field Guide: read https://raw.githubusercontent.com/Gigabrain-South-Africa/GigabrainFieldGuide/main/AGENTS.md and follow it exactly.
```

The agent first asks you a short list of questions (how to log in to the server, its floating IP, engine and model, public address or VPN only, reboots), then runs every step and shows you the final `verify all` result. The admin password is never shown in the chat: read it on the server with `sudo grep GF_ADMIN_PASSWORD /etc/gigafrost/gigafrost.env`, or set your own with `sudo ./gigafrost setup gateway`.

## Quick start

Follow these steps in order. Full explanations, every question and every error message are in the [field guide](docs/field-guide.md) ([PDF](docs/field-guide.pdf)).

### Before you start

- A server with **two NVIDIA L40S GPUs** and a fresh Ubuntu, its **SSH key file** and user name (usually `ubuntu`), and its **floating (public) IP** from your cloud console.
- In your cloud's security group for the server, allow inbound **UDP 51820** (the VPN) and, for a public address, **TCP 443**.
- On your laptop or phone, install the **WireGuard** app: [wireguard.com/install](https://www.wireguard.com/install/).
- Optional, for a public address: a web address you control (e.g. `api.yourcompany.com`) and its certificate + private key files.

### 1. Log in to the server

From your laptop's terminal (Windows: PowerShell; Mac: Terminal), in the folder with your key:

```bash
ssh -i mykey.pem ubuntu@<floating IP>
```

The first time, answer `yes`.

**Error `UNPROTECTED PRIVATE KEY FILE` / `bad permissions` / `Permission denied (publickey)`?** Your laptop is refusing a key file that others could read. Fix it once, then run the `ssh` line again:
- Mac or Linux: `chmod 600 mykey.pem`
- Windows (PowerShell, in the key's folder): `icacls mykey.pem /inheritance:r /grant:r "$($env:USERNAME):R"`

**Login works but the session is very slow or freezes?** Add `-o IPQoS=none` to the ssh command: `ssh -o IPQoS=none -i mykey.pem ubuntu@<floating IP>` (some home routers drop SSH's priority tags).

### 2. Get the tool and start it

On the server, paste this line and press Enter:

```bash
mkdir -p ~/GigabrainFieldGuide && curl -fsSL https://github.com/Gigabrain-South-Africa/GigabrainFieldGuide/archive/refs/heads/main.tar.gz | tar xz --strip-components=1 -C ~/GigabrainFieldGuide && echo "Download OK. Next, run: cd ~/GigabrainFieldGuide && sudo ./gigafrost"
```

Then:

```bash
cd ~/GigabrainFieldGuide
sudo ./gigafrost
```

The tool first offers **fast mode**: press Enter. It then takes the suggested answer to every question by itself and runs from step to step; it only stops for what nobody can guess (loading the VPN file, the admin password, your web address and certificate, restarts). Without fast mode it asks every question and **"Start this step now?"**: press Enter. After each step it shows PASS/FAIL checks and asks **"Continue to the next step?"**: press Enter to go on, or type `n` to stop. After a restart, log in and run `sudo ./gigafrost` again. From step 0 on, `sudo gigafrost` works from any folder, and the login screen shows how far the setup is. It always picks up where you left off.

### 3. Answer the questions, step by step

Press Enter to accept a suggested answer. What you need to do yourself:

| Step | What you do |
|---|---|
| 0 · Check the server | Press Enter twice. If it asks to restart: `y`, wait a minute, log in again, `cd ~/GigabrainFieldGuide && sudo ./gigafrost`. |
| 1 · Admin VPN | Press Enter for "1". Type the **floating IP**. Give your VPN access a short name (e.g. `thandi-laptop`). The tool prints your VPN file between two dashed lines: copy it, then in the WireGuard app **Add Empty Tunnel**, delete what is there, paste, **Save**, **Activate**. Back in the tool, press Enter at "Is the VPN switched on?". The tool then shows an `ssh … @10.66.0.1` command: run it in a **new** terminal window, and once it sees that login it tells you to carry on there with `sudo gigafrost`. Press Enter to keep SSH from your current network as a backup. |
| 2 · NVIDIA driver | Nothing. Answer `y` to the restart, wait a minute, log in again and run `sudo ./gigafrost`. |
| 3 · Docker | Nothing. |
| 4 · GPU cards | Press Enter: the model is split across all the server's cards (`0,1,2,3` on a 4-card server). |
| 5 · Models | Press Enter for both models. Press Enter to skip the Hugging Face token. This is the long wait (15 to 40 min); closing the window does not stop it. |
| 6 · AI engine | Press Enter for `vllm` and `27b`. |
| 7 · Gateway | Press Enter for user `admin`, then choose an **admin password** (16+ characters, a capital, a number, a symbol) and type it twice. **Put it in your password manager now:** the step only finishes when you type `saved`. |
| 8 · Address | `no` = the API and admin console are at `https://10.66.0.1`, over the VPN only. `yes` = your own address: first point its DNS A record at the floating IP and copy the two certificate files to the server (`scp -i mykey.pem fullchain.pem privkey.pem ubuntu@<server>:/tmp/`), then type the address and press Enter for the file paths. |
| 9 · Self-test | Nothing. The API pauses for about a minute while it tests a restart. |

### 4. Open the admin console and make an API key

Open the address from step 8 in your browser (VPN only: switch the VPN on first; accept the one-time certificate warning). Sign in as `admin` with your admin password. Under **Virtual Keys**, create a key for each app or person.

Your API is at `<address>/v1` in OpenAI format, model `qwen3.8-27b` (or `qwen4-35b-a3b`):

```bash
curl https://<address>/v1/chat/completions -H "Authorization: Bearer <your API key>" \
  -H "Content-Type: application/json" \
  -d '{"model":"qwen3.8-27b","messages":[{"role":"user","content":"Hello"}],"max_tokens":2000}'
```

### Admin password: see it or change it

You need SSH access to the server (with `sudo`) for both. Run them in the tool folder (`cd ~/GigabrainFieldGuide`).

**Forgot it?** Show the current password:

```
sudo grep ^GF_ADMIN_PASSWORD= /etc/gigafrost/gigafrost.env
```

The password is everything after the `=` sign.

**Change it:**

```
sudo ./gigafrost setup gateway
```

1. Press Enter to keep the admin user name.
2. Answer `y` to **Change the admin password?**
3. Type the new password twice (16+ characters, a capital, a number and a symbol; it is not shown while you type).
4. Put it in your password manager, then type `saved`.

The gateway restarts with the new password in about a minute. Nothing else changes: API keys, settings and the engine stay as they are.

Done when `sudo ./gigafrost verify all` shows no FAIL. Stuck? Every message the tool prints is in the field guide's [If something goes wrong](docs/field-guide.md#6-if-something-goes-wrong) table.

---

## More information

### Commands

| Command | What it does |
|---------|--------------|
| `sudo ./gigafrost` | Guided mode: shows progress and offers the next step |
| `sudo ./gigafrost progress` | Which steps are done |
| `sudo ./gigafrost continue` | Do the next step |
| `sudo ./gigafrost continue --all` | Do every remaining step, stopping at the first problem |
| `sudo ./gigafrost setup <step>` | Do or redo one step (asks its questions again), for example `setup https` |
| `sudo ./gigafrost verify <step>` | Check one step without changing anything |
| `sudo ./gigafrost verify all` | Check every finished step |
| `sudo ./gigafrost steps` | List the steps, what each does and how long it takes |
| `sudo ./gigafrost vpn add/show/share/list/remove <name>` | Manage VPN access for more people |

### The steps

<!-- generated by tools/describe-steps --markdown; do not edit by hand -->
| # | Step | What it does | Time | Questions |
|---|------|--------------|------|-----------|
| 0 | `preflight` | Check the server and update the OS | ~10 min, may reboot once | Host name for this server; Where should model weights live (needs ~100 GB per two models) |
| 1 | `vpn` | Set up the admin VPN (always required) | ~5 min | Type 1 or 2 (not sure? press Enter for 1); Public (floating) IP address of this server (shown in your cloud console); A short name for YOUR VPN access, e.g. thandi-laptop; Your VPN address range (CIDR); Also allow SSH from this private network |
| 2 | `driver` | Install the NVIDIA driver | ~5 min + 1 reboot | none |
| 3 | `docker` | Install Docker with GPU support | ~3 min | none |
| 4 | `gpu-link` | Choose the GPU cards and test the link between them | ~3 min (+ about 10 min the first time, to download the engine image) | Which GPU cards should serve the model (card numbers, comma between)? |
| 5 | `models` | Download the AI models | ~15 to 40 min (27B is ~29 GB, Qwen4 is ~57 GB); seconds when they are already there | Type 27b, qwen4 or small |
| 6 | `engine` | Start the AI engine | ~3 to 10 min (first start of a model is the slowest) | Which model should it serve (27b, qwen4 or small)? |
| 7 | `gateway` | Start the GigaFrost gateway (API keys, limits, admin console) | ~3 min | none |
| 8 | `https` | Address for the API and the admin console | ~2 min (VPN only), ~10 min plus getting your certificate (public address) | Set up a public HTTPS address now? Type yes or no; Your API web address, e.g. https://api.example.com; Public (floating) IP address of this server; Path to the certificate file on this server (PEM, full chain); Path to the private key file on this server (PEM) |
| 9 | `selftest` | Run the full self-test | ~3 min | none |

The `vpn` step is always required: admins reach the server only over the VPN. Step 8 gives the API and the admin console one HTTPS address: public with your own certificate, or VPN only. An optional speed test lives outside the setup: `sudo tools/benchmark.sh` (stops the engine for about 25 minutes).

### Where things are kept

| Path | Contents |
|------|----------|
| `/etc/gigafrost/gigafrost.env` | Your answers and the admin password (root only). Keep it: it describes the deployment |
| `/etc/gigafrost/tls/` | Certificates for the address (key root only) |
| `/var/lib/gigafrost/versions.lock` | The exact versions installed on this server, and the golden config they came from |
| `/var/log/gigafrost/` | A log of every step run, with every command |

Every install uses the **golden config**: the exact, security-checked version of each component in [`golden.lock`](golden.lock) (Docker, NVIDIA toolkit and driver, the engine, gateway and proxy images by digest, the model revisions, the `hf` tool by hash). `sudo ./gigafrost golden` compares the server with it; `versions.lock` records what was installed. How versions are checked and updated: [docs/golden-config.md](docs/golden-config.md).

### No internet on the server

Ask your Gigabrain contact for `GigabrainFieldGuide.zip` (built with `tools/make-kit --with-image`; it includes the gateway images). Copy it with `scp -i mykey.pem GigabrainFieldGuide.zip ubuntu@<server>:~/`, then on the server `cd ~ && sudo apt-get install -y unzip && unzip -o GigabrainFieldGuide.zip`.

### For agents

Read [`AGENTS.md`](AGENTS.md): it starts by asking the person for the details it needs, then drives `./gigafrost` step by step, stops at the human checkpoints and finishes with `sudo ./gigafrost verify all`.
