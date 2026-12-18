# Giga Frost Field Guide · Private AI endpoint on two L40S GPUs

**Version:** Draft, 2026-12-09.

This guide takes a brand-new Ubuntu GPU server to a private, secured AI endpoint:

- an AI model (**Qwen3.8-27B**, **Qwen4-35B-A3B**, or the tiny **Qwen3.5-0.8B** for a quick test) on an inference engine (**vLLM**), split across the server's GPUs;
- the **Giga Frost gateway** in front of it: API keys, per-key limits, no prompt logging, admin console;
- access only over a **VPN**, plus an optional **public HTTPS address** with your own certificate.

You do not need to be a Linux expert. You run one tool, `sudo ./gigafrost`. It walks you through the steps, asks a few questions, and after each step shows a list of checks marked **PASS** or **FAIL**.

---

## 1. Before you start

### What you need

| Item | Detail |
|---|---|
| **GPU server** | **At least two NVIDIA L40S GPUs (48 GB each)** in one server. With fewer, the first step stops and tells you why. |
| **Operating system** | A fresh **Ubuntu 26.04 LTS** (24.04 or newer works). |
| **Addresses** | The server's **private address** (usually starts with `10.`, `172.` or `192.168.`) and its **public "floating" IP**, both shown in your cloud console. |
| **Login** | A user name and SSH key file (e.g. `mykey.pem`). |
| **Firewall / security group** | Allow inbound **UDP 51820** (VPN). For the optional public address, also **TCP 443**. |
| **Disk** | At least **150 GB free** (the first step checks this): both models (27B ~29 GB, Qwen4 ~57 GB) plus ~60 GB of engine images. |
| **Time** | About 90 minutes, mostly downloads. |
| **Public address (optional)** | A web address you control (e.g. `api.yourcompany.com`), its DNS, and a certificate + private key for it. |

### Words used in this guide

| Word | Meaning |
|---|---|
| **Terminal** | Where you type commands. Windows: **Terminal** or **PowerShell**. Mac: **Terminal**. |
| **SSH** | How you log in to the server from your terminal. |
| **Floating IP** | The server's public internet address. Not the `10.x.x.x` one. |
| **VPN** | A private, encrypted connection between your computer and the server. All admin work uses it. |
| **WireGuard** | The free VPN app this guide uses (Windows, Mac, Linux, iPhone, Android). |
| **Engine** | The program that runs the AI model on the GPUs (vLLM). |
| **Gateway** | Giga Frost: the front door to the engine. It checks API keys and applies limits. |
| **API key** | A secret string an app sends with each request to prove it may use the AI. |
| **sudo** | Put in front of a command to run it as administrator. If it asks for a password, it is your own login password. |
| **Certificate** | The file that proves to browsers that your address is really yours. It comes with a private key file that must stay secret. |
| **DNS record** | The entry that points your web address (e.g. `api.yourcompany.com`) to the server's floating IP. |
| **Grey / orange cloud** | Cloudflare DNS setting: grey = "DNS only", orange = "Proxied" through Cloudflare. |

---

## 2. Log in and get the setup tool

**Log in** from your laptop's terminal (use your key, user and address):

```
ssh -i mykey.pem ubuntu@<floating IP>
```

- From your own laptop, use the **floating IP**. From another server in the same cloud network, use the **private address**.
- The first time, answer `yes` to `Are you sure you want to continue connecting?`.
- Windows: `ssh` and `scp` are built in (no PuTTY needed). Run them in the folder that holds your key file.
- Windows, error `UNPROTECTED PRIVATE KEY FILE`: in PowerShell, in that folder, run once:
  `icacls mykey.pem /inheritance:r /grant:r "$($env:USERNAME):R"`
- Mac or Linux, the same error: run once `chmod 600 mykey.pem`.

**Get the tool.** On the server, copy this line, paste it and press Enter (no account or token needed):

```
mkdir -p ~/GigabrainFieldGuide && curl -fsSL https://github.com/Gigabrain-South-Africa/GigabrainFieldGuide/archive/refs/heads/main.tar.gz | tar xz --strip-components=1 -C ~/GigabrainFieldGuide && echo "Download OK. Next, run: cd ~/GigabrainFieldGuide && sudo ./gigafrost" && echo "Done."
```

It prints `Done.` Running it again later updates the tool to the newest version (your answers and settings on the server are kept).

