# Golden config: pinned versions and the vulnerability check

Every component the tool installs has one exact, reviewed version, written in [`golden.lock`](../golden.lock). A server set up today and one set up next month get the same bits. Nothing is installed at "latest".

## What is pinned, and how

| Component | Pinned by | Where |
|---|---|---|
| Docker, containerd, buildx, compose | exact apt version, held | `PIN_DOCKER_CE`, `PIN_CONTAINERD`, `PIN_BUILDX`, `PIN_COMPOSE` |
| NVIDIA Container Toolkit | exact apt version, held | `PIN_NVIDIA_CTK` |
| NVIDIA driver | driver branch and build, held | `PIN_DRIVER_BRANCH`, `PIN_DRIVER` (see note) |
| vLLM engine, Qwen4 engine build | image digest | `IMG_VLLM`, `IMG_VLLM_QWEN4` |
| Gateway (Giga Frost), HTTPS proxy | image digest | `IMG_GATEWAY`, `IMG_PROXY` |
| Small test image | image digest | `IMG_HELPER` |
| Model weights | Hugging Face commit | `REV_27b`, `REV_qwen4`, `REV_small` |
| `hf` download tool and its 16 dependencies | exact version plus file hash | `tools/requirements-hf.txt` (pip `--require-hashes`) |
| Proxy image build | base image digests, Caddy modules by version | `gateway/proxy/Dockerfile` |

**Driver note.** The Ubuntu archive keeps only the newest build of each driver branch. If Ubuntu replaces the golden build with a security update, the driver step installs that newer build of the same branch and `gigafrost golden` shows it as `NEWER`. The branch never changes without a golden config update. Set `GF_GOLDEN_STRICT=1` to refuse instead.

**Ubuntu's own packages** (the OS, `curl`, `jq`, WireGuard, `ufw` and so on) are not pinned. They keep receiving Ubuntu security updates. Freezing them would leave known holes open, which is the opposite of the goal.

**Hand-set images.** `GF_VLLM_IMAGE`, `GF_GATEWAY_IMAGE` and `GF_PROXY_IMAGE` can still be set in the answers file, but only with a digest (`name:tag@sha256:...`). A server that uses one is reported as off the golden config.

## Checking a server

```bash
sudo ./gigafrost golden
```

This prints one line per component: `OK`, `NEWER` (driver security build, see above), `DRIFT` (the wrong version is installed: re-run the step that installs it) or `NOHOLD` (the right version, but apt could upgrade it). The self-test (`verify selftest`) includes the same check, and each step checks its own components.

## The vulnerability check

The **Golden config check** workflow (`.github/workflows/golden-check.yml`) runs on every change, every Monday at 06:00 SAST, and on demand (Actions, *Golden config check*, *Run workflow*). It fails if:

1. **Something is not pinned** (`tools/golden-lint`): an image used by tag, a `:latest`, a pip install without hashes, a golden apt package without a version, a model without a revision, an unpinned Dockerfile base image, or a GitHub action not pinned by commit. This stops floating versions creeping back into the scripts.
2. **An application has a published advisory** (`tools/golden-advisories.py`, GitHub Advisory Database): vLLM, Bifrost, Caddy, Docker, containerd, compose, buildx, the NVIDIA toolkit and `huggingface_hub`, by their golden versions.
3. **An image has a fixable HIGH or CRITICAL vulnerability** (Trivy): each of the five pinned images.
4. **A server has one** (Trivy): a stand-in server for Ubuntu 24.04 and 26.04, built with the same sources and golden versions as steps 0 to 5 (`tools/golden-host-install.sh`).
5. **The `hf` tool's Python packages have any known vulnerability.**

Unfixed vulnerabilities (no fixed version exists yet) are listed in the full report but do not fail the check. A weekly run that fails opens a GitHub issue.

**Exceptions** go in `security/trivyignore.yaml` (image and server findings) or `security/accepted-advisories.txt` (advisories). Each needs a reason and an expiry date, after which the check fails again. Use them only when a finding cannot be fixed yet or cannot be reached in this setup.

## Updating the golden config

Do this when the weekly check fails, or when new features need newer versions.

1. Run `tools/golden-refresh`. It writes `golden.lock.proposed` and `tools/requirements-hf.txt.proposed` from the newest upstream releases and prints the differences.
2. Gigabrain builds (the gateway and proxy images) are not changed automatically. To move them, rebuild and publish (`gateway/README.md`, `gateway/proxy/build.sh`), then put the new digest in the proposal.
3. Rename the proposal files over the real ones, set `GOLDEN_REVIEWED` to today, and run `tools/golden-lint` and `tools/golden-advisories.py`.
4. Open a pull request. The workflow scans everything. Merge only when it is green.
5. Test on a server before customers get it: `sudo ./gigafrost setup docker`, `setup models`, `setup engine`, `setup gateway`, `setup https`, then `verify all` and `gigafrost golden`. Changing an engine or gateway image restarts that container.

Servers already set up move to the new golden config when those steps are run again. Nothing changes on a server by itself.
