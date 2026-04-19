# one-apps-builder

This repository provides a CI/CD setup for building [one-apps](https://github.com/OpenNebula/one-apps) images in an automated pipeline. The pipeline is designed to be flexible, supports user-defined inputs, and targets OpenNebula environments. Both **GitLab CI** and **GitHub Actions** are fully supported using the same runner VM and the same set of builder container images.

## Table of Contents

- [Overview](#overview)
- [Prerequisites](#prerequisites)
- [CI/CD Pipeline](#cicd-pipeline)
  - [User Inputs](#user-inputs)
  - [Modifying the one-apps Submodule](#modifying-the-one-apps-submodule)
- [GitLab CI](#gitlab-ci)
- [GitHub Actions](#github-actions)
  - [Secrets and Variables](#secrets-and-variables)
  - [Submodule Access](#submodule-access)
  - [Scheduled Runs](#scheduled-runs)
  - [Manual Image Deletion](#manual-image-deletion)
- [OpenNebula Runner Registration](#opennebula-runner-registration)
- [Repository Structure](#repository-structure)
- [Additional Notes](#additional-notes)
- [Security](#security)
- [Build Data and Artefact Storage](#build-data-and-artefact-storage)

## Overview

- **Automated Image Building:** Builds Linux and Windows VM images for the one-apps project using Packer/QEMU/KVM.
- **Dual CI Support:** Full feature parity between GitLab CI (`.gitlab-ci.yml`) and GitHub Actions (`.github/workflows/`).
- **User Inputs:** Both pipelines accept the same parameters to customise builds.
- **Submodule Support:** The `one-apps` project is included as a git submodule.
- **Containerfiles Included:** All required Dockerfiles are in the `containers/` directory. Build and push them to your container registry once before first use.
- **OpenNebula Integration:** Built images are deployed directly to an OpenNebula datastore via the runner VM.
- **Universal Runner:** The runner VM template (`runner/vm_template.tmpl`) and setup script (`runner/start_script.sh`) support both GitLab Runner and GitHub Actions Runner on the same OpenNebula VM.

## Prerequisites

- **Container Registry:** The pipeline requires a container registry for the builder images. GitLab uses its built-in registry; GitHub Actions uses GHCR (`ghcr.io`).
- **Required CI/CD secrets/variables:**
  - `ONE_XMLRPC`: URL of the OpenNebula XML-RPC API endpoint.
  - `ONE_AUTH`: OpenNebula credentials in `user:password` or `user:token` format. **Must be masked/hidden and restricted to protected branches (GitLab) or specific environments (GitHub).**

## CI/CD Pipeline

The pipeline consists of the following stages, implemented identically in both CI systems:

| Stage | Jobs | Description |
|---|---|---|
| **build-containers** | `build-containers` | Builds the four builder images and pushes them to the registry |
| **prepare-dependencies** | `build-context-linux/windows`, `download-virtio-drivers` | Compiles context packages; downloads VirtIO ISO for Windows |
| **build-images** | `build-linux-images`, `build-windows-images` | Builds VM images with Packer (requires KVM) |
| **deploy-images** | `deploy-images` | Uploads images to OpenNebula and creates VM templates |
| **cleanup** | `cleanup` | Removes per-run build artefacts from the runner |
| **delete-images** | `delete-images` | *(Manual)* Permanently deletes images and templates from OpenNebula |

### User Inputs

The `distro_name`, `distro_versions`, and `distro_editions` inputs are concatenated to form make targets defined in `one-apps/Makefile.config`.

| Input | Default | Description |
|---|---|---|
| `distro_name` | — | Distribution base name (e.g. `ubuntu`, `debian`, `windows`). **Must be `windows` for all Windows builds.** |
| `distro_versions` | `[""]` | JSON array of versions (e.g. `["12","13"]` for Debian) |
| `distro_editions` | `[""]` | JSON array of editions (e.g. `["Pro","Education"]` for Windows, `["","min"]` for Ubuntu). Use `[""]` when there is no edition. |
| `remove_artefacts` | `true` | Remove build artefacts from the runner after deployment |
| `image_datastore_id` | `100` | Target OpenNebula datastore ID |
| `image_name_prefix` | — | Prefix for image and template names in OpenNebula |
| `image_name_suffix` | ` <pipeline/run ID>` | Suffix for image and template names |
| `debug` | `false` | Enable verbose Packer and make output |

**Build target examples:**

| Goal | `distro_name` | `distro_versions` | `distro_editions` |
|---|---|---|---|
| `windows11Pro` + `windows11Education` | `windows` | `["11"]` | `["Pro","Education"]` |
| `debian12` + `debian13` | `debian` | `["12","13"]` | `[""]` |
| `ubuntu2204` + `ubuntu2204min` | `ubuntu` | `["2204"]` | `["","min"]` |

Refer to `one-apps/Makefile.config` for the full list of available build targets.

### Modifying the one-apps Submodule

The `one-apps` directory is a git submodule. By default it points to a downstream repository maintained by the Faculty of Informatics, Masaryk University, which may contain local customisations. You can modify the submodule or point it to any compatible upstream (e.g. the original [one-apps](https://github.com/OpenNebula/one-apps) or your own fork).

## GitLab CI

The pipeline is defined in `.gitlab-ci.yml`. Trigger it via the GitLab UI (*Run pipeline*) or a scheduled pipeline. All inputs listed above are available as pipeline inputs.

**Required CI/CD variables (Settings → CI/CD → Variables):**

| Variable | Type | Notes |
|---|---|---|
| `ONE_XMLRPC` | Variable | OpenNebula XML-RPC endpoint URL |
| `ONE_AUTH` | File | `user:password` — mask and restrict to protected branches |

## GitHub Actions

Three workflow files mirror the GitLab pipeline exactly:

| Workflow | Trigger | Description |
|---|---|---|
| `.github/workflows/build-containers.yml` | Manual | Builds and pushes the four builder images to GHCR |
| `.github/workflows/build-images.yml` | Manual + Schedule | Full build → deploy → cleanup pipeline |
| `.github/workflows/delete-images.yml` | Manual | Deletes images/templates from OpenNebula |

### Secrets and Variables

Configure these in *Settings → Secrets and variables → Actions*:

**Secrets (encrypted):**

| Secret | Description |
|---|---|
| `ONE_XMLRPC` | OpenNebula XML-RPC endpoint URL |
| `ONE_AUTH` | OpenNebula credentials (`user:password`) |
| `SUBMODULE_SSH_KEY` | SSH private key for submodule access (see [Submodule Access](#submodule-access)) |
| `SUBMODULE_SSH_KNOWN_HOSTS` | Known-hosts entry for the submodule server (optional — auto-scanned if absent) |

**Repository variables (plain text, for scheduled runs):**

| Variable | Description |
|---|---|
| `DISTRO_NAME` | Fallback distro name for scheduled runs |
| `DISTRO_VERSIONS` | Fallback versions JSON array for scheduled runs |
| `DISTRO_EDITIONS` | Fallback editions JSON array for scheduled runs |
| `IMAGE_DATASTORE_ID` | Fallback datastore ID (default `100`) |
| `IMAGE_NAME_PREFIX` | Fallback image name prefix |
| `REMOVE_ARTEFACTS` | Fallback remove-artefacts flag (`true`/`false`) |
| `DEBUG` | Fallback debug flag (`true`/`false`) |

### Submodule Access

If the `one-apps` submodule is on a private external server (e.g. `git@gitlab.fi.muni.cz:…`), the runner needs SSH credentials to check it out:

1. Generate an SSH deploy key for the submodule repository.
2. Add the **private key** as the `SUBMODULE_SSH_KEY` Actions secret.
3. Optionally add the server's known-hosts line as `SUBMODULE_SSH_KNOWN_HOSTS` (if omitted, the workflow runs `ssh-keyscan` automatically).

The workflow configures the SSH agent automatically when `SUBMODULE_SSH_KEY` is present.

### Scheduled Runs

The `build-images.yml` workflow includes a weekly schedule (Sunday 02:00 UTC — edit the `cron:` expression to suit). Scheduled runs cannot receive `workflow_dispatch` inputs, so they fall back to the repository variables listed above. Set at least `DISTRO_NAME`, `DISTRO_VERSIONS`, and `DISTRO_EDITIONS` as repository variables before enabling the schedule.

### Manual Image Deletion

The `delete-images.yml` workflow replaces the GitLab `when: manual` confirmation gate.

1. Create a GitHub Actions **environment** named `delete-images`.
2. Add **required reviewers** to that environment.
3. Trigger the workflow via *Actions → Delete Images → Run workflow*, supplying the `run_id` and `commit_sha` from the original build run.

The environment protection rule provides the same manual approval as GitLab's `manual_confirmation`.

## OpenNebula Runner Registration

> **Note:** The runner setup scripts are tested on **Debian 13**. The `vm_template.tmpl` defaults to a `Debian 13.0.0` base image. Other Debian-based systems may work but are not guaranteed.

The runner VM template and start script support both GitLab Runner and GitHub Actions Runner. Choose one CI system per VM instance.

**Instructions:**

1. **Encode the start script in base64:**

    ```sh
    base64 -w 0 runner/start_script.sh
    ```

2. **Register the template in OpenNebula:**
   - Create a VM template and paste the contents of `runner/vm_template.tmpl` into it.
   - Set `START_SCRIPT_BASE64` to the base64 output above.
   - Restrict the runner to protected branches (GitLab) or specific environments (GitHub) to prevent credential leakage.

3. **Instantiate the template** and fill in the inputs:

    | Input | Type | Description | Default |
    |---|---|---|---|
    | `CI_SYSTEM` | list | `gitlab` or `github` | `gitlab` |
    | `CI_SERVER_TOKEN` | password | GitLab runner token (GitLab only) | — |
    | `CI_SERVER_URL` | text | GitLab server URL (GitLab only) | `https://gitlab.example.com` |
    | `GITHUB_RUNNER_TOKEN` | password | GitHub runner registration token (GitHub only) | — |
    | `GITHUB_REPO_URL` | text | GitHub repository or org URL (GitHub only) | `https://github.com/org/repo` |
    | `CONCURRENT_JOBS` | number | Concurrent jobs (GitLab only; use multiple runner VMs for GitHub) | `1` |
    | `CONTAINER_ENGINE` | list | `podman` (recommended) or `docker` | `podman` |

    **Resource recommendations:**
    - At least **2 GB RAM** for the runner process itself.
    - An additional **4 GB RAM and 4 vCPU** for each parallel build job.
    - **Disk space:** 32 GB free per concurrent Windows build; less for Linux builds.

The VM reboots once after provisioning to apply udev rules and OS upgrades.

## Repository Structure

```
.github/workflows/      — GitHub Actions workflow files
containers/             — Dockerfiles for all builder and deployer images
one-apps/               — one-apps submodule (can point to any compatible repo)
runner/                 — OpenNebula VM template and setup script (universal)
deploy_image.py         — Deploys a built image to OpenNebula
delete_images.py        — Deletes images and templates from OpenNebula
image_names.py          — Image naming utilities (Windows/Linux variants)
one.py                  — OpenNebula API wrapper (pyone)
qemu.py                 — QEMU image utilities (qemu-img wrappers)
states.py               — OpenNebula state enums
utils.py                — File locking and disk utilities
template.tmpl           — Base VM template for deployed images
.gitlab-ci.yml          — GitLab CI pipeline definition
```

## Additional Notes

- Ensure your OpenNebula environment accepts and can run the generated images.
- The `template.tmpl` is optimised for **Windows Client** editions. For Windows Server, remove the `TOPOLOGY` attribute. For Linux images, set `LOCALTIME` and `HYPERV` to `no`.
- For advanced usage or troubleshooting, refer to the Makefiles in the `one-apps` submodule.

## Security

- **Unprivileged containers:** All containers except `image-deployer` run as an unprivileged user. The deployer requires root for block-device writes.
- **Unprivileged runner:** Both GitLab Runner (`gitlab-runner` user) and GitHub Actions Runner (`github-runner` user) run without root privileges. Rootless Podman (recommended) or rootless Docker is configured automatically.
- **KVM access:** `/dev/kvm` is world-readable (`MODE="0666"`) via udev rules, allowing rootless containers to use hardware virtualisation.
- **Block device access:** udev rules grant the CI user's group read/write access to `/dev/sd[b-z]*` and `/dev/sd[a-z][a-z]*` (all disks except `/dev/sda`, the OS disk).
- **Credential protection:** `ONE_AUTH` must always be masked/hidden. In GitLab, restrict it to protected branches. In GitHub, use environment protection rules on the `delete-images` environment and avoid exposing it in workflow logs.

## Build Data and Artefact Storage

- **No CI artefacts:** VM images are not stored as pipeline artefacts due to their size.
- **Cache:** Context package builds and VirtIO driver downloads are cached across runs (`actions/cache` for GitHub; GitLab runner cache for GitLab).
- **/mnt/data:** Shared between the host and containers with the same path (`-v /mnt/data:/mnt/data`). Stores all build artefacts organised by run/pipeline ID: `/mnt/data/<id>/export/`, `/mnt/data/<id>/build/`.
- **Packer cache:** `packer_cache/` and `packer_plugins/` under `/mnt/data/` persist across runs to avoid repeated ISO and plugin downloads.
- **Lock file:** `/mnt/data/one.lock` serialises concurrent OpenNebula API calls. The `deploy-images` job in GitHub Actions additionally sets `max-parallel: 1` to enforce this at the workflow level.
