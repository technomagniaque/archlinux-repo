#!/usr/bin/env bash
#
# Build one package of pkgs/ without signing or publishing it.
#   build-one.sh NAME OUTPUT
# Runs as root in an archlinux:base-devel container (see fabriquer.yml). Leaves in
# OUTPUT the package and state.txt, the line that build-repo.sh records for it.
#
set -euo pipefail
export LC_ALL=C    # the order of files in the recipe hash must not depend on the machine

name=$1
out=$2
dir="$(pwd)/pkgs/${name}/"
build=/build/${name}
[ -f "${dir}PKGBUILD" ] || { echo "::error::pkgs/${name}/PKGBUILD not found"; exit 1; }

# makepkg refuses root; it may install makedepends with sudo
useradd -m builder
echo 'builder ALL=(ALL) NOPASSWD: /usr/bin/pacman' > /etc/sudoers.d/builder
chmod 0440 /etc/sudoers.d/builder
sed -i 's/^\(OPTIONS=.*[( ]\)debug\b/\1!debug/' /etc/makepkg.conf

# read before the build: a commit pushed meanwhile only causes one more build
read -r url branch < <(bash -c 'source "$1/PKGBUILD"; echo "${url} ${_branch}"' _ "${dir}")
sha=$(git ls-remote "${url}.git" "refs/heads/${branch}" | cut -f1)
[ -n "${sha}" ] || { echo "::error::${name}: branch ${branch} not found in ${url}"; exit 1; }
recipe=$(cat "${dir}"* | sha256sum | cut -c1-16)

mkdir -p "${out}" /build
cp -r "${dir}" "${build}"
chown -R builder: /build
cd "${build}"
runuser -u builder -- env HOME=/home/builder makepkg --syncdeps --noconfirm --nosign
mv "${build}"/*.pkg.tar.zst "${out}/"
echo "${name} ${sha} ${recipe}" > "${out}/state.txt"
