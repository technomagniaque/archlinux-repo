#!/usr/bin/env bash
#
# Test build-repo.sh against a fake `gh` whose release is a plain directory.
# Runs as root in an Arch container with base-devel and git, without network:
#   docker run --rm --network none -v "$PWD:/repo:ro" IMAGE bash /repo/scripts/test-build-repo.sh
#
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); chmod 755 "$T"; REL=$T/release; ko=0
mkdir -p "$T/bin" "$T/work/scripts" "$T/work/pkgs"
cp "$HERE/build-repo.sh" "$T/work/scripts/"

# --- fake gh: assets are files of $REL; $T/fail holds "NAME COUNT": the next COUNT uploads of NAME fail
# after the old asset is gone, as GitHub did on 2026-12-31
cat > "$T/bin/gh" <<G
#!/usr/bin/env bash
REL=$REL; T=$T
G
cat >> "$T/bin/gh" <<'G'
echo "$*" >> "$T/calls"
args=(); pats=(); dir=.; clobber=; 
while [ $# -gt 0 ]; do case "$1" in
    --repo|--title|--notes|--json|--jq) [ "$1" = --jq ] && jq=$2; shift ;;
    --dir) dir=$2; shift ;; --pattern) pats+=("$2"); shift ;;
    --clobber) clobber=1 ;; --yes|--latest=false) ;; *) args+=("$1") ;;
esac; shift; done
set -- "${args[@]}"
case "$1 $2" in
    "release view") [ -d "$REL" ] || { echo "release not found" >&2; exit 1; }
        [ -e "$T/view-down" ] && { echo "HTTP 502" >&2; exit 1; }
        [ -n "${jq:-}" ] || exit 0
        for f in "$REL"/*; do [ -e "$f" ] || continue
            case "$jq" in *digest*) echo "$(basename "$f") uploaded sha256:$(sha256sum < "$f" | cut -d' ' -f1)" ;; *) basename "$f" ;; esac
        done ;;
    "release create") mkdir "$REL" ;;
    "release download")
        [ -e "$T/dl-down" ] && { echo "HTTP 500" >&2; exit 1; }
        n=0
        for p in "${pats[@]}"; do for f in "$REL"/$p; do [ -e "$f" ] && cp "$f" "$dir/" && n=1; done; done
        [ $n = 1 ] || { echo "no assets match" >&2; exit 1; } ;;
    "release upload") shift 3
        for f in "$@"; do n=$(basename "$f")
            [ -e "$REL/$n" ] && { [ -n "$clobber" ] || exit 1; rm "$REL/$n"; }
            c=$(awk -v n="$n" '$1 == n { print $2 }' "$T/fail" 2>/dev/null)
            if [ "${c:-0}" -gt 0 ]; then echo "$n $((c - 1))" > "$T/fail"; echo "HTTP 500" >&2; exit 1; fi
            cp "$f" "$REL/$n"
        done ;;
    "release delete-asset") rm "$REL/$4" ;;
    *) echo "unexpected: $*" >&2; exit 2 ;;
esac
G
chmod +x "$T/bin/gh"

# --- three tiny packages, each with its own source repository
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
recipe() { # NAME PKGREL
    mkdir -p "$T/work/pkgs/$1"
    printf 'pkgname=%s\npkgver=1\npkgrel=%s\narch=(any)\nurl=file://%s/src/%s\n_branch=main\npackage() { install -d "$pkgdir/usr/share/%s"; }\n' \
        "$1" "$2" "$T" "$1" "$1" > "$T/work/pkgs/$1/PKGBUILD"
}
for n in alpha beta gamma; do
    git init -q --bare "$T/src/$n.git"
    c=$(git -C "$T/src/$n.git" commit-tree -m x "$(git -C "$T/src/$n.git" hash-object -t tree -w /dev/null)")
    git -C "$T/src/$n.git" update-ref refs/heads/main "$c"; recipe "$n" 1
done
export GNUPGHOME=$T/gpg; mkdir -m700 "$GNUPGHOME"
gpg --batch --quiet --passphrase '' --quick-gen-key 'test <t@t>' ed25519 sign never 2>/dev/null
SIGNING_KEY=$(gpg --batch --armor --export-secret-keys)

run() { # VAR=value...
    rm -rf "$T/work/out" /tmp/build; : > "$T/calls"
    (cd "$T/work" && env -u GNUPGHOME PATH="$T/bin:$PATH" GITHUB_REPOSITORY=o/r SIGNING_KEY="$SIGNING_KEY" RETRY_DELAY=0 "$@" \
        bash scripts/build-repo.sh) > "$T/log" 2>&1
}
snapshot() { (cd "$REL" && compgen -G './*' >/dev/null && sha256sum ./* || true); }
listed() { local r=${1:-technomagniaque}; tar -xOzf "$REL/$r.db.tar.gz" --wildcards '*/desc' 2>/dev/null | awk '/^%FILENAME%$/ { getline; print }' | sort | xargs; }
sound() { # every index file is signed, and every listed package is there with its signature
    local r=${1:-technomagniaque} f
    for f in db files db.tar.gz files.tar.gz; do gpg --batch --verify "$REL/$r.$f.sig" "$REL/$r.$f" 2>/dev/null || return 1; done
    for f in $(listed "$r"); do gpg --batch --verify "$REL/$f.sig" "$REL/$f" 2>/dev/null || return 1; done
}
check() { if eval "$2"; then echo "OK  $1"; else echo "KO  $1"; tail -5 "$T/log" | sed 's/^/      /'; ko=1; fi; }
P=1-any.pkg.tar.zst; ALL="alpha-1-$P beta-1-$P gamma-1-$P"
good() { rm -rf "$REL"; cp -r "$T/good" "$REL"; rm -f "$T/fail"; recipe beta 1; }
refused() { [ "$rc" != 0 ] && [ "$before" = "$(snapshot)" ] && ! grep -qE "release (upload|delete-asset)" "$T/calls"; }

