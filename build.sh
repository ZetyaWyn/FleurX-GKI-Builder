#!/bin/bash

set -eo pipefail

die() {
    echo "Error: $*" >&2
    exit 1
}

[ -f "config.sh" ] || die "config.sh not found!"
source config.sh

ROOT="none"
SUSFS=0
KERNEL_DEFCONFIG="gki_defconfig"
SUSFS_BRANCH="gki-android12-5.10"

parse_variant() {
    local v="$1" base="$1"
    SUSFS=0
    if [[ "$v" == *_SUSFS ]]; then
        SUSFS=1
        base="${v%_SUSFS}"
    fi
    case "$base" in
        Vanilla)
            [ "$SUSFS" -eq 0 ] || die "Variant '$v' is invalid: Vanilla has no root to attach SUSFS to."
            ROOT="none" ;;
        KSU|KSUN|BAKASU|SUKISU|FINASU)
            ROOT="$base" ;;
        *)
            die "Unknown variant '$v'. Use Vanilla, KSU, KSUN, BAKASU, SUKISU or FINASU, optionally with a _SUSFS suffix." ;;
    esac
}

load_root_settings() {
    local key="$ROOT" repo_var branch_var commit_var
    [ "$ROOT" == "none" ] && return 0
    if [ "$ROOT" == "KSUN" ] && [ "$SUSFS" -eq 1 ]; then
        key="KSUN_SUSFS"
    fi
    repo_var="ROOT_${key}_REPO"
    branch_var="ROOT_${key}_BRANCH"
    commit_var="ROOT_${key}_COMMIT"
    ROOT_REPO="${!repo_var:-}"
    ROOT_BRANCH="${!branch_var:-}"
    ROOT_COMMIT="${!commit_var:-}"
    [ -n "$ROOT_REPO" ] && [ -n "$ROOT_BRANCH" ] || die "Missing $repo_var / $branch_var in config.sh"
    case "$ROOT" in
        KSU)    ROOT_DIR="KernelSU";      ROOT_LABEL="KernelSU" ;;
        KSUN)   ROOT_DIR="KernelSU-Next"; ROOT_LABEL="KernelSU-Next" ;;
        BAKASU) ROOT_DIR="BakaSU";        ROOT_LABEL="BakaSU" ;;
        SUKISU) ROOT_DIR="SukiSU-Nova";   ROOT_LABEL="SukiSU-Nova" ;;
        FINASU) ROOT_DIR="FinaSU";        ROOT_LABEL="FinaSU" ;;
    esac
}

tg_send_msg() {
    if [ -n "${TG_BOT_TOKEN:-}" ] && [ -n "${TG_CHAT_ID:-}" ]; then
        curl -s -X POST "https://api.telegram.org/bot${TG_BOT_TOKEN}/sendMessage" \
            -F chat_id="${TG_CHAT_ID}" \
            -F parse_mode="HTML" \
            -F text="$1" >/dev/null || true
    fi
}

tg_send_doc() {
    if [ -n "${TG_BOT_TOKEN:-}" ] && [ -n "${TG_CHAT_ID:-}" ]; then
        curl -s -X POST "https://api.telegram.org/bot${TG_BOT_TOKEN}/sendDocument" \
            -F chat_id="${TG_CHAT_ID}" \
            -F document="@$1" \
            -F caption="$2" \
            -F parse_mode="HTML" >/dev/null || true
    fi
}

fail_build() {
    local what="$1"
    echo "-> Build Failed: $what"
    tg_send_msg "❌ <b>Build Failed!</b>
<b>Variant:</b> <code>${VARIANT:-?}</code>
<b>Step:</b> <code>${what}</code>"
    exit 1
}

resolve_release_tag() {
    local release_type="$1"
    if [ "$release_type" == "Release" ]; then
        command -v gh &>/dev/null || die "Release build needs the gh CLI."
        [ -n "${GH_TOKEN:-}" ] || die "Release build needs the GH_TOKEN secret (upload to $RELEASE_REPO)."
        local latest_tag major minor
        latest_tag=$(gh api repos/"$RELEASE_REPO"/releases/latest --jq '.tag_name' 2>/dev/null || true)
        if [ -z "$latest_tag" ]; then
            RELEASE="v1.0"
        else
            major=$(echo "$latest_tag" | grep -oP 'v\K\d+' || echo "1")
            minor=$(echo "$latest_tag" | grep -oP '\.\K\d+' || echo "0")
            RELEASE="v${major}.$((minor + 1))"
        fi
    else
        RELEASE="CI-$(date +"%Y%m%d")"
    fi
}

