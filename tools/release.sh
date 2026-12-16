#!/usr/bin/env bash
# release.sh — two-step release for a PR-only, squash-merged main.
#   stage: branch release/<version> from origin/main, bump apply.bash's
#          # Version: header and Y1Bridge's versionName / versionCode, fold
#          [Unreleased] into a dated CHANGELOG section, and git-add the result.
#   tag:   after the release PR merges, check main carries the release and
#          create the annotated v<version> tag (and with --push, push it).
# Validates preconditions up front; exits non-zero on failure without
# partial-applying.
#
# Usage:
#   ./tools/release.sh stage 2.0.0
#   ./tools/release.sh tag 2.0.0 [--push]

set -euo pipefail

usage() {
    cat <<EOF
Usage: ./tools/release.sh stage <semver>
       ./tools/release.sh tag <semver> [--push]

stage  Creates release/<semver> from origin/main, bumps apply.bash's
       # Version: header and Y1Bridge's versionName / versionCode, renames
       [Unreleased] in CHANGELOG.md to [<semver>] - YYYY-MM-DD, and stages
       the three files. It does not commit. Commit, push, open the release
       PR, and merge it.

       A new empty [Unreleased] section is NOT prepended; add one when the
       next batch of changes actually lands.

       Refuses to proceed unless the working tree is clean, the branch and
       tag don't exist yet, and [Unreleased] has at least one bulleted
       entry. After printing a summary, sleeps 3 seconds before changing
       anything (Ctrl-C to abort during that window).

tag    Run on main after the release PR merges. Checks that main matches
       origin/main and carries <semver> in all three files, then creates
       the annotated v<semver> tag at HEAD, with the CHANGELOG section as
       its message. --push also pushes the tag.

<semver> is strict X.Y.Z: no v prefix, no pre-release / build metadata,
no leading zeros, minor and patch below 100.

Examples:
    ./tools/release.sh stage 2.6.0
    ./tools/release.sh tag 2.6.0 --push
EOF
}

case "${1:-}" in
    -h|--help) usage; exit 0 ;;
    stage|tag) ;;
    *) usage >&2; exit 1 ;;
esac
MODE="$1"
VERSION="${2:-}"
case "$# $MODE ${3:-}" in
    "2 stage "|"2 tag ") PUSH=false ;;
    "3 tag --push") PUSH=true ;;
    *) echo "ERROR: unexpected arguments; see --help" >&2; exit 1 ;;
esac

# Strict semver — match the existing tag scheme. Reject 'v' prefix in the arg
# (we add it for the tag) and reject pre-release / build metadata. Minor and
# patch stay below 100 so the Y1Bridge versionCode below can't collide.
if ! [[ "$VERSION" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]?)\.(0|[1-9][0-9]?)$ ]]; then
    echo "ERROR: '$VERSION' is not a strict X.Y.Z semver" >&2
    echo "       (no 'v' prefix, no pre-release, no build metadata," >&2
    echo "       no leading zeros, minor and patch below 100)" >&2
    exit 1
fi
VERSION_CODE=$(( BASH_REMATCH[1] * 10000 + BASH_REMATCH[2] * 100 + BASH_REMATCH[3] ))

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO"

BASH_FILE="apply.bash"
GRADLE_FILE="src/Y1Bridge/app/build.gradle"
CHANGELOG="CHANGELOG.md"
TAG="v$VERSION"
BRANCH="release/$VERSION"
TODAY="$(date +%Y-%m-%d)"

# 1 — clean working tree
if [ -n "$(git status --porcelain)" ]; then
    echo "ERROR: working tree has uncommitted changes; aborting." >&2
    git status --short >&2
    exit 1
fi

# 2 — tag doesn't already exist, locally or on origin
git fetch -q origin main
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null \
    || [ -n "$(git ls-remote --tags origin "refs/tags/$TAG")" ]; then
    echo "ERROR: tag '$TAG' already exists." >&2
    exit 1
fi

