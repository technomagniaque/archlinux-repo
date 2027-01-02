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
ARCH_TARGET=${ARCH_TARGET:-x86_64}
dir="$(pwd)/pkgs/${name}/"
build=/build/${name}
[ -f "${dir}PKGBUILD" ] || { echo "::error::pkgs/${name}/PKGBUILD not found"; exit 1; }

# makepkg refuses root; it may install makedepends with sudo
if ! id builder >/dev/null 2>&1; then
    useradd -m builder
    echo 'builder ALL=(ALL) NOPASSWD: /usr/bin/pacman' > /etc/sudoers.d/builder
    chmod 0440 /etc/sudoers.d/builder
fi
sed -i 's/^\(OPTIONS=.*[( ]\)debug\b/\1!debug/' /etc/makepkg.conf
rm -f /etc/makepkg.conf.d/99-x86_64_v3.conf /etc/makepkg.conf.d/zz-x86_64_v3.conf
case "${ARCH_TARGET}" in
    x86_64)
        ;;
    x86_64_v3)
        [ -e "${dir}.v3" ] || { echo "::error::pkgs/${name} is not enabled for x86_64_v3 (.v3 missing)"; exit 1; }
        mkdir -p /etc/makepkg.conf.d
        # Prefixed with zz- so it sorts AFTER rust.conf in /etc/makepkg.conf.d/ (LC_ALL=C)
        cat > /etc/makepkg.conf.d/zz-x86_64_v3.conf <<'EOF'
CARCH="x86_64_v3"
CFLAGS="${CFLAGS//-march=x86-64/-march=x86-64-v3}"
CXXFLAGS="${CXXFLAGS//-march=x86-64/-march=x86-64-v3}"
RUSTFLAGS="${RUSTFLAGS} -C target-cpu=x86-64-v3"
EOF
        ;;
    *)
        echo "::error::unsupported ARCH_TARGET: ${ARCH_TARGET}"
        exit 1
        ;;
esac

# read before the build: a commit pushed meanwhile only causes one more build
read -r url branch < <(bash -c 'source "$1/PKGBUILD"; echo "${url} ${_branch}"' _ "${dir}")
sha=$(git ls-remote "${url}.git" "refs/heads/${branch}" | cut -f1)
[ -n "${sha}" ] || { echo "::error::${name}: branch ${branch} not found in ${url}"; exit 1; }
recipe=$(cat "${dir}"* | sha256sum | cut -c1-16)

mkdir -p "${out}" /build
cp -R "${dir}" "${build}"
chown -R builder: /build
cd "${build}"
runuser -u builder -- env HOME=/home/builder makepkg --syncdeps --noconfirm --nosign
for pkg in "${build}"/*.pkg.tar.zst; do
    [ -e "${pkg}" ] || { echo "::error::no package produced for ${name}"; exit 1; }
    pkg_arch=$(bsdtar -xOqf "${pkg}" .PKGINFO | awk '$1 == "arch" { print $3; exit }')
    case "${ARCH_TARGET}:${pkg_arch}" in
        x86_64:x86_64|x86_64:any|x86_64_v3:x86_64_v3) ;;
        *) echo "::error::${name}: produced arch '${pkg_arch}' invalid for ARCH_TARGET=${ARCH_TARGET}"; exit 1 ;;
    esac
done
mv "${build}"/*.pkg.tar.zst "${out}/"
echo "${name} ${sha} ${recipe}" > "${out}/state.txt"