**No internet on the server?** Ask your Gigabrain contact for `GigabrainFieldGuide.zip` (it also contains the gateway images). On **your laptop**, in the folder with the zip and your key: `scp -i mykey.pem GigabrainFieldGuide.zip ubuntu@<server address>:~/`. Then **on the server**: `cd ~ && sudo apt-get install -y unzip && unzip -o GigabrainFieldGuide.zip`.

Then start:

```
cd ~/GigabrainFieldGuide
sudo ./gigafrost
```

---

## 3. How the setup tool works

`sudo ./gigafrost` is the only command you must remember. Each time you run it, it shows which steps are done, explains the next one, and asks **"Start this step now?"** (press Enter for yes).

- **Questions.** A suggested answer is shown as `[press Enter for: ...]`. If there is none, type the answer. If you type something not allowed, the tool says what is allowed and asks again (up to 3 times).
- **Fast mode.** The first time you run `sudo ./gigafrost`, it offers fast mode (press Enter). Every question with a suggested answer is then answered by itself and the steps follow each other without asking. You still answer what nobody can guess: loading the VPN file, the admin password, whether you want a public web address (and its certificate), and restarts. Every automatic answer is shown on screen (`-> ... (suggested answer, fast mode)`). To change one later: `sudo ./gigafrost setup <step>` asks every question again. To switch fast mode off: `sudo sed -i "/^GF_ACCEPT_DEFAULTS=/d" /etc/gigafrost/gigafrost.env`.
- **Results.** Every step ends with PASS/FAIL checks and a green **DONE: step ...** or a red **NOT DONE: step ...** banner. Questions that need your answer always start with a yellow **>>** on their own line. Each FAIL line says what is wrong. Fix it and run `sudo ./gigafrost` again.
- **Safe to repeat.** Finished work is not redone. A lost connection mid-step is fine: log in again and run it again.
- **Changing an answer.** Answers are remembered. To change one, run the step by name, e.g. `sudo ./gigafrost setup https`; it asks again with your old answer as the suggestion. Answers that belong to another step (for example the floating IP, set in the `vpn` step) are shown as `-> value (saved answer)` and not asked again.
- **Guided mode vs. `setup`.** Guided mode (`sudo ./gigafrost`) first asks "Start this step now?"; `setup <step>` starts straight away with the step's own questions.
- **Yes/no questions** accept `y`, `yes`, `n`, `no` in any capitals.
- **Reboots.** Some steps need a restart. The tool asks first. Afterwards wait a minute, log in, `cd GigabrainFieldGuide`, run `sudo ./gigafrost`.
- **Logs.** Every run writes a log in `/var/log/gigafrost/`.

| Command | What it does |
|---|---|
| `sudo ./gigafrost` (after step 0 also `sudo gigafrost` from any folder) | Guided mode: does the next step, then asks "Continue to the next step?" after each one |
| `sudo ./gigafrost progress` | Which steps are done |
| `sudo ./gigafrost continue --all` | Run all remaining steps one after another |
| `sudo ./gigafrost setup <step>` | Run (or redo) one step, asking every question again |
| `sudo ./gigafrost verify <step>` / `verify all` | Re-run only the checks; changes nothing |
| `sudo ./gigafrost steps` | List every step with what it does |
| `sudo ./gigafrost vpn add/share/list/remove <name>` | Manage who has VPN access |
| `sudo ./gigafrost golden` | Compare what is installed with the golden config (the pinned, security-checked versions) |

---

## 4. The steps

| # | Step (script) | What it does | Time | You need to answer |
|---|---|---|---|---|
| 0 | `preflight` (`stages/00-preflight.sh`) | Checks the server, installs updates | ~10 min, may reboot | host name, models folder |
| 1 | `vpn` (`stages/01-vpn.sh`) | Admin VPN + firewall (always required) | ~5 min | VPN type, floating IP, your VPN name, backup SSH network |
| 2 | `driver` (`stages/02-driver.sh`) | NVIDIA driver | ~5 min + reboot | nothing |
| 3 | `docker` (`stages/03-docker.sh`) | Docker with GPU support | ~3 min | nothing |
| 4 | `gpu-link` (`stages/04-gpu-link.sh`) | Picks the GPU cards, tests the link | ~3 min (+10 min first image download) | which cards |
| 5 | `models` (`stages/05-models.sh`) | Downloads the models | 15 to 40 min | which models, optional HF token |
| 6 | `engine` (`stages/06-engine.sh`) | Starts vLLM with the downloaded model | 3 to 15 min | model, only if more than one is downloaded |
| 7 | `gateway` (`stages/07-gateway.sh`) | Giga Frost gateway: keys, limits, console | ~3 min | admin user, admin password |
| 8 | `https` (`stages/08-https.sh`) | Address for the API and the admin console: public, or VPN only | ~2 to 10 min | yes/no; for public: web address, certificate files |
| 9 | `selftest` (`stages/09-selftest.sh`) | Full end-to-end self-test | ~5 min | nothing |