resolve_release_plan() {
    local input_variant="${1:-$DEFAULT_VARIANT}"
    local release_type="${2:-$DEFAULT_RELEASE_TYPE}"
    local variants=() managers=() v

    if [ "$release_type" == "Release" ]; then
        variants=("${RELEASE_VARIANTS[@]}")
    else
        variants=("$input_variant")
    fi

    for v in "${variants[@]}"; do
        parse_variant "$v"
        if [ "$ROOT" != "none" ]; then
            local seen=0 m
            for m in "${managers[@]}"; do
                [ "$m" == "$ROOT" ] && { seen=1; break; }
            done
            [ "$seen" -eq 0 ] && managers+=("$ROOT")
        fi
    done

    resolve_release_tag "$release_type"

    local variants_json managers_json has_managers="false"
    variants_json=$(printf '%s\n' "${variants[@]}" | python3 -c 'import json,sys; print(json.dumps([l.strip() for l in sys.stdin if l.strip()]))')
    if [ "${#managers[@]}" -gt 0 ]; then
        managers_json=$(printf '%s\n' "${managers[@]}" | python3 -c 'import json,sys; print(json.dumps([l.strip() for l in sys.stdin if l.strip()]))')
        has_managers="true"
    else
        managers_json="[]"
    fi

    if [ -n "${GITHUB_OUTPUT:-}" ]; then
        {
            echo "release_tag=${RELEASE}"
            echo "variants=${variants_json}"
            echo "managers=${managers_json}"
            echo "has_managers=${has_managers}"
        } >> "$GITHUB_OUTPUT"
    fi

    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
        {
            echo "### Build Plan"
            echo ""
            echo "- **Release Tag:** \`${RELEASE}\`"
            echo "- **Build Type:** \`${release_type}\`"
            echo "- **Variants:** \`${variants[*]}\`"
            echo "- **Manager APKs:** \`${managers[*]:-None}\`"
        } >> "$GITHUB_STEP_SUMMARY"
    fi

    echo "Release Tag: $RELEASE"
    echo "Variants: ${variants[*]}"
    echo "Managers: ${managers[*]:-None}"
}

setup_root() {
    local dir="$ROOT_DIR" actual drivers_dir="drivers" n p

    for p in drivers/staging/kernelsu drivers/kernelsu; do
        if [ -e "$p" ] || [ -L "$p" ]; then
            echo "Removing existing $p"
            local parent
            parent=$(dirname "$p")
            [ -f "$parent/Kconfig" ]  && sed -i '/kernelsu/d' "$parent/Kconfig"
            [ -f "$parent/Makefile" ] && sed -i '/kernelsu/d' "$parent/Makefile"
            rm -rf "$p"
        fi
    done
    rm -rf KernelSU KernelSU-Next BakaSU SukiSU-Ultra SukiSU-Nova FinaSU

    echo "-> Cloning ${ROOT_LABEL} (${ROOT_REPO}, ${ROOT_COMMIT:-$ROOT_BRANCH})..."
    git clone --quiet --filter=blob:none --no-checkout "$ROOT_REPO" "$dir"
    if [ -n "$ROOT_COMMIT" ]; then
        [[ "$ROOT_COMMIT" =~ ^[0-9a-f]{40}$ ]] || die "Root commit for ${ROOT_LABEL} must be a full 40-character SHA."
        git -C "$dir" checkout --quiet --detach "$ROOT_COMMIT" 2>/dev/null || {
            git -C "$dir" fetch --quiet origin "$ROOT_COMMIT"
            git -C "$dir" checkout --quiet --detach "$ROOT_COMMIT"
        }
    else
        git -C "$dir" checkout --quiet -B "$ROOT_BRANCH" "origin/$ROOT_BRANCH"
    fi
    actual=$(git -C "$dir" rev-parse HEAD)
    if [ -n "$ROOT_COMMIT" ] && [ "$actual" != "$ROOT_COMMIT" ]; then
        die "Root commit mismatch: expected $ROOT_COMMIT, got $actual"
    fi
    ROOT_COMMIT_USED="$actual"

    [ -f "$dir/kernel/Kconfig" ] && [ -f "$dir/kernel/Makefile" ] \
        || die "${ROOT_LABEL} checkout has no kernel/Kconfig or kernel/Makefile; wrong repo or branch?"

    if [ -n "$ROOT_COMMIT" ] && [ -f "$dir/kernel/Kbuild" ] && grep -q 'BASE_BRANCH' "$dir/kernel/Kbuild"; then
        local count tag
        count=$(git -C "$dir" rev-list --count HEAD)
        tag=$(git -C "$dir" describe --tags --abbrev=0 2>/dev/null || echo unknown)
        {
            echo ''
            echo "KSU_VERSION := $((30000 + count))"
            echo "KSU_VERSION_TAG := \"$tag\""
        } >> "$dir/kernel/Kbuild"
    fi

    if [ "$SUSFS" -eq 1 ] && [ "$ROOT" == "KSU" ]; then
        local ksu_patch="$SUSFS_DIR/kernel_patches/KernelSU/10_enable_susfs_for_ksu.patch"
        [ -f "$ksu_patch" ] || die "SUSFS repo has no $ksu_patch (needed for ${ROOT_LABEL})"
        echo "-> Applying SUSFS glue patch to ${ROOT_LABEL}..."
        (cd "$dir" && patch -p1 --no-backup-if-mismatch < "$ksu_patch") \
            || die "SUSFS glue patch does not apply to ${ROOT_LABEL} at ${actual:0:12}"
    fi

    ln -sfn "../$dir/kernel" "$drivers_dir/kernelsu"
    grep -q 'kernelsu/' "$drivers_dir/Makefile" \
        || printf '\nobj-$(CONFIG_KSU) += kernelsu/\n' >> "$drivers_dir/Makefile"
    if ! grep -q 'drivers/kernelsu/Kconfig' "$drivers_dir/Kconfig"; then
        n=$(grep -n '^endmenu' "$drivers_dir/Kconfig" | tail -1 | cut -d: -f1)
        [ -n "$n" ] || die "No endmenu found in $drivers_dir/Kconfig"
        sed -i "${n}i source \"drivers/kernelsu/Kconfig\"" "$drivers_dir/Kconfig"
    fi
}

