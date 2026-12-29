#!/bin/sh
#
# slim-ipa.sh - shrink a built Reynard IPA/TIPA.
#
# Usage: tools/release/slim-ipa.sh <input.ipa> [output.ipa]
#
# Removes what a Chinese/English-only, consumer browser never loads:
#   - XUL debug symbols (strip -x)
#   - *.lproj folders other than en / zh-Hans / zh-Hant / Base
#   - hyphenation dictionaries other than English / Chinese
#   - spelling dictionaries other than en-US / zh
#
# NOTE: do NOT delete moz-src/ or chrome/devtools/. moz-src/ is a runtime
# resource root (moz-src:///toolkit/actors/..., .../components/search/...) that
# GeckoView actors import at runtime; deleting it breaks page loading.
#
# Run this on a TrollStore (or otherwise re-signed) build: stripping the
# Mach-O binary invalidates an App Store / ad-hoc signature.

set -eu

INPUT="${1:?usage: slim-ipa.sh <input.ipa> [output.ipa]}"
OUTPUT="${2:-${INPUT%.*}-slim.ipa}"

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
ROOT_DIR="$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)"
WORK_DIR="$ROOT_DIR/dist/slim"

# 输出路径转成绝对路径：后面会 cd 进 $WORK_DIR 再 zip
case "$OUTPUT" in
	/*) ;;
	*) OUTPUT="$(pwd)/$OUTPUT" ;;
esac

rm -rf "$WORK_DIR" "$OUTPUT"
mkdir -p "$WORK_DIR"
unzip -q "$INPUT" -d "$WORK_DIR"

APP_PATH="$(find "$WORK_DIR/Payload" -maxdepth 1 -type d -name '*.app' | head -n 1)"
if [ -z "$APP_PATH" ]; then
	echo "No .app found in $INPUT"
	exit 1
fi

FRAMEWORKS="$APP_PATH/Frameworks/GeckoView.framework/Frameworks"

# 1. Keep only the UI languages we ship.
find "$APP_PATH" -type d -name '*.lproj' | while IFS= read -r dir; do
	case "$(basename "$dir" .lproj)" in
		en|en-US|en-GB|Base|zh-Hans|zh-Hant) ;;
		*) rm -rf "$dir" ;;
	esac
done

# 2. Hyphenation: English + Chinese only.
if [ -d "$FRAMEWORKS/hyphenation" ]; then
	find "$FRAMEWORKS/hyphenation" -type f -name 'hyph_*.hyf' | while IFS= read -r file; do
		case "$(basename "$file")" in
			hyph_en*|hyph_zh*) ;;
			*) rm -f "$file" ;;
		esac
	done
fi

# 3. Spell-checker dictionaries: English + Chinese only.
if [ -d "$FRAMEWORKS/dictionaries" ]; then
	find "$FRAMEWORKS/dictionaries" -type f | while IFS= read -r file; do
		case "$(basename "$file")" in
			en-US*|zh_CN*|zh_TW*) ;;
			*) rm -f "$file" ;;
		esac
	done
fi

# 4. Developer-only chrome: devtools (inspector / debugger UI backing the
#    remote-debugging preference) and marionette (chrome/remote). Regular
#    browsing never loads them. Their manifests stay so chrome registration
#    does not error out.
for dir in \
	"$FRAMEWORKS/chrome/devtools" \
	"$FRAMEWORKS/chrome/devtools-startup" \
	"$FRAMEWORKS/chrome/remote"; do
	rm -rf "$dir"
done

# 5. Command-line helper binaries that a consumer browser never runs.
for bin in xpcshell certutil pk12util pingsender plugin-container \
	dependentlibs.list.gtest EventArtifactDefinitions.json \
	ScalarArtifactDefinitions.json; do
	rm -f "$FRAMEWORKS/$bin"
done

# 6. Strip XUL's 1M+ symbols.
XUL="$APP_PATH/Frameworks/XUL"
if [ -f "$XUL" ]; then
	xcrun strip -x "$XUL" 2>/dev/null || strip -x "$XUL" 2>/dev/null || echo "warning: strip failed for XUL"
fi

cd "$WORK_DIR"
zip -q -9 -r "$OUTPUT" Payload -x "._*" -x ".DS_Store" -x "__MACOSX/*"

echo "Wrote $OUTPUT"
ls -lh "$OUTPUT"
