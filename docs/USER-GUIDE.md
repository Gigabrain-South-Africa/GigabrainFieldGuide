# Gigabrain Field Guide · User guide

**Draft for dry-run testing.** Covers the steps built so far: preflight, vpn, driver, docker and https. Engine, gateway and self-test steps follow.

This guide takes you from a brand-new server to a private AI endpoint. You do not need to be a Linux expert. You will type a handful of commands; a setup tool does the rest and tells you, in plain words, whether each step worked.

---

## 1. Before you start

### What you need

| | |
|---|---|
| **A GPU server** | At least **two NVIDIA L40S GPUs** (48 GB each) in one server. With fewer, setup stops at the first step and tells you why. |
| **Ubuntu** | A fresh Ubuntu 24.04 or newer install. |
| **The server's addresses** | Its **private address** (for example `10.0.0.182`) and its **public "floating" IP** (for example `209.61.41.169`). Both are on the server's page in your cloud console. |
| **A login** | A user name and an SSH key file (for example `mykey.pem`) that can log in to the server. |
| **About 90 minutes** | Most of it is waiting for downloads. |
| **For the optional public address only** | A web address you control (for example `api.yourcompany.com`), access to its DNS, and a certificate + private key for it. |

### Words used in this guide

| Word | Meaning |
|---|---|
| **Terminal** | The window where you type commands. Windows: open **Terminal** or **PowerShell**. Mac: open **Terminal**. |
| **SSH** | How you log in to the server from your terminal. |
| **Floating IP** | The server's public internet address, shown in your cloud console. Not the `10.x.x.x` address. |
| **VPN** | A private, encrypted connection between your computer and the server. Admin work happens over it. |
| **WireGuard** | The free VPN app this guide uses (Windows, Mac, Linux, iPhone, Android). |
| **Certificate** | The file that lets browsers and apps trust your web address over HTTPS. You get it from your IT team or certificate provider. |
| **Grey / orange cloud** | If your DNS is at Cloudflare: grey = "DNS only" (traffic goes straight to your server), orange = "Proxied" (traffic goes through Cloudflare first). |

---

## 2. Log in to the server

In your terminal, type (replace the key file, user and address with yours):

```
ssh -i mykey.pem ubuntu@209.61.41.169
```

Which address to use:

- **From your own laptop at home or in the office:** the **floating IP** (for example `209.61.41.169`), unless your cloud provider tells you otherwise.
- **From another server in the same cloud network:** the **private address** (for example `10.0.0.182`).

Use the same address for every `scp` command in this guide. Once the VPN step is done you can also log in over the VPN with `ssh -i mykey.pem ubuntu@10.66.0.1`.

> **Windows:** use **Terminal** or **PowerShell**; `ssh` and `scp` are built in and PuTTY is not needed. Run `ssh` and `scp` from the folder that holds your key file (for example `cd Downloads`), or give the full path to the key.

The first time, you are asked `Are you sure you want to continue connecting?`. Type `yes` and press Enter.