root_configs() {
    local cfg="arch/arm64/configs/$KERNEL_DEFCONFIG" s
    {
        echo "CONFIG_KSU=y"
        case "$ROOT" in
            BAKASU)
                echo "CONFIG_KSU_MULTI_MANAGER_SUPPORT=n"
                echo "CONFIG_KSU_TOOLKIT_SUPPORT=y" ;;
            FINASU)
                echo "CONFIG_KSU_DYNAMIC_MANAGER=n" ;;
        esac
        if [ "$SUSFS" -eq 0 ] && { [ "$ROOT" == "BAKASU" ] || [ "$ROOT" == "SUKISU" ] || [ "$ROOT" == "FINASU" ]; }; then
            for s in KSU_SUSFS KSU_SUSFS_SUS_PATH KSU_SUSFS_SUS_MOUNT KSU_SUSFS_SUS_KSTAT \
                     KSU_SUSFS_SPOOF_UNAME KSU_SUSFS_ENABLE_LOG KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS \
                     KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG KSU_SUSFS_OPEN_REDIRECT KSU_SUSFS_SUS_MAP; do
                echo "CONFIG_${s}=n"
            done
        fi
    } >> "$cfg"
}

susfs_fetch() {
    SUSFS_DIR="$WORKDIR/susfs4ksu"
    [ -n "${SUSFS_FETCHED:-}" ] && return 0
    rm -rf "$SUSFS_DIR"
    git clone --depth=1 https://github.com/zylhdrXP/susfs4ksu.git -b "$SUSFS_BRANCH" "$SUSFS_DIR" &&
    SUSFS_FETCHED=1
}

