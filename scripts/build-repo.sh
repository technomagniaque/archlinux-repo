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
#   RECONSTRUIRE=true build nothing: make the database again from the packages
#                     of the release, after checking all their signatures
#   RETIRER="a b"     remove these retired package names from the database,
#                     state.txt and the release (refuses if pkgs/<name> exists)
#   REPO_NAME         pacman repository name (default: technomagniaque, or technomagniaque-v3 when ARCH_TARGET=x86_64_v3)
#   TAG               GitHub release tag (default: repo, or repo-v3 when ARCH_TARGET=x86_64_v3)
#   ARCH_TARGET       target architecture: x86_64 (default) or x86_64_v3 (only pkgs/<name>/.v3)
#
# The database is never started again from nothing: if the release exists but its
# database is missing, unreadable or badly signed, the script stops before sending
# or removing anything. RECONSTRUIRE=true is the way out.
# Tests: scripts/test-build-repo.sh
#
# A package whose directory holds a file .lourd is too long to build here: it is
# skipped, and lourds.yml builds it apart, so it cannot delay or break the others.
#
set -euo pipefail
export LC_ALL=C

ARCH_TARGET=${ARCH_TARGET:-x86_64}
case "${ARCH_TARGET}" in
    x86_64)
        REPO_NAME=${REPO_NAME:-technomagniaque}
        TAG=${TAG:-repo}
        ;;
    x86_64_v3)
        REPO_NAME=${REPO_NAME:-technomagniaque-v3}
        TAG=${TAG:-repo-v3}
        ;;
    *)
        echo "::error::unsupported ARCH_TARGET: ${ARCH_TARGET} (expected x86_64 or x86_64_v3)"
        exit 1
        ;;
