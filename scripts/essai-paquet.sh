#!/usr/bin/env bash
#
# Check the packages of a directory: namcap, install and removal.
# Runs as root in a new archlinux:base container.   essai-paquet.sh DIRECTORY
#
set -euo pipefail
cd "$1"
pacman -Syu --noconfirm --needed namcap >/dev/null
for pkg in *.pkg.tar.zst; do
    echo "== ${pkg}"
    pacman -Qip "${pkg}"
    namcap "${pkg}" | tee "${pkg}.namcap.txt" | head -100
    bsdtar -tvf "${pkg}" > "${pkg}.fichiers.txt"
    name=$(pacman -Qqp "${pkg}" | cut -d' ' -f1)
    pacman -U --noconfirm "${pkg}"
    pacman -Qkk "${name}"
    pacman -R --noconfirm "${name}"
done
sha256sum *.pkg.tar.zst | tee sha256.txt
