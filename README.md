# Automated GKI Kernel Builder

Automated CI/CD pipeline for building Android GKI 2.0 (5.10) kernels on GitHub Actions, with parallel variant builds, official Manager APK fetching and verification, AnyKernel3 packaging, Telegram notifications, and GitHub Release publishing.

## Features

* **Parallel Matrix Builds:** On a `Release` run, all variants in `RELEASE_VARIANTS` and their matching official Manager APKs run concurrently across GitHub Actions jobs, then publish together in a single GitHub Release.
* **Variant Support:** `Vanilla`, `KSU`, `KSUN`, `BAKASU`, `SUKISU`, and `FINASU` (with optional `_SUSFS` suffix for rooted variants).
* **Official Manager APKs:** Downloads and verifies the latest official signed `arm64-v8a` / universal release APK for each root manager so the kernel signature check matches out of the box.
* **NTSync & NoMount:** Enables `CONFIG_NTSYNC` and integrates NoMount automatically.
* **Auto-Versioning & Telegram:** Bumps minor release tags (`v1.x`) for `Release` builds, uses `CI-YYYYMMDD` for `CI` builds, and sends build status/artifacts to Telegram.

## Configuration

Edit `config.sh` to set:

* **Project:** `KERNEL_NAME`, `KERNEL_SOURCE`, `KERNEL_BRANCH`, `KBUILD_USER`, `KBUILD_HOST`, `TIMEZONE`
* **Toolchain & Packaging:** `CLANG_URL`, `ANYKERNEL_REPO`, `ANYKERNEL_BRANCH`
* **Release:** `RELEASE_REPO`, `RELEASE_VARIANTS`
* **Roots:** `ROOT_<FLAVOR>_REPO`, `_BRANCH`, and optional 40-char `_COMMIT` pin

## Secrets

Configure in **Settings > Secrets and variables > Actions**:

* `TG_BOT_TOKEN`: Telegram Bot Token
* `TG_CHAT_ID`: Target Telegram chat or channel ID
* `GH_TOKEN`: GitHub Personal Access Token (`repo` scope) for publishing to `RELEASE_REPO`

## Usage

1. Open **Actions > Build GKI Kernel > Run workflow**.
2. Choose **Kernel Variant** (used for `CI`; `Release` builds all entries in `RELEASE_VARIANTS` in parallel) and **Build Type** (`CI` or `Release`).
3. Click **Run workflow**.

### Local Build

```bash
chmod +x build.sh
./build.sh KSUN_SUSFS CI
```