if [ "$MODE" = stage ]; then
    # 3 — python3 available (rewrites the CHANGELOG; checked before anything
    # changes so a missing python3 can't leave a half-applied state).
    if ! command -v python3 >/dev/null 2>&1; then
        echo "ERROR: python3 not in PATH (used to rewrite CHANGELOG.md)." >&2
        exit 1
    fi

    # 4 — release branch doesn't already exist
    if git rev-parse -q --verify "refs/heads/$BRANCH" >/dev/null \
        || [ -n "$(git ls-remote --heads origin "refs/heads/$BRANCH")" ]; then
        echo "ERROR: branch '$BRANCH' already exists." >&2
        exit 1
    fi

    # 5 — origin/main has a non-empty [Unreleased] and the version lines in
    # their expected format (checked on origin/main, which the branch starts from)
    unreleased_body="$(git show "origin/main:$CHANGELOG" | awk '/^## \[Unreleased\]/{f=1; next} /^## \[/{f=0} f')"
    if ! grep -qE '^[-*]' <<<"$unreleased_body"; then
        echo "ERROR: origin/main's CHANGELOG has no '## [Unreleased]' section with bulleted entries." >&2
        echo "       Add what's shipping in $VERSION before releasing." >&2
        exit 1
    fi
    if ! git show "origin/main:$BASH_FILE" | grep -qE '^# Version:[[:space:]]+[0-9]+\.[0-9]+\.[0-9]+[[:space:]]*$'; then
        echo "ERROR: $BASH_FILE has no '# Version:' header in the expected format." >&2
        exit 1
    fi
    if ! git show "origin/main:$GRADLE_FILE" | grep -qE '^[[:space:]]+versionCode = [0-9]+$' \
        || ! git show "origin/main:$GRADLE_FILE" | grep -qE '^[[:space:]]+versionName = "[^"]+"$'; then
        echo "ERROR: $GRADLE_FILE has no versionCode / versionName in the expected format." >&2
        exit 1
    fi

    # Show what's about to ship. To abort: Ctrl-C during the 3-second pause.
    echo "About to stage $TAG on $BRANCH (from origin/main)."
    echo
    echo "[Unreleased] entries that will become [$VERSION] - $TODAY:"
    echo "---"
    sed 's/^/  /' <<<"$unreleased_body"
    echo "---"
    echo
    echo "Files to be modified and staged:"
    echo "  - $BASH_FILE  (# Version: bump)"
    echo "  - $GRADLE_FILE  (versionName $VERSION, versionCode $VERSION_CODE)"
    echo "  - $CHANGELOG  (rename [Unreleased] → [$VERSION] - $TODAY)"
    echo
    echo "Proceeding in 3 seconds (Ctrl-C to abort)..."
    sleep 3
    echo

    git switch -q -c "$BRANCH" --no-track origin/main
    echo "[branched] $BRANCH from origin/main ($(git rev-parse --short HEAD))"

    # 6 — rewrite CHANGELOG first (the more-likely-to-fail step). If the regex
    # misses or anything else goes wrong, the version seds below never run.
    python3 - "$CHANGELOG" "$VERSION" "$TODAY" <<'PYEOF'
import sys, re, pathlib
path, version, today = sys.argv[1:4]
text = pathlib.Path(path).read_text()
new = re.sub(
    r'^## \[Unreleased\]\s*\n',
    f'## [{version}] - {today}\n',
    text,
    count=1,
    flags=re.M,
)
if new == text:
    sys.exit("ERROR: failed to rewrite [Unreleased] section in CHANGELOG")
