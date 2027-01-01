#!/bin/sh

set -eu

GECKO_DIST_BIN="${GECKO_DIST}/bin"
APP_BUNDLE="${TARGET_BUILD_DIR}/${WRAPPER_NAME}"
FRAMEWORKS_DIR="${APP_BUNDLE}/Frameworks"
GECKOVIEW_FW="${FRAMEWORKS_DIR}/GeckoView.framework"
GECKOVIEW_FW_FRAMEWORKS="${GECKOVIEW_FW}/Frameworks"

SIGN_IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:-}"
if [ "${CODE_SIGNING_ALLOWED:-YES}" = "NO" ] || [ -z "${SIGN_IDENTITY}" ]; then
	SIGN_IDENTITY=-
fi

DEFAULT_THEME_SRC="${SRCROOT}/../engine/firefox/toolkit/mozapps/extensions/default-theme"

mkdir -p "${FRAMEWORKS_DIR}"
mkdir -p "${GECKOVIEW_FW_FRAMEWORKS}"

# copy dylibs and XUL, then sign
cp -fL "${GECKO_DIST_BIN}/"*.dylib "${FRAMEWORKS_DIR}/"
cp -fL "${GECKO_DIST_BIN}/XUL" "${FRAMEWORKS_DIR}/XUL"

for file in "${FRAMEWORKS_DIR}/XUL" "${FRAMEWORKS_DIR}/"*.dylib; do
	if [ -f "${file}" ]; then
		codesign --force --sign "${SIGN_IDENTITY}" --preserve-metadata=identifier,entitlements "${file}"
	fi
done

# copy the rest of the files, excluding the ones we already copied and the test files
rsync -pvtrlL --delete --exclude "XUL" --exclude "*.dylib" --exclude "Test*" --exclude "test_*" --exclude "*_unittest" "${GECKO_DIST_BIN}/" "${GECKOVIEW_FW_FRAMEWORKS}"

# Enable GeckoView's built-in Firefox translations engine before Gecko starts.
# greprefs.js ships browser.translations.enable=false on iOS; setting it from
# Swift after startup is too late for already-created documents and races with
# the Translations window actor registration.
MOBILE_PREFS="${GECKOVIEW_FW_FRAMEWORKS}/defaults/pref/mobile.js"
if [ -f "${MOBILE_PREFS}" ] && ! grep -q 'browser.translations.enable' "${MOBILE_PREFS}"; then
	printf '\npref("browser.translations.enable", true);\npref("browser.translations.automaticallyPopup", false);\n' >> "${MOBILE_PREFS}"
fi

# greprefs.js is loaded as the compiled all.js defaults and still carries
# browser.translations.enable=false; rewrite it in place as well so whichever
# pref file wins the load order the translations feature starts enabled.
GREPREFS="${GECKOVIEW_FW_FRAMEWORKS}/greprefs.js"
if [ -f "${GREPREFS}" ]; then
	perl -pi -e 's/pref\("browser\.translations\.enable",\s*false\);?/pref("browser.translations.enable", true);/g' "${GREPREFS}"
	if ! grep -q 'pref("browser.translations.enable", true);' "${GREPREFS}"; then
		printf '\npref("browser.translations.enable", true);\npref("browser.translations.automaticallyPopup", false);\n' >> "${GREPREFS}"
	fi
fi

# Gecko's translations actor probes WebAssembly SIMD in the parent process
# before it even starts language detection. On this iOS port the parent process
# is interpreter-only, so that probe returns false and translations abort before
# the inference process (which does get JIT via ptrace) is ever involved. Return
# true here; the wasm engine itself runs in the inference process.
TRANSLATIONS_PARENT="${GECKOVIEW_FW_FRAMEWORKS}/actors/TranslationsParent.sys.mjs"
if [ -f "${TRANSLATIONS_PARENT}" ]; then
	perl -pi -e 's/function detectSimdSupport\(\) \{/function detectSimdSupport() { return true;/' "${TRANSLATIONS_PARENT}"
fi

# On-device diagnostics for the Gecko translations pipeline.
if [ -f "${SRCROOT}/Scripts/patch-translations-diag.py" ]; then
	python3 "${SRCROOT}/Scripts/patch-translations-diag.py" "${GECKOVIEW_FW_FRAMEWORKS}"
fi

# default theme missing error fix
mkdir -p "${GECKOVIEW_FW_FRAMEWORKS}/default-theme"
cp -RfL "${DEFAULT_THEME_SRC}/" "${GECKOVIEW_FW_FRAMEWORKS}/default-theme/"
echo "resource default-theme file:default-theme/" >> "${GECKOVIEW_FW_FRAMEWORKS}/chrome.manifest"

# sign the GeckoView.framework
codesign --force --sign "${SIGN_IDENTITY}" "${GECKOVIEW_FW}"
