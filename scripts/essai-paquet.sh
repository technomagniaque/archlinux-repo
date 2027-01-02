#!/usr/bin/env bash
#
# Check the packages of a directory: namcap, install and removal.
# Runs as root in a new archlinux:base container.   essai-paquet.sh DIRECTORY
#
set -euo pipefail

REPO_NAME="${REPO_NAME:-technomagniaque}"
REPO_URL="${REPO_URL:-https://github.com/technomagniaque/archlinux-repo/releases/download/repo}"
REPO_KEY_URL="${REPO_KEY_URL:-${REPO_URL}/technomagniaque.asc}"
REPO_KEY_FPR="${REPO_KEY_FPR:-D1A8CA5A3B5818EAF90AC683DB14448C736EF2E8}"

tmp_dir=$(mktemp -d)
trap 'rm -rf "${tmp_dir}"' EXIT

# Fetch the repository signing key and verify its primary fingerprint strictly before trusting it.
key_file="${tmp_dir}/repo.asc"
curl -fsSL --proto '=https' --tlsv1.2 --max-time 60 -o "${key_file}" "${REPO_KEY_URL}"

mapfile -t found_fprs < <(
    gpg --batch --show-keys --with-colons "${key_file}" \
        | awk -F: '$1 == "pub" { want = 1; next } want && $1 == "fpr" { print toupper($10); want = 0 }'
)
if [ "${#found_fprs[@]}" -ne 1 ] || [ "${found_fprs[0]}" != "${REPO_KEY_FPR^^}" ]; then
    echo "ERREUR: empreinte de la cle ${REPO_KEY_URL} inattendue (attendu: ${REPO_KEY_FPR^^}, recu: ${found_fprs[*]:-aucune})" >&2
    exit 1
fi

if ! grep -q '^sec:' < <(gpg --homedir /etc/pacman.d/gnupg --list-secret-keys --with-colons 2>/dev/null || true); then
    pacman-key --init
fi
pacman-key --add "${key_file}"
pacman-key --lsign-key "${REPO_KEY_FPR^^}"

if ! grep -qxF "[${REPO_NAME}]" /etc/pacman.conf; then
    cat >> /etc/pacman.conf <<EOF

[${REPO_NAME}]
SigLevel = Required
Server = ${REPO_URL}
EOF
fi

cd "$1"
if compgen -G '*-x86_64_v3.pkg.tar.zst' >/dev/null && ! grep -qxF x86_64_v3 < <(pacman-conf Architecture); then
    sed -i -E 's/^Architecture[[:space:]]*=[[:space:]]*auto$/Architecture = x86_64 x86_64_v3/' /etc/pacman.conf
fi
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