esac
[[ "${REPO_NAME}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "::error::invalid REPO_NAME: ${REPO_NAME}"; exit 1; }
[[ "${TAG}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "::error::invalid TAG: ${TAG}"; exit 1; }
ROOT=$(pwd)
OUT="${ROOT}/out"          # the repository: database, packages, signatures
BUILD=/tmp/build           # one directory per package being built
FORCE=${FORCE:-false}
ONLY=${ONLY:-}
PREBUILT=${PREBUILT:-}
RECONSTRUIRE=${RECONSTRUIRE:-false}
RETIRER=${RETIRER:-}
RETRY_DELAY=${RETRY_DELAY:-10}   # seconds, multiplied by the number of the attempt
GH=(gh --repo "${GITHUB_REPOSITORY}")
INDEX=("${REPO_NAME}".{db,files}.tar.gz{,.sig})

mkdir -p "${OUT}" "${BUILD}"

# run a command as the build user, with its own home and keyring
as_builder() {
    runuser -u builder -- env HOME=/home/builder GNUPGHOME=/home/builder/.gnupg "$@"
}

die() { echo "::error::$*"; exit 1; }

# GitHub sometimes answers HTTP 500, and "upload --clobber" removes the old file
# first: without another attempt, the file is simply gone.
retry() {
    local n
    for n in 1 2 3 4 5 6; do
        "$@" && return 0
        [ "${n}" = 6 ] || { echo "attempt ${n} failed: ${*: -1}"; sleep $((n * RETRY_DELAY)); }
    done
    return 1
}

assets() { retry "${GH[@]}" release view "${TAG}" --json assets --jq '.assets[].name'; }
listed() { tar -xOzf "$1" --wildcards '*/desc' | awk '/^%FILENAME%$/ { getline; print }'; }
listed_names() { tar -xOzf "$1" --wildcards '*/desc' | awk '/^%NAME%$/ { getline; print }'; }
signed() { as_builder gpg --batch --quiet --verify "$1.sig" "$1" 2>/dev/null; }
check_pkg_arch() {
    local pkg=$1 pkg_arch
    pkg_arch=$(bsdtar -xOqf "${pkg}" .PKGINFO 2>/dev/null | awk '$1 == "arch" { print $3; exit }')
    case "${ARCH_TARGET}:${pkg_arch}" in
        x86_64:x86_64|x86_64:any|x86_64_v3:x86_64_v3) return 0 ;;
        *) die "$(basename "${pkg}"): architecture '${pkg_arch:-missing}' is invalid for ARCH_TARGET=${ARCH_TARGET}" ;;
    esac
}

# every file given must be in the release, whole: same SHA-256 as the local one
online() {
    local remote file
    remote=$("${GH[@]}" release view "${TAG}" --json assets --jq '.assets[] | "\(.name) \(.state) \(.digest)"') || return 1
    for file in "$@"; do
        grep -qxF "${file} uploaded sha256:$(sha256sum < "${file}" | cut -d' ' -f1)" <<< "${remote}" \
            || { echo "not online: ${file}"; return 1; }
    done
}

# --- build user: makepkg refuses root; it may install makedepends with sudo
if ! id builder >/dev/null 2>&1; then
    useradd -m builder
    echo 'builder ALL=(ALL) NOPASSWD: /usr/bin/pacman' > /etc/sudoers.d/builder
    chmod 0440 /etc/sudoers.d/builder
fi
# no -debug packages in the repository
sed -i 's/^\(OPTIONS=.*[( ]\)debug\b/\1!debug/' /etc/makepkg.conf
rm -f /etc/makepkg.conf.d/99-x86_64_v3.conf /etc/makepkg.conf.d/zz-x86_64_v3.conf
if [ "${ARCH_TARGET}" = x86_64_v3 ]; then
    mkdir -p /etc/makepkg.conf.d
    # Prefixed with zz- so it sorts AFTER rust.conf in /etc/makepkg.conf.d/ (LC_ALL=C)
    cat > /etc/makepkg.conf.d/zz-x86_64_v3.conf <<'EOF'
CARCH="x86_64_v3"
CFLAGS="${CFLAGS//-march=x86-64/-march=x86-64-v3}"
CXXFLAGS="${CXXFLAGS//-march=x86-64/-march=x86-64-v3}"
RUSTFLAGS="${RUSTFLAGS} -C target-cpu=x86-64-v3"
EOF
fi

# --- signing key, in the build user's keyring
printf '%s\n' "${SIGNING_KEY}" | as_builder gpg --batch --quiet --import
KEYID=$(as_builder gpg --batch --with-colons --list-secret-keys | awk -F: '/^fpr/ { print $10; exit }')
[ -n "${KEYID}" ] || { echo "::error::no signing key"; exit 1; }
as_builder gpg --batch --armor --export "${KEYID}" > "${OUT}/${REPO_NAME}.asc"
echo "Signing key: ${KEYID}"

# --- validate RETIRER before touching anything
retirer_list=()
if [ -n "${RETIRER}" ]; then
    [ "${RECONSTRUIRE}" != true ] || die "RETIRER and RECONSTRUIRE cannot be combined"
    read -ra retirer_list <<< "${RETIRER}"
    for rname in "${retirer_list[@]}"; do
        [[ "${rname}" =~ ^[a-z0-9][a-z0-9@._+-]*$ ]] || die "invalid package name in RETIRER: ${rname}"
        [ ! -d "${ROOT}/pkgs/${rname}" ] || die "cannot retire ${rname}: pkgs/${rname} still exists"
    done
fi

# --- current repository: database and build state (none on the first run)
if ! answer=$("${GH[@]}" release view "${TAG}" 2>&1 >/dev/null); then
    [[ "${answer}" == *"not found"* ]] || die "GitHub does not answer: ${answer}"
    "${GH[@]}" release create "${TAG}" --latest=false --title "Dépôt pacman ${REPO_NAME}" \
        --notes "Dépôt pacman de ${REPO_NAME}, mis à jour par l'action Build. Voir le README."
fi
present=$(assets) || die "cannot list the release"
built=()
removed=()
failed=()
before=""   # packages listed by the current database
state_changed=0

if [ "${RECONSTRUIRE}" = true ]; then
    grep -qE '\.pkg\.tar\.zst$' <<< "${present}" || die "no package in the release"
    retry "${GH[@]}" release download "${TAG}" --dir "${OUT}" --clobber \
        --pattern '*.pkg.tar.zst' --pattern '*.pkg.tar.zst.sig' || die "cannot download the packages"
    if grep -qxF state.txt <<< "${present}"; then
        retry "${GH[@]}" release download "${TAG}" --dir "${OUT}" --clobber --pattern state.txt || die "cannot download state.txt"
    fi
    chown -R builder: "${OUT}"
    declare -A newest=() version=()
    for pkg in "${OUT}"/*.pkg.tar.zst; do
        [ -e "${pkg}" ] || die "no package in the release"
        file=$(basename "${pkg}")
        grep -qxF "${file}" <<< "${present}" || die "no package in the release"
        signed "${pkg}" || die "${file}: missing or bad signature"
        check_pkg_arch "${pkg}"
        info=$(bsdtar -xOqf "${pkg}" .PKGINFO)
        name=$(awk '$1 == "pkgname" { print $3; exit }' <<< "${info}")
        ver=$(awk '$1 == "pkgver" { print $3; exit }' <<< "${info}")
        [ -n "${name}" ] && [ -n "${ver}" ] || die "${file}: invalid .PKGINFO"
        if [ -z "${version[$name]:-}" ] || [ "$(vercmp "${ver}" "${version[$name]}")" -gt 0 ]; then
            version[$name]=${ver}
            newest[$name]=${file}
        fi
    done
    built=("${newest[@]}")
elif grep -qE '\.pkg\.tar\.zst$' <<< "${present}"; then
    for file in "${INDEX[@]}" state.txt; do
        grep -qxF "${file}" <<< "${present}" || die "${file} is missing from the release: nothing was changed (see RECONSTRUIRE)"
        retry "${GH[@]}" release download "${TAG}" --dir "${OUT}" --clobber --pattern "${file}" || die "cannot download ${file}"
    done
    chown -R builder: "${OUT}"
    for file in "${REPO_NAME}".{db,files}.tar.gz; do
        signed "${OUT}/${file}" || die "${file}: bad signature, nothing was changed (see RECONSTRUIRE)"
        tar -tzf "${OUT}/${file}" >/dev/null 2>&1 || die "${file}: unreadable, nothing was changed (see RECONSTRUIRE)"
    done
    before=$(listed "${OUT}/${REPO_NAME}.db.tar.gz")
    [ -n "${before}" ] || die "the database is empty: nothing was changed (see RECONSTRUIRE)"
    while read -r file; do
        for f in "${file}" "${file}.sig"; do
            grep -qxF "${f}" <<< "${present}" || die "${f} is in the database but not in the release: nothing was changed"
        done
    done <<< "${before}"
fi
touch "${OUT}/state.txt"
chown -R builder: "${OUT}" "${BUILD}"

# --- build what changed
for dir in "${ROOT}"/pkgs/*/; do
    [ "${RECONSTRUIRE}" != true ] || break
    name=$(basename "${dir}")
    if [ -n "${ONLY}" ] && [[ " ${ONLY} " != *" ${name} "* ]]; then
        continue
    fi
    if [ "${ARCH_TARGET}" = x86_64_v3 ] && [ ! -e "${dir}.v3" ]; then
        continue
    fi

    if [ -n "${PREBUILT}" ]; then
        [ -f "${PREBUILT}/${name}/state.txt" ] || continue
        echo "${name}: signing the package built apart"
        chown -R builder: "${PREBUILT}/${name}"
        found_pkgs=0
        for pkg in "${PREBUILT}/${name}"/*.pkg.tar.zst; do
            [ -e "${pkg}" ] || continue
            found_pkgs=$((found_pkgs + 1))
            check_pkg_arch "${pkg}"
            as_builder gpg --batch --yes --local-user "${KEYID}" --detach-sign "${pkg}"
            mv "${pkg}" "${pkg}.sig" "${OUT}/"
            built+=("$(basename "${pkg}")")
        done
        [ "${found_pkgs}" -gt 0 ] || die "${name}: no .pkg.tar.zst in ${PREBUILT}/${name}"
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
    cp -R "${dir}" "${BUILD}/${name}"
    chown -R builder: "${BUILD}/${name}"
    if (cd "${BUILD}/${name}" && as_builder env GPGKEY="${KEYID}" \
            makepkg --syncdeps --rmdeps --noconfirm --clean --sign); then
        for pkg in "${BUILD}/${name}"/*.pkg.tar.zst; do
            [ -e "${pkg}" ] || continue
            check_pkg_arch "${pkg}"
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

# --- determine retired packages actually present in the database / state.txt
if [ "${#retirer_list[@]}" -gt 0 ] && [ -f "${OUT}/${REPO_NAME}.db.tar.gz" ]; then
    db_names=$(listed_names "${OUT}/${REPO_NAME}.db.tar.gz")
    for rname in "${retirer_list[@]}"; do
        if grep -qxF "${rname}" <<< "${db_names}"; then
            removed+=("${rname}")
        fi
        if awk -v n="${rname}" '$1 == n { found=1 } END { exit !found }' "${OUT}/state.txt"; then
            awk -v n="${rname}" '$1 != n' "${OUT}/state.txt" > "${OUT}/state.new"
            mv "${OUT}/state.new" "${OUT}/state.txt"
            state_changed=1
        fi
    done
fi

# --- publish
if [ "${#built[@]}" -gt 0 ] || [ "${#removed[@]}" -gt 0 ]; then
    cd "${OUT}"
    chown -R builder: "${OUT}"
    if [ "${#built[@]}" -gt 0 ]; then
        as_builder env GPGKEY="${KEYID}" repo-add --sign --key "${KEYID}" "${REPO_NAME}.db.tar.gz" "${built[@]}"
    fi
    if [ "${#removed[@]}" -gt 0 ]; then
        as_builder env GPGKEY="${KEYID}" repo-remove --sign --key "${KEYID}" "${REPO_NAME}.db.tar.gz" "${removed[@]}"
    fi

    # repo-add/repo-remove make REPO.db (and .files, .sig) symbolic links: upload real files
    for link in "${REPO_NAME}".{db,files}{,.sig}; do
        cp --remove-destination "$(readlink -f "${link}")" "${link}"
    done

    # packages first, then the database that lists them
    if [ "${RECONSTRUIRE}" != true ] && [ "${#built[@]}" -gt 0 ]; then
        for pkg in "${built[@]}"; do
            retry "${GH[@]}" release upload "${TAG}" --clobber "${pkg}" || die "${pkg} was not sent"
            retry "${GH[@]}" release upload "${TAG}" --clobber "${pkg}.sig" || die "${pkg}.sig was not sent"
        done
        retry online "${built[@]}" "${built[@]/%/.sig}" || die "a package is not online: the database was not touched"
    fi
    index=("${REPO_NAME}".{db,files}{,.tar.gz}{,.sig})
    for file in "${index[@]}"; do
        retry "${GH[@]}" release upload "${TAG}" --clobber "${file}" || die "${file} was not sent (see RECONSTRUIRE)"
    done
    retry online "${index[@]}" || die "the database is not whole online (see RECONSTRUIRE)"
    present=$(assets) || die "cannot list the release"
    after=$(listed "${REPO_NAME}.db.tar.gz" || true)
    if [ -n "${after}" ]; then
        while read -r file; do
            for f in "${file}" "${file}.sig"; do
                grep -qxF "${f}" <<< "${present}" || die "${f} is not online: nothing was removed"
            done
        done <<< "${after}"
    fi

    # remove only what this run replaced or retired: listed before, not any more
    while read -r file; do
        if [ -z "${file}" ] || grep -qxF "${file}" <<< "${after}"; then continue; fi
        for f in "${file}" "${file}.sig"; do
            grep -qxF "${f}" <<< "${present}" || continue
            echo "removing ${f}"
            retry "${GH[@]}" release delete-asset "${TAG}" "${f}" --yes || die "cannot remove ${f}"
        done
    done <<< "${before}"
    cd "${ROOT}"
fi
if [ "${#built[@]}" -gt 0 ] || [ "${#removed[@]}" -gt 0 ] || [ "${state_changed}" = 1 ] \
        || ! grep -qxF state.txt <<< "${present}" \
        || ! grep -qxF "${REPO_NAME}.asc" <<< "${present}"; then
    cd "${OUT}"
    for file in state.txt "${REPO_NAME}.asc"; do
        retry "${GH[@]}" release upload "${TAG}" --clobber "${file}" || die "${file} was not sent"
    done
    cd "${ROOT}"
fi

echo "Built: ${built[*]:-nothing}"
if [ "${#removed[@]}" -gt 0 ]; then
    echo "Removed: ${removed[*]}"
fi
if [ "${#failed[@]}" -gt 0 ]; then
    echo "::error::Failed: ${failed[*]}"
    exit 1
fi
