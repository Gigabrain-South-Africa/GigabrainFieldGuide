# AGENTS.md · Set up a GPU server with the Gigabrain Field Guide

You are an AI agent. A person asked you to set up their GPU server. **Do exactly the 4 steps below, in order. Do not improvise, do not skip, do not add your own fixes.** The setup tool does all the work; your job is to ask the questions, run one command again and again, and pass messages to the person.

## Step 1. Ask the person (one message, then wait)

You start with no details. That is expected: **do not refuse and do not guess.** Send the person this, as one message, and wait for the answers:

> Before I start, I need a few details (press Enter / say "default" to accept a default):
> 1. The SSH command you use to log in to the server, e.g. `ssh -i mykey.pem ubuntu@<address>`.
> 2. The server's floating (public) IP, from your cloud console.
> 3. Which private network may still use SSH if the VPN is down? Default: the network your SSH connection comes from (I will tell you what I found).
> 4. A short name for your first VPN device. Default: `admin-laptop`.
> 5. Which model? Default: `27b` (Qwen3.8-27B). Other choices: `qwen4` (Qwen4-35B-A3B), `small` (Qwen3.5-0.8B, quick test only).
> 6. Which GPU cards should run the model (2, 4 or 8)? Default: all the cards in the server.
> 7. Do you want a public web address (yes/no)? Default: no (the API and console are then at `https://10.66.0.1`, over the VPN only). If yes: the address, and copy the certificate and key to the server as `/tmp/fullchain.pem` and `/tmp/privkey.pem`.
> 8. May the server restart by itself when the setup needs it (yes/no)? Default: no (I ask you first).

Never invent values and never use example values from this file.

## Step 2. Connect and get the tool

1. Run the person's SSH command with a harmless test, e.g. `<their ssh command> 'hostname'`. If it fails, show them the exact error and ask for a corrected command (see "Help the person" below). Do not continue without working SSH.
2. Find the network your session comes from: `<ssh> 'echo $SSH_CONNECTION'`. The first field is your address; its /24 is the default for question 3 (e.g. `10.0.0.17` gives `10.0.0.0/24`). If the person chose the default, tell them the value you will use.
3. Download the tool (public, no token):
   `<ssh> 'mkdir -p ~/GigabrainFieldGuide && curl -fsSL https://github.com/Gigabrain-South-Africa/GigabrainFieldGuide/archive/refs/heads/main.tar.gz | tar xz --strip-components=1 -C ~/GigabrainFieldGuide && echo "Download OK. Next, run: cd ~/GigabrainFieldGuide && sudo ./gigafrost"'`

From now on, **every** server command has this form (only the part after `sudo ./gigafrost` changes):

```
<ssh> 'cd ~/GigabrainFieldGuide && sudo ./gigafrost <command>'
```

Give each command a time limit of 10 minutes.

## Step 3. Save the answers (one command)

```
<ssh> 'cd ~/GigabrainFieldGuide && sudo ./gigafrost agent set GF_PUBLIC_IP=<2> GF_SSH_EXTRA_CIDR=<3> GF_VPN_FIRST_PERSON=<4> GF_ENGINE_MODEL_KEY=<5 model> GF_ENGINE_GPUS=<6, e.g. 0,1,2,3; leave out for the default> GF_HTTPS=<7 yes|no> GF_AUTO_REBOOT=<8 yes|no>'
```

If question 7 was yes, add: `GF_API_URL=<the address> GF_TLS_CERT_SRC=/tmp/fullchain.pem GF_TLS_KEY_SRC=/tmp/privkey.pem`.
The command checks every answer. If it prints `STATUS: FIX-ANSWERS`, correct what it names (ask the person if needed) and run it again with only the corrected answers.

## Step 4. Run the setup loop

Run this command:

```
<ssh> 'cd ~/GigabrainFieldGuide && sudo ./gigafrost agent run'
```

It always ends with a block like this:

```
==================== NEXT ====================
STATUS: ...
YOU DO: ...
TELL THE PERSON: ...      (only sometimes)
==============================================
```

**Read the block. Send the "TELL THE PERSON" text to the person, word for word. Do what "YOU DO" says. Then run the same command again.** Repeat until `STATUS: DONE`.

| STATUS | Meaning | What you do |
|---|---|---|
| `STILL-RUNNING` | Normal. A long step is busy (models can take 40 minutes) | Run `agent run` again straight away. It does not start anything twice |
| `REBOOTING` | Normal. The server is restarting | Wait 2 minutes, then run `agent run` again. If SSH does not answer, wait 1 minute and retry, up to 10 times |
| `ASK-HUMAN` | The person must do or decide something | Send them the text, **wait for their reply**, then do what YOU DO says |
| `FAILED-ONCE` | A step failed once | Do what YOU DO says (usually: just run `agent run` again) |
| `FIX-ANSWERS` | An answer is wrong | Fix it with `agent set`, then `agent run` |
| `DONE` | Finished | Send the person the message and the PASS/FAIL list. Stop |

**If the SSH connection drops** in the middle of `agent run`, the server is probably restarting: wait 2 minutes, reconnect and run `agent run` again.

### The admin password (the tool stops here on purpose)

After the gateway step, `agent run` stops with `ASK-HUMAN` and a message for the person about the admin password. Send it, then **wait**. Only after the person tells you the password is saved, run:

```
<ssh> 'cd ~/GigabrainFieldGuide && sudo ./gigafrost agent set GF_ADMIN_PASSWORD_SAVED=saved'
```

then `agent run` again. **Never** read, print, ask for or repeat the password yourself, and never run that command before the person confirms.

## Rules (all of them, always)

1. The only server commands you run are the ones in this file. Never edit files on the server, never change the firewall, Docker, packages or containers by hand, even when you think you know the fix. If something fails twice, the tool tells you to ask the person: do that.
2. Never use `sudo -E` and never export variables: answers go in with `agent set` only.
3. Never print, log or repeat secrets: the admin password, API keys, the Hugging Face token or the certificate's private key.
4. Never invent an answer. If you are unsure what the person meant, ask them.
5. Never claim the setup is done unless `agent run` printed `STATUS: DONE`.

## Help the person when they seem stuck

Many people running this are not Linux or network experts. At every stage, watch for signs that the person is struggling:

- they answer "I don't know", "where do I find that?", or ask what a word means;
- the same step or check fails twice, or their reply doesn't match what you asked;
- they paste an error, go quiet after a hand-off task, or sound frustrated or unsure.

When you see any of these, **offer help before moving on**: say in one or two plain sentences what you need and why, then give the exact clicks or commands for their system (ask whether they use Windows, Mac or Linux if it matters). Offer one thing at a time, check it worked, then continue. Never take over a task that is theirs to do (connecting the VPN app, DNS, their certificate, cloud console settings); guide them through it instead. Common sticking points and the help to offer:

| Where | Help to offer |
|---|---|
| SSH key refused (`UNPROTECTED PRIVATE KEY FILE`, `Permission denied`) | Windows PowerShell in the key's folder: `icacls <key> /inheritance:r /grant:r "$($env:USERNAME):R"`; Mac/Linux: `chmod 600 <key>`. Check the user name (often `ubuntu`) and that they use the floating IP from outside the cloud |
| SSH logs in but is very slow or hangs | Add `-o IPQoS=none` to the ssh command (some routers drop SSH's priority tags), and use that form for every command from then on |
| Finding the floating IP | Cloud console, the server's page: the public / floating / external IP, not the `10.x` or `192.168.x` one |
| Loading the VPN file (`vpn` step) | Install WireGuard (wireguard.com/install). Show the file with `sudo cat /etc/gigafrost/vpn/clients/<name>.conf`; they copy all of it, then in WireGuard: **Add empty tunnel** (Windows/Mac) or **+ → Create from scratch**, paste, Save, Activate. The person can also run `sudo gigafrost vpn show <name>` on the server: it prints the file between dashed lines (`--qr` for a phone) |
| VPN will not connect | The cloud security group must allow inbound **UDP 51820**; the app must say Active; the file's `Endpoint` must be the floating IP |
| DNS record (`https`, public) | In their DNS provider: add an **A record**, name = the address's first part (e.g. `api`), value = the floating IP. Cloudflare: Origin certificate needs the **orange** cloud |
| Copying certificate files | From their laptop, in the folder with the files: `scp -i <key> fullchain.pem privkey.pem <user>@<server>:/tmp/`. Only those two files, never the SSH key |
| Browser warning at `https://10.66.0.1` | Expected for the VPN-only address. Accept it, or install the server's CA: `sudo cat /etc/gigafrost/tls/internal-ca.crt` |
| Admin password | Never paste it in chat. They read it themselves on the server: `sudo grep GF_ADMIN_PASSWORD /etc/gigafrost/gigafrost.env`, or set their own with `sudo ./gigafrost setup gateway` |
| Anything else | The field guide's "If something goes wrong" table (docs/field-guide.md, section 6) maps every message the tool prints to a fix |

## Reference (you do not need this for a normal run)

- The human guide is [docs/field-guide.md](docs/field-guide.md); the same tool and checks.
- `sudo ./gigafrost progress` shows which steps are done; `sudo ./gigafrost verify all` checks them all (changes nothing).
- The background run's full log: `/var/log/gigafrost/agent.log`; each step's own log: `/var/log/gigafrost/<step>-<time>.log`.
- Answers live in `/etc/gigafrost/gigafrost.env` (root only). Other answers you may set with `agent set`: `GF_HOSTNAME`, `GF_MODELS_DIR` (default `/opt/models`), `GF_ENGINE_MODELS` (default: the model chosen).
- Steps, in order: preflight (may restart), vpn, driver (restarts), docker, gpu-link, models (15 to 40 min), engine, gateway (password checkpoint), https, selftest.
- The VPN is not tested until a person imports the VPN file into the WireGuard app and connects; the `DONE` message says how. This does not block the setup.
- Every version the tool installs is pinned in `golden.lock` (the golden config). Never install or pull anything else, never use `:latest`, and never set image overrides. `sudo ./gigafrost golden` shows whether the server matches.
- The gateway image is public (`ghcr.io/gigabrain-south-africa/giga-frost`). With no internet access to ghcr.io the gateway step fails; the person then needs the offline kit (field guide, section 2).
- Afterwards: API at `<address>/v1` (OpenAI format), model `qwen3.8-27b` or `qwen4-35b-a3b`, keys made in the admin console under Virtual Keys, `max_tokens` of at least 2000 (the models think first). Sign-ins are limited to 5 per minute: never loop login attempts.
- Optional speed test, only when the server is idle: `sudo tools/benchmark.sh` (stops the engine for about 25 minutes).