> **Windows tip:** if you see `UNPROTECTED PRIVATE KEY FILE`, your key file is readable by others. Move it into your user folder (for example `C:\Users\you\.ssh\`) and try again.

## 3. Get the setup tool

Your Gigabrain contact gives you the setup tool in one of two ways:

- **GitHub access** (you were invited to the repository). On the server type the command below. When it asks for a username and password, use your GitHub username and a **personal access token** as the password (GitHub → Settings → Developer settings → Personal access tokens), not your normal password.
  ```
  git clone https://github.com/Gigabrain-South-Africa/GigabrainFieldGuide.git
  ```
- **A zip file** (`GigabrainFieldGuide.zip`). Copy it from your laptop with `scp -i mykey.pem GigabrainFieldGuide.zip ubuntu@<server address>:` and on the server run `sudo apt-get install -y unzip && unzip GigabrainFieldGuide.zip`.

Then go into the folder:

```
cd GigabrainFieldGuide
```

## 4. Run the setup

```
sudo ./gigafrost
```

That is the only command you need to remember. Each time you run it, it:

1. shows which steps are done,
2. explains the next step and how long it takes,
3. asks **"Start this step now?"**. Press Enter for yes.

At the end of every step you see a list of checks marked **PASS** or **FAIL**, and either **"Step ... is done"** or **"Step ... is NOT done"**. If a step is not done, read the FAIL lines: each one says what is wrong. Fix that, then run `sudo ./gigafrost` again. You can run it as often as you like; finished steps are not redone.

**Questions:** some steps ask you something. If there is a suggested answer it is shown as `[press Enter for: ...]`; press Enter to accept it. If there is no suggestion (for example the floating IP), type the answer and press Enter. If you type something that is not allowed, the tool says what is allowed and asks again.

**Changing an answer:** answers are remembered so the guided mode does not ask twice. To change one (a typo, a wrong file path), run that step again by name, for example `sudo ./gigafrost setup https`: it asks every question again with your previous answer as the suggestion.

**Reboots:** two steps need the server to restart. The tool asks first. After the restart, wait about one minute, log in again (section 2), go back into the folder (`cd GigabrainFieldGuide`) and run `sudo ./gigafrost` again.

---

## 5. The steps

<!-- generated by tools/describe-steps --markdown; do not edit by hand -->
| # | Step | What it does | Time | Questions |
|---|------|--------------|------|-----------|
| 0 | `preflight` | Check the server and update the OS | ~10 min, may reboot once | Host name for this server; Where should model weights live (needs ~100 GB per two models) |
| 1 | `vpn` | Set up the admin VPN (always required) | ~5 min | Type 1 or 2 (not sure? press Enter for 1); Public (floating) IP address of this server, e.g. 203.0.113.10; A short name for YOUR VPN access, e.g. thandi-laptop; Your VPN address range (CIDR); Also allow SSH from this private network |
| 2 | `driver` | Install the NVIDIA driver | ~5 min + 1 reboot | none |
| 3 | `docker` | Install Docker with GPU support | ~3 min | none |
| 8 | `https` | Public HTTPS address for the API | ~10 min, plus getting your certificate | Set up a public HTTPS address now? Type yes or no; Your API web address, e.g. https://api.example.com; Public (floating) IP address of this server; Path to the certificate file on this server (PEM, full chain); Path to the private key file on this server (PEM) |
<!-- end generated -->

Steps 4 to 7 (GPU link test, models, engine, gateway) and 9 (self-test) are being added; this draft covers the steps above.

### Step `preflight` · Check the server

Checks the server has two L40S GPUs, enough memory, disk and internet, then installs updates.

- **"Host name for this server"**: press Enter to keep the current name, or type a short name such as `ai-server-1` (lower-case letters, digits and dashes).
- **"Where should model weights live"**: press Enter.
- If updates installed a new system kernel, the tool asks to restart. Say yes, then continue as described under **Reboots** above.

### Step `vpn` · Admin VPN (always required)

From now on, admins reach this server over an encrypted VPN. The tool asks:

**"Type 1 or 2"**: if you have never used a VPN, press Enter (that picks 1).
- **1** (recommended): the tool sets up a WireGuard VPN for you.
- **2**: you already have a company VPN that reaches this server. You are then asked for its address range (ask your network team; it looks like `10.8.0.0/24`).

If you chose **1**:

- **"Public (floating) IP address"**: type the floating IP from your cloud console, for example `209.61.41.169`. **Not** the `10.x.x.x` address.
- **"A short name for YOUR VPN access"**: for example `thandi-laptop`. Lower-case, no spaces.
- Install the WireGuard app on your laptop or phone ([wireguard.com/install](https://www.wireguard.com/install/)). The tool then shows your VPN file and ways to load it. On a laptop the easiest is **copy and paste**:
  1. In the server window run the `sudo cat ...` command the tool shows. A short text starting with `[Interface]` appears.
  2. Select and copy all of it.
  3. In WireGuard choose **Add empty tunnel** (Windows/Mac: the small arrow next to "Add Tunnel"), delete the text already in the box, paste yours, give it a name, **Save**, then **Activate**.

  On a phone: tap **+**, **Scan from QR code**, and scan the code on your screen.
- The tool waits for your device to connect and tells you when the VPN works. **The firewall is switched on only after this**, so you cannot lock yourself out. If it never connects, check that UDP port 51820 is allowed in your cloud's security group for this server.
- **"Also allow SSH from this private network"**: press Enter to accept the suggestion. It keeps your current way in working as a backup. Type `none` only if your security team requires VPN-only SSH.

The firewall is then switched on: SSH is allowed only over the VPN (the VPN's own addresses, `10.66.0.x`) and from the private network you chose. **It will not lock you out**: if your current connection would be blocked, the tool stops before switching anything on and tells you to log in over the VPN (`ssh -i mykey.pem ubuntu@10.66.0.1`) and run the step again.

**Adding more people later** (each person gets their own access):

```
sudo ./gigafrost vpn add sipho-phone        # shows a QR code and a file
sudo ./gigafrost vpn share sipho-phone      # one-time download link (needs the https step), works once, expires in 24 h
sudo ./gigafrost vpn list                   # who has access and when they last connected
sudo ./gigafrost vpn remove sipho-phone     # take access away
```

### Step `driver` · NVIDIA driver

No questions. Installs the newest NVIDIA data-centre driver, then asks to restart. Say yes, then continue as described under **Reboots**.

### Step `docker` · Docker with GPU support

No questions. Installs Docker and checks that programs inside it can use the GPUs.

### Step `https` · Public web address (optional)

Without this step the API is reachable over the VPN only. With it, people and apps can also use it from the internet at your own address, for example `https://api.yourcompany.com`, over HTTPS. **You provide the address, the DNS record and the certificate**; the tool does not buy or create them.

Before you start:

1. **DNS:** create an **A record** for your address pointing to the server's **floating IP**.
2. **Certificate:** get a certificate (full chain) and its private key for that address, as two files, for example `fullchain.pem` and `privkey.pem`. The key must not have a password.
   - If your DNS is at Cloudflare you can create a free **Cloudflare Origin certificate** (Cloudflare dashboard → SSL/TLS → Origin Server → Create certificate). It only works with the **orange cloud** (Proxied) switched on.
3. **Copy only these two files to the server**, from a terminal **on your laptop** (not your SSH key or anything else):
   ```
   scp -i mykey.pem fullchain.pem privkey.pem ubuntu@10.66.0.1:/tmp/
   ```
   (`10.66.0.1` is the server over the VPN. Your VPN must be switched on.)

Then run `sudo ./gigafrost setup https`. It asks:

- **"Set up a public HTTPS address now?"**: type `yes`.
- **"Your API web address"**: for example `https://api.yourcompany.com` (if you leave out `https://`, the tool adds it)
- **Certificate and key paths**: press Enter if you copied them to `/tmp/` as above.

Before changing anything, the tool checks that:

- your certificate and key belong together, are for your address, and have not expired;
- your address points to this server;
- **your grey/orange cloud setting suits your certificate**: a Cloudflare Origin certificate needs the **orange** cloud. A certificate from a public provider works with either;
- port 443 on the server can be reached from the internet.

If any of these fails, nothing is changed and the message tells you exactly what to fix. Fix it (for example copy the right files), then run `sudo ./gigafrost setup https` again; it shows your previous answers as suggestions.

When the step is done, delete the copies in `/tmp` (the tool shows the exact `sudo rm` command): the key is now stored safely in `/etc/gigafrost/tls`.

---

## 6. Useful commands

| Command | What it does |
|---|---|
| `sudo ./gigafrost` | Guided mode (start here) |
| `sudo ./gigafrost progress` | Which steps are done |
| `sudo ./gigafrost verify all` | Re-check everything, change nothing |
| `sudo ./gigafrost setup <step>` | Redo one step (for example after fixing a problem) |
| `sudo ./gigafrost steps` | What every step does |
| `sudo ./gigafrost help` | All commands |

## 7. If something goes wrong

| You see | Do this |
|---|---|
| `Run with sudo` | Put `sudo` in front: `sudo ./gigafrost` |
| `No such file or directory` or `sudo: ./gigafrost: command not found` | You are not in the right folder. Type `cd ~/GigabrainFieldGuide` and try again |
| You typed a wrong answer to a question | Run that step again by name, e.g. `sudo ./gigafrost setup vpn`; it asks again with your old answer as the suggestion |
| `Connection timed out` when logging in after the VPN step | Switch the VPN on and log in with `ssh -i mykey.pem ubuntu@10.66.0.1` |
| `Only 1 NVIDIA GPU found` | Your server needs two L40S GPUs. Choose a bigger server type in your cloud console. |
| `There is no step called ...` | Check the spelling: `sudo ./gigafrost steps` lists the names |
| A step says **NOT done** | Read its FAIL lines, fix what they say, run `sudo ./gigafrost` again |
| You lost the connection during a step | Log in again and run `sudo ./gigafrost`. It continues safely. |
| Anything else | Every step writes a log in `/var/log/gigafrost/`. Send the newest one to your Gigabrain contact. |