The step list in the tool always matches this table: `sudo ./gigafrost steps`.

---

### Step 0 · `preflight` · Check the server

**What it does.** Confirms there are at least two L40S GPUs with 48 GB each, enough memory, disk and internet access. Then installs all Ubuntu updates and the build tools the driver needs.

**Questions**

| Question | What to answer |
|---|---|
| Host name for this server | Press Enter to keep it, or a short name like `ai-server-1` |
| Where should model weights live | Press Enter (`/opt/models`) |

**What you see.** Package updates scroll by. If a new Linux kernel was installed, the tool shows **The server must restart now** and asks `Restart the server now?`: press Enter. Wait about 1 minute, log in again and run `sudo gigafrost` (from step 0 on it works from any folder, and the login screen shows how far the setup is).

**Done when** all checks pass (GPUs found, disk, memory, internet, updates applied).

**If it fails.** `Only 1 NVIDIA GPU found` means the server type is too small: choose one with two L40S. Disk or internet failures say what to free up or open.

---

### Step 1 · `vpn` · Admin VPN (always required)

**What it does.** Sets up a WireGuard VPN on the server (or uses your company VPN). Then turns on the firewall so SSH is allowed only over the VPN and from one private network you choose (your backup way in). The firewall never goes on if it would cut off your current connection. If you have not connected the VPN yet, the firewall still goes on (you keep SSH through the backup network), and `sudo ./gigafrost progress` shows **VPN not tested yet** next to the step until you connect and run `sudo ./gigafrost verify vpn`.

**Before you start.** Install the WireGuard app on your laptop or phone (wireguard.com/install). Make sure UDP 51820 is allowed in your cloud security group.

**Questions**

| Question | What to answer |
|---|---|
| Type 1 or 2 | Press Enter (1 = set up WireGuard here). Choose 2 only if you already have a company VPN that reaches this server; you then give its range, e.g. `10.8.0.0/24` |
| Public (floating) IP address | The floating IP from the cloud console (not the `10.x.x.x` one) |
| A short name for YOUR VPN access | e.g. `thandi-laptop` (lower-case, digits, dashes) |
| Is the VPN switched on? | Load the VPN file (below), switch it on in the app, then answer `y`. The tool waits up to 60 s for it to connect. Not ready yet? Answer `n`: the step continues and says clearly that the VPN is **not tested**; connect later and run `sudo ./gigafrost verify vpn` |
| Also allow SSH from this private network | Press Enter. The suggestion is your cloud's private network (the one your login comes from, or else the server's own), kept as a backup way in if the VPN breaks: only machines inside your cloud network can use it. `none` = VPN-only SSH. SSH from the internet (the public IP) is always closed after this step |

**Loading your VPN file.** The tool prints your VPN file on the screen, between `----- copy from the next line -----` and `----- copy up to the line above -----`, with the steps above it:

1. Install the WireGuard app: [wireguard.com/install](https://www.wireguard.com/install).
2. In the app choose **Add Empty Tunnel** (Mac: **+** at the bottom left; Windows: the arrow next to **Add Tunnel**). Delete the text the app puts there, paste all the text between the dashed lines, give it a name, **Save**.
3. Click **Activate**, then press Enter in the tool at "Is the VPN switched on?".

**Hand-over to a new window.** Once the VPN is connected, the tool shows the command to log in over it, for example `ssh -o IPQoS=none -i <your key file> ubuntu@10.66.0.1`. Keep the first window open, run that command in a **new** terminal window, and wait: as soon as the tool sees your login arrive over the VPN it says **Your login over the VPN works** and tells you to type `sudo gigafrost` in the new window. That run turns the firewall on, so SSH only works over the VPN from then on. You can never lock yourself out this way: the firewall only goes on from a window that is already inside the VPN (or from the backup network you chose).

The file is your key to the VPN: it is never written to a log. Show it again any time with `sudo gigafrost vpn show <name>`. Other ways: a phone QR code with `sudo gigafrost vpn show <name> --qr`, or a one-time download link with `sudo gigafrost vpn share <name>` (only with a public address from step 8).

**Done when** the firewall is on, SSH is open only to the VPN and your chosen network, WireGuard runs and starts at boot, and your connection is still allowed. From now on you can log in with `ssh -i mykey.pem ubuntu@10.66.0.1` over the VPN.

**Add people later:** `sudo ./gigafrost vpn add sipho-phone`, `vpn share sipho-phone` (one-time link, 24 h), `vpn list`, `vpn remove sipho-phone`.

**If it fails.** "No connection yet": check that the app says Active and that UDP 51820 is open in the security group. "Firewall not enabled yet": you are logged in from an address the firewall would block. Switch the VPN on, log in over `10.66.0.1`, run `sudo ./gigafrost setup vpn` again.

---

### Step 2 · `driver` · NVIDIA driver

**What it does.** Installs the golden NVIDIA data-centre driver (the `-server-open` branch and build in `golden.lock`), switches on persistence mode, and holds the driver packages so an automatic update cannot break them. Then restarts the server.

**Questions.** None. If it asks `Restart the server now?`, press Enter, wait a minute, log in again and run `sudo ./gigafrost`.

**Done when** `nvidia-smi` shows at least two cards with 48 GB each, persistence is on, and the packages are held.

**If it fails.** Run `sudo ./gigafrost setup driver` again after the reboot. A FAIL on "driver loaded" right after install means the restart has not happened yet.

---

### Step 3 · `docker` · Docker with GPU support

**What it does.** Installs the golden versions of Docker and the NVIDIA Container Toolkit (exact versions from `golden.lock`, held so `apt upgrade` cannot move them), with log rotation so logs cannot fill the disk. Docker is restarted only if its settings change.

**Questions.** None.

**Done when** a test container sees all GPUs.

---

### Step 4 · `gpu-link` · GPU cards and link test

**What it does.** Asks which GPU cards will run the model (2, 4 or 8; the model is split evenly across them, so more cards means more speed and room for users), downloads the engine image the first time, then has the chosen cards add up a 256 MB block together ten times. That proves they can work as a pair, and measures how fast.

**Questions**

| Question | What to answer |
|---|---|
| Which GPU cards should serve the model | Press Enter: all the server's cards, e.g. `0,1,2,3` (the tool lists your cards first). Type `0,1` to use only two |

**What you see.** A card list, then a one-line result such as `bus bandwidth 17.0 GB/s, result correct`. "Cards cannot read each other's memory directly" is normal on cloud servers and not an error.

**Done when** both cards are visible inside a container, the result is correct, and the speed is above the minimum.

---

### Step 5 · `models` · Download the models

**What it does.** Downloads the models you choose from Hugging Face at the exact revision in the golden config, as a background service: closing the window or losing the connection does not stop it. Running the step again picks up where it left off. Afterwards every file is checked for presence and size.

**Questions**

| Question | What to answer |
|---|---|
| Which model | `27b` (recommended, press Enter), `qwen4`, or `small` (Qwen3.5-0.8B, ~2 GB, to test the whole setup in minutes). Always asked, also in fast mode |
| Hugging Face token | Press Enter to skip (all the models are public). What you type is hidden |

**What you see.** The size to download, free disk space, then a progress line. "Already downloaded, complete and up to date" if they are there.

**Done when** each chosen model has its config, tokenizer and every weight file at the right size.

---

### Step 6 · `engine` · Start the AI engine

**What it does.** Starts the engine with your model, split across your two cards (tensor parallel 2). The engine runs in a container on a **private Docker network with no internet and no open ports**; only the gateway can reach it. It restarts by itself after a reboot. The settings are saved in `/etc/gigafrost/engine.env`.

**Questions**

| Question | What to answer |
|---|---|
| Which model | Only asked when more than one model is downloaded: `27b`, `qwen4` or `small` |
| Check for a newer image now? | Press Enter |

A combination that the current engine release cannot run is refused with the reason.

| Engine + model | Tested on 2x L40S | Load time | Speed, one user |
|---|---|---|---|
| vLLM + Qwen3.8-27B | works | ~2.5 min | ~44 tokens/s |
| vLLM + Qwen4-35B-A3B | works (uses the engine's `qwen4` image) | ~3.6 min | ~126 tokens/s |
| vLLM + Qwen3.5-0.8B | quick test only: answers are not checked for correctness | | |

**What you see.** "Waiting for the engine to load the model onto the GPUs", then "Ready after N min". The first start is the slowest (up to ~15 min).

**Done when** the engine is healthy, lists the model name (`qwen3.8-27b` or `qwen4-35b-a3b`), answers a chat question, streams, and handles a tool call. A check also confirms it has no port open on the server.

**If it fails.** The tool shows the last engine log lines in plain words. "Ran out of GPU memory" means something else is using the cards (`nvidia-smi`) or the memory setting must be lowered in `/etc/gigafrost/engine.env`; then `sudo ./gigafrost setup engine`.

---

### Step 7 · `gateway` · Giga Frost gateway

**What it does.** Starts the Giga Frost gateway in front of the engine:

- every API request needs a key;
- each key has its own model list and rate limit;
- prompts and answers are never logged;
- the admin console requires a login; after step 8 you open it in a browser at your address and sign in with the admin password.

The container is hardened: it runs as a normal user, with a read-only file system, all extra privileges removed, memory limits, and the image pinned to the version installed.

**Questions**

| Question | What to answer |
|---|---|
| Admin user name for the gateway console | Press Enter for `admin`, or your own |
| Admin password (typed twice, hidden) | At least 16 characters, with upper- and lower-case letters, a number and a special character (e.g. `!` or `-`); no spaces, and not containing "admin", "gigafrost", "bifrost", "password" or the server name. Store it in your password manager |
| Change the admin password? | Only asked on `setup gateway` re-runs. `y` to set a new one |
| Type the word saved once the password is in your password manager | Store the password first (password manager), then type `saved`. **The step does not finish without this**: nobody can sign in to the console without the password |

**The admin console** opens in your browser at the address from step 8 (next step). Sign in as `admin` (or your own user name) with the admin password you chose here. Create an API key for each app or person under **Virtual Keys**, choose the models it may use and its limits. Keys made in the console can be lost when the gateway restarts. Keep a copy, and re-check them after every `setup gateway`.

**Forgot the admin password?** Run `sudo ./gigafrost setup gateway` and answer `y` to "Change the admin password?".

**Done when** all gateway checks pass. Among them: no key gives 401, a wrong key gives 401, an over-limit key gets 429, oversized requests get 413, prompts are not in the logs, and the self-test key gets an answer from the engine.

**Gateway image.** The step installs the Gigabrain **Giga Frost** build of the Bifrost gateway (Apache-2.0; licence files are in `/licenses` inside the image). It downloads the public image `ghcr.io/gigabrain-south-africa/giga-frost` from GitHub Packages (no account needed) and pins the exact version it got. **No internet access to `ghcr.io`?** Ask your Gigabrain contact for the file `giga-frost-<version>.tar`, copy it to the server (`scp -i mykey.pem giga-frost-<version>.tar ubuntu@10.66.0.1:/tmp/`), and run the step again: it loads the file instead. Only if neither works does the step ask for a GitHub user name and a token with `read:packages` (not shown, not saved, removed straight after the download).

---

### Step 8 · `https` · Address for the API and the admin console

**What it does.** Gives the API and the **Giga Frost admin console** one HTTPS address. You choose one of two:

- **Public address** (answer `yes`): your own web address (e.g. `https://api.yourcompany.com`) with **your own certificate**. Works from anywhere.
- **VPN only** (answer `no`): `https://10.66.0.1`, with a certificate this server makes. Works only while your VPN is on. Nothing else is needed: skip the "Before you start" list below.

In both cases you then open the address in a browser and sign in with the admin password from step 7. API calls without a key are refused at the door (401). Sign-in attempts (right or wrong) are limited to 5 per minute per address, so passwords cannot be guessed quickly. If Cloudflare proxies the address (orange cloud), port 443 is opened to Cloudflare's addresses only.

**VPN only: the certificate warning.** Your browser warns once that it does not know the certificate. Either accept the warning, or install this server's certificate authority on your laptop: show it with `sudo cat /etc/gigafrost/tls/internal-ca.crt`, save the text as `gigafrost-ca.crt`, and open the file (Mac: Keychain Access, set to "Always Trust"; Windows: Install Certificate, "Trusted Root Certification Authorities"). Apps that call the API over the VPN use the same file (`curl --cacert gigafrost-ca.crt ...`).

**Changing it later.** Run `sudo ./gigafrost setup https` again and answer the first question the other way. Switching to VPN only stops the public address at once.

**Before you start** (public address only)

1. **DNS:** an **A record** for your address pointing to the floating IP.
2. **Certificate + key** for that address, as two files (`fullchain.pem`, `privkey.pem`), key without a password.
   - **Cloudflare Origin certificate** (free, Cloudflare dashboard → SSL/TLS → Origin Server): needs the **orange** cloud.
   - **Public certificate** (from a certificate provider): works with grey or orange.
3. **Copy only those two files** to the server, from your laptop over the VPN:
   `scp -i mykey.pem fullchain.pem privkey.pem ubuntu@10.66.0.1:/tmp/`
   (If your VPN is not on, use the address you log in with instead of `10.66.0.1`.)

**Questions**

| Question | What to answer |
|---|---|
| Set up a public HTTPS address now? | `yes` for your own public address, `no` for the VPN-only address `https://10.66.0.1` (the questions below are then skipped) |
| Your API web address | e.g. `https://api.yourcompany.com` |
| Certificate / private key path | Press Enter for `/tmp/fullchain.pem` and `/tmp/privkey.pem` |

**Before changing anything** the tool checks that:

- the certificate and key belong together, cover your address and have not expired;
- your address points to this server or to Cloudflare;
- **the grey/orange setting suits the certificate type**;
- port 443 is reachable.

Any problem stops the step with nothing changed and a message saying what to fix.

After installing, the tool offers to **delete the uploaded copies in `/tmp`** (answer `y`): the private key should not stay there. The installed copy is in `/etc/gigafrost/tls/`, readable by root only.

**Done when** the address answers over HTTPS with a trusted certificate, shows the **Giga Frost sign-in page**, and signing in with the admin password works. The checks also confirm that the console settings need a sign-in, port 80 is closed, old TLS 1.1 is refused, API calls without a key get 401 and, if orange, 443 accepts only Cloudflare.

**Open it now:** go to your address in a browser, sign in, and create your first API key under **Virtual Keys**. Too many wrong passwords give "Too many sign-in attempts": wait one minute. If the page says Giga Frost is starting or stopped, run `sudo ./gigafrost verify gateway` on the server.

**Limit to know.** Through Cloudflare (orange), a single non-streaming answer that takes longer than 100 seconds is cut off (error 524). Apps should use streaming for long answers.

---

### Step 9 · `selftest` · End-to-end self-test

**What it does.** Tests the engine and, once the gateway is up, the whole path with the self-test key:

- chat, streaming, tool calls and JSON output;
- a long prompt;
- 8 requests at once;
- restart survival (the engine restarts once: the API is unavailable for about a minute during this step).

Prints a results table. Run it any time with `sudo ./gigafrost verify selftest`.


---

## 5. Using your API

The API speaks the OpenAI format. Use the gateway address:

- **over the VPN (no public address):** `https://10.66.0.1/v1` while the VPN is on (trust the server's certificate as described in step 8);
- **publicly (step 8):** `https://api.yourcompany.com/v1`.

```
curl https://api.yourcompany.com/v1/chat/completions \
  -H "Authorization: Bearer <your API key>" \
  -H "Content-Type: application/json" \
  -d '{"model":"qwen3.8-27b","messages":[{"role":"user","content":"Hello"}],"max_tokens":2000}'
```

- **Model names:** `qwen3.8-27b`, `qwen4-35b-a3b` or `qwen3.5-0.8b`, whichever the engine step started. `/v1/models` lists it with the engine in front (`vllm/qwen3.8-27b`); both forms work in requests.
- **Thinking models:** both models reason before answering. Give `max_tokens` of at least 2000, or the reply can come back empty.
- **Key headers accepted:** `Authorization: Bearer`, `x-api-key`, `x-bf-vk`, `x-goog-api-key`, `api-key`.

---

## 6. If something goes wrong

| You see | Do this |
|---|---|
| `Run with sudo` | `sudo ./gigafrost` |
| `No such file or directory` / `command not found` | `cd ~/GigabrainFieldGuide` first |
| `sudo: gigafrost: command not found` | Type the `./` in front: `sudo ./gigafrost` |
| `x Which step?` | Name a step after `verify` or `setup`, e.g. `sudo ./gigafrost verify vpn`, or `verify all` |
| `is not allowed: use one private range` (VPN step) | Press Enter for the suggested private network, or type `none`. Whole-internet ranges like `0.0.0.0/0` are never allowed for SSH |
| `Type the full path, starting with /` | Certificate paths start with `/`, e.g. `/tmp/fullchain.pem` (not `fullchain.pem` or `~/fullchain.pem`) |
| `is not a PEM certificate` / `is not a PEM private key` | You copied the wrong file, or a `.pfx`/`.der` file. You need the text files that start with `-----BEGIN` |
| `This certificate is not trusted by browsers` | It is self-signed or from a private authority. Use a public certificate or a Cloudflare Origin certificate, or answer `no` to the public-address question to use the VPN-only address |
| `Saved as: <name>` | The tool tidied your answer (lower case, no spaces). Nothing to do |
| You typed a wrong answer | `sudo ./gigafrost setup <step>`: asks again with your old answer suggested |
| `Connection timed out` after the VPN step | Switch the VPN on, `ssh -i mykey.pem ubuntu@10.66.0.1` |
| `Only 1 NVIDIA GPU found` | The server needs two L40S GPUs |
| `There is no step called ...` | `sudo ./gigafrost steps` lists the names |
| A step says **NOT done** | Read the FAIL lines, fix, run again |
| Engine "ran out of GPU memory" | Check `nvidia-smi` for other programs; lower the memory setting in `/etc/gigafrost/engine.env`; `setup engine` |
| API answers 401 | Missing or wrong API key |
| API answers 429 | That key's rate limit; wait or raise it in the console |
| API answers 524 (public address) | Answer took over 100 s through Cloudflare; use streaming |
| `Human checkpoint: a person must read the admin password` (agent setup) | Run `sudo grep ^GF_ADMIN_PASSWORD= /etc/gigafrost/gigafrost.env` on the server yourself, store it in your password manager, then tell your agent it is saved |
| `Stopped: the password must be saved before you continue` | Save the password (see it with `sudo grep ^GF_ADMIN_PASSWORD= /etc/gigafrost/gigafrost.env`), then `sudo ./gigafrost setup gateway` and type `saved` |
| `Could not download a test image from Docker Hub` | The server cannot reach Docker Hub right now. Wait a minute and run `sudo ./gigafrost setup docker`; if it keeps failing, allow outbound HTTPS to `registry-1.docker.io` |
| `Stopped after 3 tries` | Nothing was changed. Run the same command again and type an answer the message allows |
| `The Giga Frost gateway image could not be downloaded` | The server cannot reach `ghcr.io`. Allow outbound HTTPS to `ghcr.io` and `pkg-containers.githubusercontent.com`, or copy `giga-frost-<version>.tar` from your Gigabrain contact to `/tmp` on the server, then `sudo ./gigafrost setup gateway` |
| `... Cloudflare Origin certificate ... GREY (DNS only)` | In Cloudflare DNS click the record's grey cloud so it turns orange (Proxied), or use a public certificate. Then `sudo ./gigafrost setup https` |
| `Cannot read /tmp/....pem` | Copy the certificate files to the server first (step 8, "Before you start"), then `setup https` |
| `certificate and the private key do not belong together` / `not for <your address>` / `has expired` | You copied the wrong files. Get the matching certificate + key for your address, copy them, `setup https` |
| `Share links need a public address` | Use `sudo gigafrost vpn show <name>` (prints the file; add `--qr` for a phone) instead, or set up a public address in step 8 |
| `Too many sign-in attempts from your address` | 5 wrong sign-ins in a minute. Wait one minute, then sign in with the right password. Forgot it: `sudo ./gigafrost setup gateway`, answer `y` to change it |
| Browser page "Giga Frost is starting or stopped" | The gateway is not running. On the server: `sudo ./gigafrost setup gateway` starts it again (`verify gateway` only checks) |
| `No VPN access called '<name>'` | Check the name with `sudo ./gigafrost vpn list`, or add it: `sudo ./gigafrost vpn add <name>` |
| `FAIL Port 443 open to Cloudflare only` / `FAIL Port 443 is open in the firewall` | The HTTPS firewall rules are missing. Run `sudo ./gigafrost setup https` (keeps your certificate) |
| Browser warns about the certificate at `https://10.66.0.1` | Expected for the VPN-only address. Accept it, or install the server's CA (step 8) |
| `The Giga Frost proxy image could not be downloaded` | Allow outbound HTTPS to `ghcr.io` and `pkg-containers.githubusercontent.com`, or copy `gf-proxy-<version>.tar` from your Gigabrain contact to `/tmp`, then `sudo ./gigafrost setup https` |
| VPN: `No connection yet` | WireGuard app shows Active? UDP 51820 allowed in the cloud security group? Endpoint in the file = floating IP:51820? |
| VPN: `Skipped. Nobody has tested the VPN yet` / `the VPN has NOT been tested yet` | Connect later, then `sudo ./gigafrost verify vpn` |
| `Please type y or n` | Type `y` or `n` and press Enter. After 3 other answers the step stops without changing anything |
| `'<answer>' is not valid here` | The message lists what is allowed (capitals and spaces are fine). After 3 tries the step stops; run it again |
| `Step '<name>' is not done yet. Do it first` | Steps run in order. Run the command it shows, then the one you wanted |
| `No answer received (the input closed)` | The window or connection closed during a question. Log in again and run the same command |
| `That password is not strong enough` / `The two passwords are different` | At least 16 characters with a capital, a number and a symbol, not containing `admin`; type it the same way twice |
| `SSH not open to the whole internet` (FAIL) | Someone added a firewall rule that lets SSH in from anywhere (for example `sudo ufw allow 22` or `ufw limit 22/tcp`). See it with `sudo ufw status`, remove it with `sudo ufw delete limit 22/tcp` (or `delete allow 22/tcp`), then `sudo ./gigafrost verify vpn`. Make sure you can still get in over the VPN or the private network first |
| SSH is very slow or freezes, although the login itself works | Your router or internet link drops SSH's priority tags. On your laptop add `-o IPQoS=none` to the ssh command (e.g. `ssh -o IPQoS=none -i mykey.pem ubuntu@<floating IP>`), or for good: add the line `IPQoS none` to `~/.ssh/config` (Mac/Linux) or `%USERPROFILE%\.ssh\config` (Windows). Step 0 also stops the server sending them. If it is still slow, the network card's packet size may be too big: `sudo ./gigafrost setup preflight` fixes that too |
| `sudo: ./gigafrost: command not found` | You are not in the tool folder. Run `cd ~/GigabrainFieldGuide` first, or (after step 0) just `sudo gigafrost` from any folder |
| `UNPROTECTED PRIVATE KEY FILE` (on your laptop) | See section 2 (`icacls` on Windows, `chmod 600` on Mac) |
| Anything else | Send the newest file in `/var/log/gigafrost/` to your Gigabrain contact |

---

## 7. Optional: speed test

Not part of the setup. When the server is not in use, `sudo tools/benchmark.sh` measures speed and response times at 1, 8 and 32 users at once and, on a four-GPU server, compares one engine on two cards with two engines on four cards. **It stops the engine for about 25 minutes** and restores it afterwards. Results: `/var/log/gigafrost/benchmark-*.md`.

## 8. What is where on the server

| Path | What |
|---|---|
| `/etc/gigafrost/gigafrost.env` | Your answers (root only) |
| `/etc/gigafrost/engine.env` | Engine choice and settings |
| `/etc/gigafrost/gateway/` | Gateway settings (secrets root only) |
| `/etc/gigafrost/vpn/clients/` | VPN files per person |
| `/etc/gigafrost/tls/` | Your certificate and key (key root only) |
| `/opt/models/` | Model files |
| `/var/lib/gigafrost/` | Which steps are done; gateway data |
| `/var/log/gigafrost/` | A log of every run |
| `/var/lib/gigafrost/versions.lock` | What was installed, and from which golden config |

**Versions.** Nothing is installed at "latest". Every component (Docker, the NVIDIA toolkit and driver, the engine, gateway and proxy images, the model revisions, the download tool) has one exact version in the tool's `golden.lock`, checked for known vulnerabilities before release and again every week. Ubuntu's own packages still get Ubuntu's security updates. `sudo ./gigafrost golden` shows any difference. Details: `docs/golden-config.md`.

**Open ports:**

- 22 (SSH), only from the VPN and the private network you chose;
- 51820/udp (WireGuard);
- 443: public address = open (Cloudflare-only when orange); VPN only = from the VPN range only, on 10.66.0.1.

The engine and gateway open nothing to the outside.