pathlib.Path(path).write_text(new)
PYEOF
    echo "[updated] $CHANGELOG  [Unreleased] → [$VERSION] - $TODAY"

    # 7 — bump the bash's # Version: header and Y1Bridge's version
    sed -i.bak -E "s/^# Version:[[:space:]]+[0-9]+\\.[0-9]+\\.[0-9]+[[:space:]]*$/# Version:   $VERSION/" "$BASH_FILE"
    rm -f "$BASH_FILE.bak"
    if ! grep -qE "^# Version:[[:space:]]+${VERSION}[[:space:]]*$" "$BASH_FILE"; then
        echo "ERROR: bash version bump didn't take. Check $BASH_FILE." >&2
        exit 1
    fi
    echo "[bumped] $BASH_FILE  '# Version: $VERSION'"

    sed -i.bak -E \
        -e "s/^([[:space:]]+versionCode = )[0-9]+$/\\1$VERSION_CODE/" \
        -e "s/^([[:space:]]+versionName = )\"[^\"]+\"$/\\1\"$VERSION\"/" \
        "$GRADLE_FILE"
    rm -f "$GRADLE_FILE.bak"
    if ! grep -qE "^[[:space:]]+versionCode = ${VERSION_CODE}$" "$GRADLE_FILE" \
        || ! grep -qE "^[[:space:]]+versionName = \"${VERSION}\"$" "$GRADLE_FILE"; then
        echo "ERROR: Y1Bridge version bump didn't take. Check $GRADLE_FILE." >&2
        exit 1
    fi
    echo "[bumped] $GRADLE_FILE  versionName $VERSION, versionCode $VERSION_CODE"

    git add "$BASH_FILE" "$GRADLE_FILE" "$CHANGELOG"
    echo "[staged] $BASH_FILE $GRADLE_FILE $CHANGELOG"
    echo
    echo "Next:"
    echo "  git commit -m 'chore(release): $TAG'"
    echo "  git push -u origin $BRANCH"
    echo "  Open a PR titled 'chore(release): $TAG' and squash-merge it, then on main:"
    echo "  git pull && ./tools/release.sh tag $VERSION --push"
    exit 0
fi

# tag mode

# 3 — git identity available (the annotated tag records a tagger)
if [ -z "$(git config user.name)" ] || [ -z "$(git config user.email)" ]; then
    echo "ERROR: git user.name and/or user.email not set." >&2
    exit 1
fi

# 4 — on main, in sync with origin/main
if [ "$(git symbolic-ref --short HEAD 2>/dev/null || true)" != main ]; then
    echo "ERROR: run 'tag' on main after the release PR merges." >&2
    exit 1
fi
if [ "$(git rev-parse HEAD)" != "$(git rev-parse origin/main)" ]; then
    echo "ERROR: main ($(git rev-parse --short HEAD)) != origin/main ($(git rev-parse --short origin/main)); pull first." >&2
    exit 1
fi

# 5 — main carries the release in all three files
if ! grep -qE "^# Version:[[:space:]]+${VERSION}[[:space:]]*$" "$BASH_FILE"; then
    echo "ERROR: $BASH_FILE '# Version:' is not $VERSION. Is the release PR merged?" >&2
    exit 1
fi
if ! grep -qE "^[[:space:]]+versionCode = ${VERSION_CODE}$" "$GRADLE_FILE" \
    || ! grep -qE "^[[:space:]]+versionName = \"${VERSION}\"$" "$GRADLE_FILE"; then
    echo "ERROR: $GRADLE_FILE is not at versionName $VERSION / versionCode $VERSION_CODE." >&2
    exit 1
fi
release_body="$(awk -v h="## [$VERSION] - " 'index($0, h) == 1 {f=1; next} /^## \[/{f=0} f' "$CHANGELOG")"
if ! grep -qE '^[-*]' <<<"$release_body"; then
    echo "ERROR: $CHANGELOG has no '## [$VERSION] - ' section with bulleted entries." >&2
    exit 1
fi

# 6 — annotated tag. --cleanup=verbatim preserves '### Added' / '### Fixed'
# headers (default cleanup strips lines starting with '#').
{ printf 'Release v%s\n\n' "$VERSION"; awk 'NF {p=1} p' <<<"$release_body"; } \
    | git tag -a --cleanup=verbatim -F - "$TAG"
echo "[tagged] $TAG → $(git rev-parse --short "$TAG^{commit}")"

if $PUSH; then
    git push origin "$TAG"
    echo "[pushed] $TAG"
else
    echo "Not pushing. To publish:"
    echo "  git push origin $TAG"
fi