susfs_kernel_patch() {
    local patches="$SUSFS_DIR/kernel_patches"
    local patch_file="50_add_susfs_in_${SUSFS_BRANCH}.patch"
    cp "$patches"/fs/* fs/ &&
    cp "$patches"/include/linux/* include/linux/ &&
    cp "$patches/$patch_file" . || return 1

    if ! patch -p1 --no-backup-if-mismatch < "$patch_file"; then
        find . -name '*.rej' -print
        return 1
    fi
    if [ -n "$(find . -name '*.rej' -print -quit)" ]; then
        find . -name '*.rej' -print
        return 1
    fi

    cat << EOF >> arch/arm64/configs/$KERNEL_DEFCONFIG
CONFIG_OVERLAY_FS_XINO_AUTO=y
CONFIG_KALLSYMS=y
CONFIG_TMPFS_POSIX_ACL=y
CONFIG_KSU_SUSFS=y
CONFIG_KSU_SUSFS_SUS_PATH=y
CONFIG_KSU_SUSFS_SUS_MOUNT=y
CONFIG_KSU_SUSFS_SUS_KSTAT=y
CONFIG_KSU_SUSFS_SPOOF_UNAME=y
CONFIG_KSU_SUSFS_ENABLE_LOG=y
CONFIG_KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS=y
CONFIG_KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG=y
CONFIG_KSU_SUSFS_OPEN_REDIRECT=y
CONFIG_KSU_SUSFS_SUS_MAP=y
EOF
}

verify_config() {
    local cfg="$OUTDIR/.config" missing=0 sym
    local want=()
    [ "$ENABLE_NTSYNC" == "true" ] && want+=("CONFIG_NTSYNC")
    [ "$ROOT" != "none" ] && want+=("CONFIG_KSU")
    [ "$SUSFS" -eq 1 ] && want+=("CONFIG_KSU_SUSFS")
    for sym in "${want[@]}"; do
        if ! grep -qE "^${sym}=[ym]$" "$cfg"; then
            echo "-> ${sym} is not enabled in the final .config"
            missing=1
        fi
    done
    return $missing
}

setup_toolchain_and_source() {
    WORKDIR="$(pwd)"
    OUTDIR="$WORKDIR/out"
    KSRC="$WORKDIR/ksrc"
    DISTDIR="$WORKDIR/dist"
    mkdir -p "$DISTDIR"

    sudo timedatectl set-timezone "$TIMEZONE" 2>/dev/null || export TZ="$TIMEZONE"

    echo "-> Downloading and setting up Clang..."
    CLANG_DIR="$WORKDIR/clang"
    if [ ! -d "$CLANG_DIR" ]; then
        wget -qO clang_archive "$CLANG_URL"
        mkdir -p "$CLANG_DIR"
        if [[ "$CLANG_URL" == *".tar.zst" ]]; then
            tar -I zstd -xf clang_archive -C "$CLANG_DIR"
        elif [[ "$CLANG_URL" == *".tgz" ]] || [[ "$CLANG_URL" == *".tar.gz" ]]; then
            tar -xf clang_archive -C "$CLANG_DIR"
        fi
        rm -f clang_archive
    fi
    export PATH="${CLANG_DIR}/bin:$PATH"
    COMPILER_STRING=$(clang --version | head -n 1 | sed 's/(https..*//' | sed 's/ version//')

    echo "-> Cloning Kernel Source..."
    if [ ! -d "$KSRC" ]; then
        git clone --depth=1 -b "$KERNEL_BRANCH" "$KERNEL_SOURCE" "$KSRC"
    fi

    cd "$KSRC"
    LINUX_VERSION=$(make kernelversion)
}

