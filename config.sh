#!/bin/bash

KERNEL_NAME="Kitsune-SpiritFox"
KERNEL_SOURCE="https://github.com/ZetyaWyn/android_kernel_common-5.10"
KERNEL_BRANCH="android12-5.10"
KBUILD_USER="zerotwo"
KBUILD_HOST="ZeroTwo"
TIMEZONE="Asia/Kolkata"

ANYKERNEL_REPO="https://github.com/zylhdrXP/AnyKernel3"
ANYKERNEL_BRANCH="gki"

CLANG_URL="https://github.com/Neutron-Toolchains/clang-build-catalogue/releases/download/06092026/neutron-clang-06092026.tar.zst"

RELEASE_REPO="zerotwo-alt/Kitsune-SpiritFox-Release"

DEFAULT_VARIANT="Vanilla"
DEFAULT_RELEASE_TYPE="CI"
RELEASE_VARIANTS=("Vanilla" "KSUN_SUSFS" "KSU_SUSFS" "BAKASU_SUSFS" "SUKISU_SUSFS" "FINASU_SUSFS")

ENABLE_NTSYNC="true"

ROOT_KSU_REPO="https://github.com/tiann/KernelSU"
ROOT_KSU_BRANCH="main"
ROOT_KSU_COMMIT="a142d89611cdc1accbb633da050fee30673f4a2b"

ROOT_KSUN_REPO="https://github.com/KernelSU-Next/KernelSU-Next"
ROOT_KSUN_BRANCH="dev"
ROOT_KSUN_COMMIT=""

ROOT_KSUN_SUSFS_REPO="https://github.com/pershoot/KernelSU-Next"
ROOT_KSUN_SUSFS_BRANCH="dev-susfs"
ROOT_KSUN_SUSFS_COMMIT=""

ROOT_BAKASU_REPO="https://github.com/Baka-SU/BakaSU"
ROOT_BAKASU_BRANCH="main"
ROOT_BAKASU_COMMIT=""

ROOT_SUKISU_REPO="https://github.com/SukiSU-Nova/SukiSU-Nova"
ROOT_SUKISU_BRANCH="builtin"
ROOT_SUKISU_COMMIT=""

ROOT_FINASU_REPO="https://github.com/LyraVoid/FinaSU"
ROOT_FINASU_BRANCH="master"
ROOT_FINASU_COMMIT="feaa74ea2a33257d9334d0321815d0335580aa40"