run; rc=$?; check "first run: release created, three packages" '[ $rc = 0 ] && [ "$(listed)" = "$ALL" ] && sound'
cp -r "$REL" "$T/good"
run; rc=$?; check "nothing changed: index untouched and no uploads" '[ $rc = 0 ] && cmp "$REL/technomagniaque.db" "$T/good/technomagniaque.db" && ! grep -q "release upload" "$T/calls" && sound'

recipe beta 2; run; rc=$?
check "update: only the replaced version goes away" '[ $rc = 0 ] && [ "$(listed)" = "${ALL/beta-1-1/beta-1-2}" ] && sound && [ ! -e "$REL/beta-1-$P" ] && [ $(grep -c "release delete-asset" "$T/calls") = 2 ]'

# (a) never start again from nothing
for f in db.tar.gz db.tar.gz.sig files.tar.gz; do
    good; recipe beta 2; rm "$REL/technomagniaque.$f"; before=$(snapshot); run; rc=$?
    check "(a) $f missing: stops, sends and removes nothing" refused
done
good; recipe beta 2; rm "$REL/state.txt"; before=$(snapshot); run; rc=$?; check "(a) state.txt missing: same" refused
good; recipe beta 2; echo broken > "$REL/technomagniaque.db.tar.gz"; before=$(snapshot); run; rc=$?; check "(a) unreadable index: same" refused
good; recipe beta 2; rm "$REL/alpha-1-$P"; before=$(snapshot); run; rc=$?; check "(a) listed package missing: same" refused
good; recipe beta 2; rm "$REL/alpha-1-$P.sig"; before=$(snapshot); run; rc=$?; check "(a) listed package signature missing: same" refused
good; recipe beta 2; before=$(snapshot); touch "$T/dl-down"; run; rc=$?; rm "$T/dl-down"
check "(a) download fails (HTTP 500): same" refused
good; recipe beta 2; before=$(snapshot); touch "$T/view-down"; run; rc=$?; rm "$T/view-down"
check "(a) GitHub does not answer: same" refused

