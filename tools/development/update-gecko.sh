#!/bin/zsh

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
ROOT_DIR="${SCRIPT_DIR:h:h}"
SUBMODULE_PATH="engine/firefox"
FIREFOX_URL="https://github.com/mozilla-firefox/firefox"

cd "$ROOT_DIR"

if [[ ! -f "engine/release.txt" ]]; then
	echo "Cannot get Firefox release tag: Missing engine/release.txt."
	exit 1
fi

RELEASE_TAG="$(tr -d '\000\r' < "engine/release.txt" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"

if [[ -z "$RELEASE_TAG" ]]; then
	echo "Cannot get Firefox release tag: engine/release.txt is empty."
	exit 1
fi

TAG_REF="refs/tags/$RELEASE_TAG"

if ! git ls-remote --exit-code --tags "$FIREFOX_URL" "$TAG_REF" >/dev/null 2>&1; then
	echo "Release tag $RELEASE_TAG does not exist in $FIREFOX_URL."
	exit 1
fi

# engine/firefox 在 index 里是 160000 的 gitlink 才算登记了子模块。
# 用 GitHub 网页上传文件建出来的仓库里，它只是一个带 .gitkeep 的普通目录，
# 这时 git submodule update 会静默什么都不做，后面 fetch 会落到本仓库 origin 上，
# 报 "couldn't find remote ref refs/tags/..."。两种形态这里都处理。
GITLINK_MODE=false
if git ls-files --stage -- "$SUBMODULE_PATH" 2>/dev/null | grep -q '^160000 '; then
	GITLINK_MODE=true
fi

if [[ "$GITLINK_MODE" == true ]]; then
	echo "[$(date '+%H:%M:%S')] Updating existing submodule at $SUBMODULE_PATH (cloning Firefox source, this can take 5-15 minutes)..."
	git submodule set-url -- "$SUBMODULE_PATH" "$FIREFOX_URL"
	git submodule sync -- "$SUBMODULE_PATH"
	git submodule update --init --depth 1 -- "$SUBMODULE_PATH"
else
	echo "[$(date '+%H:%M:%S')] $SUBMODULE_PATH is a plain directory (not a submodule gitlink), cloning $FIREFOX_URL directly..."
	rm -rf "$SUBMODULE_PATH"
	mkdir -p "$SUBMODULE_PATH"
	git -C "$SUBMODULE_PATH" init -q
	git -C "$SUBMODULE_PATH" remote add origin "$FIREFOX_URL"
fi

if ! git -C "$SUBMODULE_PATH" rev-parse --git-dir >/dev/null 2>&1; then
	echo "$SUBMODULE_PATH is not a git repository after setup."
	exit 1
fi

echo "[$(date '+%H:%M:%S')] Fetching and checking out tag $RELEASE_TAG..."
git -C "$SUBMODULE_PATH" remote set-url origin "$FIREFOX_URL"
git -C "$SUBMODULE_PATH" fetch --depth 1 origin "${TAG_REF}:${TAG_REF}"
git -C "$SUBMODULE_PATH" checkout --detach "${TAG_REF}^{commit}"
echo "[$(date '+%H:%M:%S')] Firefox source is ready."

EXPECTED_COMMIT="$(git -C "$SUBMODULE_PATH" rev-parse "${TAG_REF}^{commit}")"
HEAD_COMMIT="$(git -C "$SUBMODULE_PATH" rev-parse HEAD)"

if [[ "$HEAD_COMMIT" != "$EXPECTED_COMMIT" ]]; then
	echo "Failed to checkout the expected commit for $RELEASE_TAG."
	echo "Expected: $EXPECTED_COMMIT"
	echo "Actual:   $HEAD_COMMIT"
	exit 1
fi