#!/bin/bash
# Run test executables with a disposable home and no inherited AI configuration.
set -euo pipefail
work="$(mktemp -d "${TMPDIR:-/tmp}/macstatushub.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/home" "$work/tmp"
env -i HOME="$work/home" CFFIXED_USER_HOME="$work/home" TMPDIR="$work/tmp/" \
    PATH="/usr/bin:/bin:/usr/sbin:/sbin" LANG=en_US.UTF-8 "$@"
