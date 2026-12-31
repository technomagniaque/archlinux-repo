#!/usr/bin/env bash
#
# Build the packages of pkgs/ whose source branch or PKGBUILD changed since
# their last build, sign them, and update the pacman repository published in
# the GitHub release "repo" of this repository.
#
# Runs as root in an archlinux container (see .github/workflows/build.yml).
# Environment:
#   GH_TOKEN          token allowed to write the releases of this repository
#   GITHUB_REPOSITORY owner/name of this repository
#   SIGNING_KEY       armored private GPG key that signs packages and database
#   FORCE=true        rebuild every package, changed or not
#   ONLY="a b"        only consider these packages (names of pkgs/ directories)
#   PREBUILT=DIR      build nothing: sign and publish the packages that
#                     build-one.sh left in DIR/<name>/ (see lourds.yml)
#
# A package whose directory holds a file .lourd is too long to build here: it is
# skipped, and lourds.yml builds it apart, so it cannot delay or break the others.
#
set -euo pipefail

REPO_NAME=technomagniaque
TAG=repo
ROOT=$(pwd)
OUT="${ROOT}/out"          # the repository: database, packages, signatures
BUILD=/tmp/build           # one directory per package being built
FORCE=${FORCE:-false}
ONLY=${ONLY:-}
PREBUILT=${PREBUILT:-}
GH=(gh --repo "${GITHUB_REPOSITORY}")

mkdir -p "${OUT}" "${BUILD}"

# run a command as the build user, with its own home and keyring
as_builder() {
    runuser -u builder -- env HOME=/home/builder GNUPGHOME=/home/builder/.gnupg "$@"
}

# --- build user: makepkg refuses root; it may install makedepends with sudo
if ! id builder >/dev/null 2>&1; then
    useradd -m builder
    echo 'builder ALL=(ALL) NOPASSWD: /usr/bin/pacman' > /etc/sudoers.d/builder
    chmod 0440 /etc/sudoers.d/builder
fi
# no -debug packages in the repository
sed -i 's/^\(OPTIONS=.*[( ]\)debug\b/\1!debug/' /etc/makepkg.conf

# --- signing key, in the build user's keyring
printf '%s\n' "${SIGNING_KEY}" | as_builder gpg --batch --quiet --import
KEYID=$(as_builder gpg --batch --with-colons --list-secret-keys | awk -F: '/^fpr/ { print $10; exit }')
[ -n "${KEYID}" ] || { echo "::error::no signing key"; exit 1; }
as_builder gpg --batch --armor --export "${KEYID}" > "${OUT}/${REPO_NAME}.asc"
echo "Signing key: ${KEYID}"

# --- current repository: database and build state (none on the first run)
if ! "${GH[@]}" release view "${TAG}" >/dev/null 2>&1; then
    "${GH[@]}" release create "${TAG}" --latest=false --title "Dépôt pacman ${REPO_NAME}" \
        --notes "Dépôt pacman de ${REPO_NAME}, mis à jour par l'action Build. Voir le README."
fi
"${GH[@]}" release download "${TAG}" --dir "${OUT}" --clobber \
    --pattern "${REPO_NAME}.db.tar.gz" --pattern "${REPO_NAME}.files.tar.gz" --pattern state.txt || true
touch "${OUT}/state.txt"
chown -R builder: "${OUT}" "${BUILD}"