build_one_variant() {
    VARIANT="$1"
    RELEASE_TYPE="$2"
    RELEASE="$3"

    echo "-> Building Variant: $VARIANT"
    parse_variant "$VARIANT"
    ROOT_COMMIT_USED=""
    load_root_settings
    cd "$KSRC"

    git checkout . -f
    git clean -ffd

    rm -rf "$OUTDIR"
    mkdir -p "$OUTDIR"

    echo "-> Setting up NoMount..."
    curl -fsSL https://raw.githubusercontent.com/maxsteeel/nomount/refs/heads/dev/kernel/setup.sh | bash - \
        || fail_build "NoMount setup"
    NOMOUNT_COMMIT=$(git -C NoMount rev-parse --short=7 HEAD 2>/dev/null || echo "")

    if [ "$SUSFS" -eq 1 ]; then
        echo "-> Setting up SUSFS..."
        susfs_fetch || fail_build "SUSFS download"
        susfs_kernel_patch || fail_build "SUSFS kernel patch"
        SUSFS_COMMIT=$(git -C "$SUSFS_DIR" rev-parse --short=7 HEAD 2>/dev/null || echo "")
        SUSFS_VERSION=$(grep -E '^#define SUSFS_VERSION' ./include/linux/susfs.h | cut -d' ' -f3 | sed 's/"//g')
    else
        SUSFS_COMMIT=""
        SUSFS_VERSION="None"
    fi

    ROOT_ROW=""
    SUSFS_COL=""
    SUSFS_CELL=""
    if [ "$ROOT" != "none" ]; then
        echo "-> Setting up ${ROOT_LABEL}..."
        setup_root
        root_configs
        ROOT_INFO="${ROOT_LABEL} @ ${ROOT_COMMIT_USED:0:9}"
        ROOT_VERSION=$((30000 + $(git -C "$ROOT_DIR" rev-list --count HEAD)))
        ROOT_ROW_LABEL="$ROOT_LABEL"
        [ "$ROOT" == "KSUN" ] && [ "$SUSFS" -eq 1 ] && ROOT_ROW_LABEL="KernelSU-Next (SUSFS fork)"
        ROOT_COMMIT_URL="${ROOT_REPO%.git}/commit/${ROOT_COMMIT_USED}"
        ROOT_ROW="| ${ROOT_ROW_LABEL} | ${ROOT_VERSION} | [\`${ROOT_COMMIT_USED:0:7}\`](${ROOT_COMMIT_URL}) |"
        if [ "$SUSFS" -eq 1 ]; then
            SUSFS_COL="${ROOT_ROW_LABEL}"
            SUSFS_CELL="${SUSFS_VERSION} ( [\`${SUSFS_COMMIT}\`](https://gitlab.com/simonpunk/susfs4ksu/-/commit/${SUSFS_COMMIT}) )"
        fi
    else
        ROOT_INFO="None"
    fi

    echo "CONFIG_NOMOUNT=y" >> arch/arm64/configs/$KERNEL_DEFCONFIG

    if [ "$ENABLE_NTSYNC" == "true" ]; then
        [ -f drivers/misc/ntsync.c ] && grep -q '^config NTSYNC' drivers/misc/Kconfig \
            || fail_build "NTSync driver missing from kernel source"
        ./scripts/config --file arch/arm64/configs/$KERNEL_DEFCONFIG --enable NTSYNC
        NTSYNC_STATE="Enabled"
    else
        NTSYNC_STATE="Disabled"
    fi

    ./scripts/config --file arch/arm64/configs/$KERNEL_DEFCONFIG --set-str CONFIG_LOCALVERSION "-$KERNEL_NAME/$RELEASE"
    ./scripts/config --file arch/arm64/configs/$KERNEL_DEFCONFIG --disable CONFIG_LOCALVERSION_AUTO
    sed -i 's/echo "+"/# echo "+"/g' scripts/setlocalversion

    export KBUILD_BUILD_USER="$KBUILD_USER"
    export KBUILD_BUILD_HOST="$KBUILD_HOST"
    KBUILD_BUILD_TIMESTAMP=$(date)
    export KBUILD_BUILD_TIMESTAMP
    export KCFLAGS="-w"

    MAKE_ARGS=(
        O="$OUTDIR"
        ARCH=arm64
        LLVM=1
        LLVM_IAS=1
        CROSS_COMPILE=aarch64-linux-gnu-
        CROSS_COMPILE_COMPAT=arm-linux-gnueabi-
        CC=clang
    )

    echo "-> Building Kernel..."
    tg_send_msg "🚀 <b>Build Started</b>
<b>Kernel:</b> <code>${LINUX_VERSION}</code>
<b>Branch:</b> <code>${KERNEL_BRANCH}</code>
<b>Variant:</b> <code>${VARIANT}</code>
<b>Root:</b> <code>${ROOT_INFO}</code>
<b>NoMount:</b> <code>Enabled</code>
<b>NTSync:</b> <code>${NTSYNC_STATE}</code>
<b>Build Type:</b> <code>${RELEASE_TYPE}</code>"

    make "${MAKE_ARGS[@]}" $KERNEL_DEFCONFIG || fail_build "make defconfig"
    verify_config || fail_build "config check (option missing after defconfig)"
    make -j"$(nproc --all)" "${MAKE_ARGS[@]}" || fail_build "make"

    KERNEL_IMAGE="$OUTDIR/arch/arm64/boot/Image"
    [ -f "$KERNEL_IMAGE" ] || fail_build "no Image produced"

    tg_send_msg "✅ <b>Build Successful!</b>
<b>Variant:</b> <code>${VARIANT}</code>
<b>NoMount:</b> <code>Enabled</code>
<b>NTSync:</b> <code>${NTSYNC_STATE}</code>"

    cd "$WORKDIR"
    if [ ! -d "AnyKernel3" ]; then
        git clone --depth=1 -b "$ANYKERNEL_BRANCH" "$ANYKERNEL_REPO" AnyKernel3
    fi

    AK3_ZIP_NAME="${KERNEL_NAME}-${RELEASE}-${LINUX_VERSION}-${VARIANT}.zip"
    sed -i "s/kernel.string=.*/kernel.string=${KERNEL_NAME} ${RELEASE} ${LINUX_VERSION} ${VARIANT}/g" AnyKernel3/anykernel.sh
    sed -i "s/supported_kver=.*/supported_kver='5.10'/g" AnyKernel3/anykernel.sh

    rm -f AnyKernel3/Image AnyKernel3/Image.gz AnyKernel3/Image-dtb AnyKernel3/dtb AnyKernel3/*.zip
    cp "$KERNEL_IMAGE" AnyKernel3/

    (cd AnyKernel3 && zip -r9 "${DISTDIR}/${AK3_ZIP_NAME}" * -x .git README.md '*placeholder')

    cat << EOF > "${DISTDIR}/meta-variant-${VARIANT}.env"
META_VARIANT=$(printf '%q' "$VARIANT")
META_LINUX_VERSION=$(printf '%q' "$LINUX_VERSION")
META_COMPILER_STRING=$(printf '%q' "$COMPILER_STRING")
META_NOMOUNT_COMMIT=$(printf '%q' "$NOMOUNT_COMMIT")
META_SUSFS_VERSION=$(printf '%q' "$SUSFS_VERSION")
META_SUSFS_COMMIT=$(printf '%q' "$SUSFS_COMMIT")
META_NTSYNC_STATE=$(printf '%q' "$NTSYNC_STATE")
META_ROOT_ROW=$(printf '%q' "$ROOT_ROW")
META_SUSFS_COL=$(printf '%q' "$SUSFS_COL")
META_SUSFS_CELL=$(printf '%q' "$SUSFS_CELL")
META_ZIP_NAME=$(printf '%q' "$AK3_ZIP_NAME")
EOF

    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
        {
            echo "### ${VARIANT} (AnyKernel3)"
            echo ""
            echo "| Field | Value |"
            echo "|---|---|"
            echo "| Kernel | \`${LINUX_VERSION}\` |"
            echo "| Root | \`${ROOT_INFO}\` |"
            echo "| SUSFS | \`${SUSFS_VERSION}\` |"
            echo "| NoMount | \`${NOMOUNT_COMMIT:-Enabled}\` |"
            echo "| NTSync | \`${NTSYNC_STATE}\` |"
            echo "| Artifact | \`${AK3_ZIP_NAME}\` |"
        } >> "$GITHUB_STEP_SUMMARY"
    fi

    if [ "$RELEASE_TYPE" != "Release" ]; then
        MSG=$(cat << EOF
🧪 <b>New CI Build!</b>

<b>Version:</b> <code>${LINUX_VERSION}</code>
<b>Branch:</b> <code>${KERNEL_BRANCH}</code>
<b>Variant:</b> <code>${VARIANT}</code>
<b>Root:</b> <code>${ROOT_INFO}</code>
<b>NoMount:</b> <code>Enabled</code>
<b>NTSync:</b> <code>${NTSYNC_STATE}</code>
<b>SuSFS:</b> <code>${SUSFS_VERSION}</code>
<b>Compiler:</b> <code>${COMPILER_STRING}</code>
EOF
)
        tg_send_doc "${DISTDIR}/${AK3_ZIP_NAME}" "$MSG"
    fi
}

fetch_manager_apk() {
    local root_key="$1"
    ROOT="$root_key"
    SUSFS=0
    load_root_settings

    WORKDIR="$(pwd)"
    DISTDIR="$WORKDIR/dist"
    mkdir -p "$DISTDIR"

    local repo_slug="${ROOT_REPO#https://github.com/}"
    repo_slug="${repo_slug%.git}"
    repo_slug="${repo_slug%/}"

    local api_url="https://api.github.com/repos/${repo_slug}/releases?per_page=20"
    local auth_header=()
    local token="${GITHUB_TOKEN:-${GH_TOKEN:-}}"
    [ -n "$token" ] && auth_header=(-H "Authorization: Bearer ${token}")

    echo "-> Fetching latest official Manager APK for ${ROOT_LABEL} (${repo_slug})..."
    local tmp_json
    tmp_json=$(mktemp)
    curl -fsSL "${auth_header[@]}" -H "Accept: application/vnd.github+json" -o "$tmp_json" "$api_url" \
        || { rm -f "$tmp_json"; die "Failed to query GitHub releases for ${repo_slug}"; }

    local parsed
    parsed=$(python3 - "$tmp_json" << 'PY'
import json, sys

with open(sys.argv[1], "r", encoding="utf-8") as f:
    releases = json.load(f)
exclude = ("wear", "debug", "spoof", "unsigned", "x86", "armeabi", "armv7", "riscv")

for rel in releases:
    if rel.get("draft"):
        continue
    apks = [a for a in rel.get("assets", []) if a.get("name", "").lower().endswith(".apk")]
    if not apks:
        continue
    filtered = [a for a in apks if not any(bad in a["name"].lower() for bad in exclude)]
    candidates = filtered or apks

    def rank(asset):
        n = asset["name"].lower()
        if "arm64-v8a" in n or "arm64" in n or "aarch64" in n:
            return 0
        if "universal" in n:
            return 1
        return 2

    best = sorted(candidates, key=rank)[0]
    print(rel.get("tag_name", ""))
    print(best["name"])
    print(best["browser_download_url"])
    sys.exit(0)

sys.exit(1)
PY
) || { rm -f "$tmp_json"; die "No release APK found for ${ROOT_LABEL} (${repo_slug})"; }
    rm -f "$tmp_json"

    local apk_tag apk_name apk_url out_apk
    apk_tag=$(echo "$parsed" | sed -n '1p')
    apk_name=$(echo "$parsed" | sed -n '2p')
    apk_url=$(echo "$parsed" | sed -n '3p')
    out_apk="${DISTDIR}/${apk_name}"

    curl -fsSL -L -o "$out_apk" "$apk_url" || die "Failed to download ${apk_name}"
    [ -s "$out_apk" ] || die "Downloaded APK is empty: ${apk_name}"
    python3 -c 'import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as z:
    bad = z.testzip()
    assert bad is None, f"corrupt entry: {bad}"
    z.getinfo("AndroidManifest.xml")' "$out_apk" || die "Invalid APK or missing AndroidManifest.xml: ${apk_name}"

    local sig_status="zip-verified"
    local apksigner_bin=""
    if command -v apksigner &>/dev/null; then
        apksigner_bin=$(command -v apksigner)
    elif [ -n "${ANDROID_HOME:-}" ]; then
        apksigner_bin=$(find "$ANDROID_HOME/build-tools" -name apksigner 2>/dev/null | sort -V | tail -n 1 || true)
    fi
    if [ -n "$apksigner_bin" ] && [ -x "$apksigner_bin" ]; then
        "$apksigner_bin" verify "$out_apk" >/dev/null || die "APK signature verification failed: ${apk_name}"
        sig_status="apksigner-verified"
    fi

    local apk_sha256
    apk_sha256=$(sha256sum "$out_apk" | awk '{print $1}')

    cat << EOF > "${DISTDIR}/meta-manager-${ROOT}.env"
MANAGER_ROOT=$(printf '%q' "$ROOT")
MANAGER_LABEL=$(printf '%q' "$ROOT_LABEL")
MANAGER_TAG=$(printf '%q' "$apk_tag")
MANAGER_APK=$(printf '%q' "$apk_name")
MANAGER_URL=$(printf '%q' "$apk_url")
MANAGER_SHA256=$(printf '%q' "$apk_sha256")
MANAGER_SIG=$(printf '%q' "$sig_status")
EOF

    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
        {
            echo "### Manager APK · ${ROOT_LABEL}"
            echo ""
            echo "| Field | Value |"
            echo "|---|---|"
            echo "| Release | \`${apk_tag}\` |"
            echo "| APK | \`${apk_name}\` |"
            echo "| Verification | \`${sig_status}\` |"
            echo "| SHA256 | \`${apk_sha256}\` |"
        } >> "$GITHUB_STEP_SUMMARY"
    fi

    echo "-> Verified ${apk_name} (${apk_tag}, ${sig_status})"
}

publish_release() {
    local release_tag="$1"
    local dist_dir="$2"

    command -v gh &>/dev/null || die "Release publish needs the gh CLI."
    [ -n "${GH_TOKEN:-}" ] || die "Release publish needs the GH_TOKEN secret (upload to $RELEASE_REPO)."

    local variants=() zip_files=() apk_files=()
    local root_rows=() manager_rows=() susfs_cols=() susfs_cells=()
    local linux_version="" compiler_string="" nomount_commit="" susfs_version_seen="" ntsync_state=""
    local f v

    for v in "${RELEASE_VARIANTS[@]}"; do
        f="${dist_dir}/meta-variant-${v}.env"
        [ -f "$f" ] || continue
        source "$f"
        variants+=("$META_VARIANT")
        zip_files+=("${dist_dir}/${META_ZIP_NAME}")
        [ -z "$linux_version" ] && linux_version="$META_LINUX_VERSION"
        [ -z "$compiler_string" ] && compiler_string="$META_COMPILER_STRING"
        [ -z "$nomount_commit" ] && nomount_commit="$META_NOMOUNT_COMMIT"
        [ -z "$ntsync_state" ] && ntsync_state="$META_NTSYNC_STATE"
        [ "$META_SUSFS_VERSION" != "None" ] && [ -n "$META_SUSFS_VERSION" ] && susfs_version_seen="$META_SUSFS_VERSION"
        [ -n "$META_ROOT_ROW" ] && root_rows+=("$META_ROOT_ROW")
        if [ -n "$META_SUSFS_COL" ]; then
            susfs_cols+=("$META_SUSFS_COL")
            susfs_cells+=("$META_SUSFS_CELL")
        fi
    done

    for f in "${dist_dir}"/meta-manager-*.env; do
        [ -f "$f" ] || continue
        source "$f"
        apk_files+=("${dist_dir}/${MANAGER_APK}")
        manager_rows+=("| ${MANAGER_LABEL} | \`${MANAGER_TAG}\` | \`${MANAGER_APK}\` | \`${MANAGER_SHA256:0:12}\` |")
    done

    [ "${#zip_files[@]}" -gt 0 ] || die "No kernel zip artifacts found in ${dist_dir}"

    local notes_file="${dist_dir}/RELEASE_NOTES.md" i
    {
        echo "# ${KERNEL_NAME} for GKI2 Devices"
        echo
        echo "**Kernel:** \`${linux_version}\` (${KERNEL_BRANCH}) · **Compiler:** \`${compiler_string}\`"
        echo
        echo "> [!WARNING]"
        echo "> Back up your boot image before flashing, and report what breaks."
        echo

        if [ "${#root_rows[@]}" -gt 0 ]; then
            echo "## Root"
            echo
            echo "| Root | Version | Commit |"
            echo "|------|---------|--------|"
            printf '%s\n' "${root_rows[@]}"
            echo
        fi

        if [ "${#manager_rows[@]}" -gt 0 ]; then
            echo "## Manager APKs"
            echo
            echo "| Manager | Release | APK | SHA256 |"
            echo "|---------|---------|-----|--------|"
            printf '%s\n' "${manager_rows[@]}"
            echo
        fi

        echo "## Features"
        echo
        [ -n "$susfs_version_seen" ] && echo "- SUSFS ${susfs_version_seen}"
        if [ -n "$nomount_commit" ]; then
            echo "- NoMount [\`${nomount_commit}\`](https://github.com/maxsteeel/nomount/commit/${nomount_commit})"
        fi
        [ "$ENABLE_NTSYNC" == "true" ] && echo "- NTSync"
        for v in "${variants[@]}"; do
            [ "$v" == "Vanilla" ] && { echo "- Vanilla build (no root) included"; break; }
        done
        echo

        if [ "${#susfs_cols[@]}" -gt 0 ]; then
            echo "## SUSFS commits"
            echo
            local head="| SUSFS branch |" sep="|--------------|" row="| ${SUSFS_BRANCH} |"
            for ((i = 0; i < ${#susfs_cols[@]}; i++)); do
                head+=" ${susfs_cols[$i]} |"
                sep+="---|"
                row+=" ${susfs_cells[$i]} |"
            done
            echo "$head"
            echo "$sep"
            echo "$row"
            echo
        fi

        echo "Flash the AnyKernel3 zip and install the matching official Manager APK from the assets below."
    } > "$notes_file"

    local upload_assets=("${zip_files[@]}" "${apk_files[@]}")
    echo "-> Creating GitHub Release ${release_tag} with ${#upload_assets[@]} assets..."
    gh release create "${release_tag}" "${upload_assets[@]}" \
        --repo "$RELEASE_REPO" \
        --title "${KERNEL_NAME} ${release_tag}" \
        --notes-file "$notes_file"

    local release_url="https://github.com/${RELEASE_REPO}/releases/tag/${release_tag}"
    local release_msg
    release_msg=$(cat << EOF
📦 <b>New Kernel Release!</b>

<b>Kernel:</b> <code>${linux_version}</code>
<b>Branch:</b> <code>${KERNEL_BRANCH}</code>
<b>Variants:</b> <code>${variants[*]}</code>
<b>Manager APKs:</b> <code>${#apk_files[@]} included</code>
<b>NoMount:</b> <code>Enabled</code>
<b>NTSync:</b> <code>${ntsync_state}</code>
<b>Tag:</b> <code>${release_tag}</code>
<b>Compiler:</b> <code>${compiler_string}</code>

🔗 <a href="${release_url}">GitHub Release Page</a>
EOF
)
    tg_send_msg "$release_msg"
}

main() {
    case "${1:-}" in
        --resolve-release)
            shift
            resolve_release_plan "$@"
            return 0 ;;
        --build-variant)
            shift
            [ "$#" -ge 3 ] || die "Usage: $0 --build-variant <VARIANT> <CI|Release> <RELEASE_TAG>"
            setup_toolchain_and_source
            build_one_variant "$1" "$2" "$3"
            return 0 ;;
        --fetch-manager)
            shift
            [ "$#" -ge 1 ] || die "Usage: $0 --fetch-manager <ROOT>"
            fetch_manager_apk "$1"
            return 0 ;;
        --publish-release)
            shift
            [ "$#" -ge 2 ] || die "Usage: $0 --publish-release <RELEASE_TAG> <DIST_DIR>"
            publish_release "$1" "$2"
            return 0 ;;
    esac

    local input_variant="${1:-$DEFAULT_VARIANT}"
    local release_type="${2:-$DEFAULT_RELEASE_TYPE}"
    local variants=() managers=() v m

    if [ "$release_type" == "Release" ]; then
        variants=("${RELEASE_VARIANTS[@]}")
    else
        variants=("$input_variant")
    fi

    for v in "${variants[@]}"; do
        parse_variant "$v"
        if [ "$ROOT" != "none" ]; then
            local seen=0
            for m in "${managers[@]}"; do
                [ "$m" == "$ROOT" ] && { seen=1; break; }
            done
            [ "$seen" -eq 0 ] && managers+=("$ROOT")
        fi
    done

    resolve_release_tag "$release_type"
    setup_toolchain_and_source

    for v in "${variants[@]}"; do
        build_one_variant "$v" "$release_type" "$RELEASE"
    done

    for m in "${managers[@]}"; do
        fetch_manager_apk "$m"
    done

    if [ "$release_type" == "Release" ]; then
        publish_release "$RELEASE" "$DISTDIR"
    fi

    echo "-> All tasks completed successfully!"
}

if [ "${BASH_SOURCE[0]}" == "$0" ]; then
    main "$@"
fi