# (b) rebuild the index from the packages
good; recipe beta 2; run; cp "$REL"/beta-1-2* "$T/"; good; cp "$T"/beta-1-2* "$REL/"
rm "$REL"/technomagniaque.db* "$REL/state.txt"; before=$(cd "$REL" && ls ./*.zst*); run RECONSTRUIRE=true; rc=$?
check "(b) index rebuilt, newest version of each, no package removed" '[ $rc = 0 ] && [ "$(listed)" = "${ALL/beta-1-1/beta-1-2}" ] && sound && [ "$before" = "$(cd "$REL" && ls ./*.zst*)" ]'
recipe beta 2; run; rc=$?; check "(b) the next ordinary run works" '[ $rc = 0 ] && sound && [ "$(listed)" = "${ALL/beta-1-1/beta-1-2}" ]'
good; rm "$REL"/technomagniaque.db*; echo x >> "$REL/alpha-1-$P"; before=$(snapshot); run RECONSTRUIRE=true; rc=$?
check "(b) a package with a bad signature: stops, sends nothing" refused
rm -rf "$REL"; mkdir "$REL"; before=$(snapshot); run RECONSTRUIRE=true; rc=$?
check "(b) RECONSTRUIRE on empty release: stops, sends nothing" refused

# (c) uploads are retried, then checked
good; recipe beta 2; echo "technomagniaque.db.tar.gz 2" > "$T/fail"; run; rc=$?
check "(c) two HTTP 500 on the index: retried" '[ $rc = 0 ] && [ "$(listed)" = "${ALL/beta-1-1/beta-1-2}" ] && sound'
good; recipe beta 2; echo "technomagniaque.db.tar.gz 999" > "$T/fail"; run; rc=$?; rm "$T/fail"
check "(c,d) GitHub stays down: error, no package removed" '[ $rc != 0 ] && [ -e "$REL/beta-1-$P" ] && ! grep -q "release delete-asset" "$T/calls"'
before=$(snapshot); run; rc=$?; check "(c) the run after that stops by itself" refused
run RECONSTRUIRE=true; rc=$?; check "(c) and RECONSTRUIRE repairs it" '[ $rc = 0 ] && [ "$(listed)" = "${ALL/beta-1-1/beta-1-2}" ] && sound'

# (d) a package that the index does not know is left alone
good; recipe beta 2; cp "$REL/alpha-1-$P" "$REL/stranger-1-$P"; run; rc=$?
check "(d) unknown package kept" '[ $rc = 0 ] && [ -e "$REL/stranger-1-$P" ] && [ ! -e "$REL/beta-1-$P" ] && sound'

# (e) explicit retirement of a removed/renamed package
good; before=$(snapshot); run RETIRER=alpha; rc=$?
check "(e) RETIRER refuses a package still in pkgs/" refused
good; mv "$T/work/pkgs/alpha" "$T/alpha-bak"
echo "technomagniaque.db.tar.gz 999" > "$T/fail"; run RETIRER=alpha; rc=$?; rm "$T/fail"
check "(e) RETIRER with GitHub down on index: retired asset kept" '[ $rc != 0 ] && [ -e "$REL/alpha-1-$P" ] && ! grep -q "release delete-asset" "$T/calls"'
good; run RETIRER=alpha; rc=$?
check "(e) RETIRER removes package from db, state.txt and release" '[ $rc = 0 ] && [ "$(listed)" = "beta-1-$P gamma-1-$P" ] && [ ! -e "$REL/alpha-1-$P" ] && [ ! -e "$REL/alpha-1-$P.sig" ] && ! grep -q "^alpha " "$REL/state.txt" && sound'
mv "$T/alpha-bak" "$T/work/pkgs/alpha"

# (f) custom REPO_NAME and TAG (e.g. technomagniaque-v3 / repo-v3)
rm -rf "$REL"
run REPO_NAME=technomagniaque-v3 TAG=repo-v3; rc=$?
check "(f) custom REPO_NAME and TAG work" '[ $rc = 0 ] && [ "$(listed technomagniaque-v3)" = "$ALL" ] && [ -e "$REL/technomagniaque-v3.asc" ] && sound technomagniaque-v3'

# (g) ARCH_TARGET=x86_64_v3: only builds packages marked .v3, produces x86_64_v3 arch, rejects bad ARCH_TARGET
rm -rf "$REL"
sed -i "s/^arch=(any)/arch=('x86_64' 'x86_64_v3')/" "$T/work/pkgs/beta/PKGBUILD"
: > "$T/work/pkgs/beta/.v3"
run ARCH_TARGET=x86_64_v3; rc=$?
check "(g) ARCH_TARGET=x86_64_v3 builds only .v3 packages as x86_64_v3" '[ $rc = 0 ] && [ "$(listed technomagniaque-v3)" = "beta-1-1-x86_64_v3.pkg.tar.zst" ] && [ -e "$REL/technomagniaque-v3.asc" ] && sound technomagniaque-v3'
before=$(snapshot); run ARCH_TARGET=arm64; rc=$?
check "(g) invalid ARCH_TARGET refused without touching release" refused
exit $ko