# --- build what changed
built=()
failed=()
for dir in "${ROOT}"/pkgs/*/; do
    name=$(basename "${dir}")
    if [ -n "${ONLY}" ] && [[ " ${ONLY} " != *" ${name} "* ]]; then
        continue
    fi

    if [ -n "${PREBUILT}" ]; then
        [ -f "${PREBUILT}/${name}/state.txt" ] || continue
        echo "${name}: signing the package built apart"
        chown -R builder: "${PREBUILT}/${name}"
        for pkg in "${PREBUILT}/${name}"/*.pkg.tar.zst; do
            as_builder gpg --batch --yes --local-user "${KEYID}" --detach-sign "${pkg}"
            mv "${pkg}" "${pkg}.sig" "${OUT}/"
            built+=("$(basename "${pkg}")")
        done
        awk -v n="${name}" '$1 != n' "${OUT}/state.txt" > "${OUT}/state.new"
        cat "${PREBUILT}/${name}/state.txt" >> "${OUT}/state.new"
        mv "${OUT}/state.new" "${OUT}/state.txt"
        continue
    fi
    if [ -e "${dir}.lourd" ]; then
        echo "${name}: built apart (lourds.yml)"
        continue
    fi

    read -r url branch < <(bash -c 'source "$1/PKGBUILD"; echo "${url} ${_branch}"' _ "${dir}")
    sha=$(git ls-remote "${url}.git" "refs/heads/${branch}" | cut -f1)
    if [ -z "${sha}" ]; then
        echo "::error::${name}: branch ${branch} not found in ${url}"
        failed+=("${name}")
        continue
    fi
    recipe=$(cat "${dir}"* | sha256sum | cut -c1-16)
    previous=$(awk -v n="${name}" '$1 == n { print $2 " " $3 }' "${OUT}/state.txt")
    if [ "${FORCE}" != true ] && [ "${previous}" = "${sha} ${recipe}" ]; then
        echo "${name}: unchanged (${sha:0:7})"
        continue
    fi

    echo "::group::${name} (${branch} ${sha:0:7})"
    rm -rf "${BUILD:?}/${name}"
    cp -r "${dir}" "${BUILD}/${name}"
    chown -R builder: "${BUILD}/${name}"
    if (cd "${BUILD}/${name}" && as_builder env GPGKEY="${KEYID}" \
            makepkg --syncdeps --noconfirm --clean --sign); then
        for pkg in "${BUILD}/${name}"/*.pkg.tar.zst; do
            mv "${pkg}" "${pkg}.sig" "${OUT}/"
            built+=("$(basename "${pkg}")")
        done
        awk -v n="${name}" '$1 != n' "${OUT}/state.txt" > "${OUT}/state.new"
        echo "${name} ${sha} ${recipe}" >> "${OUT}/state.new"
        mv "${OUT}/state.new" "${OUT}/state.txt"
        echo "::endgroup::"
    else
        echo "::endgroup::"
        echo "::error::${name}: build failed"
        failed+=("${name}")
    fi
done

# --- publish
if [ "${#built[@]}" -gt 0 ]; then
    cd "${OUT}"
    chown -R builder: "${OUT}"
    as_builder env GPGKEY="${KEYID}" repo-add --sign --key "${KEYID}" "${REPO_NAME}.db.tar.gz" "${built[@]}"

    # repo-add makes REPO.db (and .files, .sig) symbolic links: upload real files
    for link in "${REPO_NAME}".{db,files}{,.sig}; do
        cp --remove-destination "$(readlink -f "${link}")" "${link}"
    done

    # packages first, then the database that lists them
    for pkg in "${built[@]}"; do
        "${GH[@]}" release upload "${TAG}" --clobber "${pkg}" "${pkg}.sig"
    done
    "${GH[@]}" release upload "${TAG}" --clobber \
        "${REPO_NAME}.db" "${REPO_NAME}.db.sig" "${REPO_NAME}.files" "${REPO_NAME}.files.sig" \
        "${REPO_NAME}.db.tar.gz" "${REPO_NAME}.db.tar.gz.sig" \
        "${REPO_NAME}.files.tar.gz" "${REPO_NAME}.files.tar.gz.sig"

    # remove the packages that the database no longer lists (older versions)
    listed=$(tar -xOzf "${REPO_NAME}.db.tar.gz" --wildcards '*/desc' | awk '/^%FILENAME%$/ { getline; print }')
    "${GH[@]}" release view "${TAG}" --json assets --jq '.assets[].name' | while read -r asset; do
        case "${asset}" in
            *.pkg.tar.zst | *.pkg.tar.zst.sig)
                if ! grep -qxF "${asset%.sig}" <<< "${listed}"; then
                    echo "removing ${asset}"
                    "${GH[@]}" release delete-asset "${TAG}" "${asset}" --yes
                fi
                ;;
        esac
    done
    cd "${ROOT}"
fi
"${GH[@]}" release upload "${TAG}" --clobber "${OUT}/state.txt" "${OUT}/${REPO_NAME}.asc"

echo "Built: ${built[*]:-nothing}"
if [ "${#failed[@]}" -gt 0 ]; then
    echo "::error::Failed: ${failed[*]}"
    exit 1
fi
