#!/usr/bin/env python3
"""Inject lightweight on-device diagnostics into the bundled Gecko JS for the
GeckoView translations feature. Used only for the diagnostic build."""

import pathlib
import sys

root = pathlib.Path(sys.argv[1])


def patch(path, replacements):
    text = path.read_text()
    for old, new in replacements:
        if old not in text:
            raise SystemExit(f"pattern not found in {path.name}: {old[:120]!r}")
        text = text.replace(old, new, 1)
    path.write_text(text)


# 1) GeckoViewNavigation: report whether onLocationChange is seen, and what the
# browsing context / embedder element / Translations actor look like.
patch(
    root / "modules/GeckoViewNavigation.sys.mjs",
    [(
        """    lazy.TranslationsParent.onLocationChange(
      this.window,
      aLocationURI,
      aWebProgress
    );""",
        """    try {
      let __extra = "";
      try {
        const __bc = aWebProgress?.browsingContext;
        const __emb = __bc?.embedderElement;
        let __actor = false;
        try {
          __actor = !!__bc?.currentWindowGlobal?.getActor("Translations");
        } catch (e) {
          __extra += " actorErr=" + e;
        }
        __extra += " bc=" + !!__bc + " emb=" + !!__emb + " actor=" + __actor;
      } catch (e) {
        __extra += " dbgErr=" + e;
      }
      this.eventDispatcher.sendRequest("GeckoView:Translations:Debug", {
        stage: "nav:onLocationChange",
        detail:
          String(aLocationURI?.spec || "") +
          " pref=" +
          Services.prefs.getBoolPref("browser.translations.enable", false) +
          __extra,
      });
    } catch (e) {}
    lazy.TranslationsParent.onLocationChange(
      this.window,
      aLocationURI,
      aWebProgress
    );""",
    )],
)

# 2) GeckoViewTranslations: bridge debug events and confirm onEnable/StateChange.
patch(
    root / "modules/GeckoViewTranslations.sys.mjs",
    [
        (
            """  onEnable() {
    debug`onEnable`;
    this.window.addEventListener("TranslationsParent:OfferTranslation", this);
    this.window.addEventListener("TranslationsParent:LanguageState", this);
  }

  onDisable() {
    debug`onDisable`;
    this.window.removeEventListener(
      "TranslationsParent:OfferTranslation",
      this
    );
    this.window.removeEventListener("TranslationsParent:LanguageState", this);
  }""",
            """  onEnable() {
    debug`onEnable`;
    this.window.addEventListener("TranslationsParent:OfferTranslation", this);
    this.window.addEventListener("TranslationsParent:LanguageState", this);
    this.window.addEventListener("TranslationsParent:Debug", this);
    this.eventDispatcher.sendRequest("GeckoView:Translations:Debug", {
      stage: "module:onEnable",
      detail: "GeckoViewTranslations enabled",
    });
  }

  onDisable() {
    debug`onDisable`;
    this.window.removeEventListener(
      "TranslationsParent:OfferTranslation",
      this
    );
    this.window.removeEventListener("TranslationsParent:LanguageState", this);
    this.window.removeEventListener("TranslationsParent:Debug", this);
  }""",
        ),
        (
            """      case "TranslationsParent:LanguageState": {
        const {""",
            """      case "TranslationsParent:Debug":
        this.eventDispatcher.sendRequest("GeckoView:Translations:Debug", {
          stage: String(aEvent.detail?.stage || "parent:debug"),
          detail: String(aEvent.detail?.detail || ""),
        });
        break;
      case "TranslationsParent:LanguageState": {
        this.eventDispatcher.sendRequest("GeckoView:Translations:Debug", {
          stage: "module:LanguageState",
          detail: "doc=" + JSON.stringify(aEvent.detail?.actor?.languageState?.detectedLanguages),
        });
        const {""",
        ),
    ],
)

# 3) TranslationsParent: trace each decision point in the language detection
# pipeline. A helper is appended to the module and called from key methods.
parent = root / "actors/TranslationsParent.sys.mjs"
text = parent.read_text()

helper = """

function __dbg(browser, stage, detail = "") {
  try {
    if (!browser) {
      return;
    }
    const g = browser.documentGlobal;
    if (!g) {
      return;
    }
    browser.dispatchEvent(
      new g.CustomEvent("TranslationsParent:Debug", {
        bubbles: true,
        detail: { stage, detail: String(detail) },
      })
    );
  } catch (e) {}
}
"""
if "function __dbg(" not in text:
    text += helper

reps = [
    (
        """  static onLocationChange(_window, _locationURI, webProgress, _flags) {
    if (!TranslationsParent.AIFeature.isEnabled) {
      // The pref isn't enabled, so don't attempt to get the actor.
      return;
    }

    const browser = webProgress.browsingContext.embedderElement;
    if (!browser) {
      return;
    }""",
        """  static onLocationChange(_window, _locationURI, webProgress, _flags) {
    const __enabled = TranslationsParent.AIFeature.isEnabled;
    try {
      const __b0 = webProgress?.browsingContext?.embedderElement;
      __dbg(
        __b0,
        "parent:onLocationChange",
        "enabled=" + __enabled + " browser=" + !!__b0
      );
    } catch (e) {}
    if (!__enabled) {
      return;
    }

    const browser = webProgress.browsingContext.embedderElement;
    if (!browser) {
      return;
    }""",
    ),
    (
        """    let actor;
    try {
      actor =
        browser.browsingContext.currentWindowGlobal.getActor("Translations");
    } catch {
      // The actor may not be supported on this page, which throws an error.
    }

    if (actor) {""",
        """    let actor;
    try {
      actor =
        browser.browsingContext.currentWindowGlobal.getActor("Translations");
    } catch (error) {
      __dbg(browser, "parent:onLocationChange:getActor:error", String(error));
    }
    __dbg(browser, "parent:onLocationChange:actor", "found=" + !!actor);

    if (actor) {""",
    ),
    (
        """  actorCreated() {
    const browser = this.browsingContext?.top?.embedderElement;
    if (!browser) {
      lazy.console.warn("Actor created for invalid browser element");
      return;
    }""",
        """  actorCreated() {
    const browser = this.browsingContext?.top?.embedderElement;
    if (!browser) {
      lazy.console.warn("Actor created for invalid browser element");
      return;
    }
    __dbg(
      browser,
      "parent:actorCreated",
      "top=" + this.isTopLevelActor() + " url=" + (browser.currentURI?.spec || "")
    );""",
    ),
    (
        """    this.languageState = new TranslationsLanguageState(this, detectedLanguages);

    this.#boundObserve = this.#observe.bind(this);""",
        """    this.languageState = new TranslationsLanguageState(this, detectedLanguages);
    __dbg(browser, "parent:actorCreated:top", "url=" + (browser.currentURI?.spec || ""));

    this.#boundObserve = this.#observe.bind(this);""",
    ),
    (
        """    const browser = this.#getBrowserFromContext();
    if (!browser) {
      return;
    }

    const langTags = await this.getLangTags().catch(error => {
      lazy.console.warn("Failed to get the language tags.", error);
    });
    if (this.#isDestroyed || !langTags) {
      return;
    }

    this.languageState.detectedLanguages = langTags;""",
        """    const browser = this.#getBrowserFromContext();
    if (!browser) {
      return;
    }
    __dbg(browser, "parent:handleEnabled:start", "top=" + this.isTopLevelActor());

    const langTags = await this.getLangTags().catch(error => {
      lazy.console.warn("Failed to get the language tags.", error);
      __dbg(browser, "parent:getLangTags:error", String(error));
    });
    __dbg(browser, "parent:handleEnabled:langTags", JSON.stringify(langTags));
    if (this.#isDestroyed || !langTags) {
      return;
    }

    this.languageState.detectedLanguages = langTags;""",
    ),
    (
        """  async getLangTags() {
    const browser = this.#getBrowserFromContext();
    if (
      !browser ||
      TranslationsParent.isFullPageTranslationsRestrictedForPage(browser)
    ) {
      return null;
    }""",
        """  async getLangTags() {
    const browser = this.#getBrowserFromContext();
    try {
      __dbg(
        browser,
        "parent:getLangTags:start",
        "browser=" +
          !!browser +
          " restricted=" +
          (browser
            ? TranslationsParent.isFullPageTranslationsRestrictedForPage(browser)
            : "nobrowser") +
          " url=" +
          (browser?.currentURI?.spec || "")
      );
    } catch (e) {}
    if (
      !browser ||
      TranslationsParent.isFullPageTranslationsRestrictedForPage(browser)
    ) {
      return null;
    }""",
    ),
    (
        """  async #createLangTags() {
    if (!TranslationsParent.getIsTranslationsEngineSupported()) {
      return null;
    }

    const metadataPromise = this.#requestDocumentLanguageMetadata();
    const languagePairs = await TranslationsParent.getNonPivotLanguagePairs();
    const metadata = await metadataPromise;
    if (this.#isDestroyed || !metadata) {
      return null;
    }""",
        """  async #createLangTags() {
    const __b = this.#getBrowserFromContext();
    const __supported = TranslationsParent.getIsTranslationsEngineSupported();
    __dbg(__b, "parent:createLangTags:start", "engine=" + __supported);
    if (!__supported) {
      return null;
    }

    const metadataPromise = this.#requestDocumentLanguageMetadata();
    let languagePairs = [];
    try {
      languagePairs = await TranslationsParent.getNonPivotLanguagePairs();
    } catch (error) {
      __dbg(__b, "parent:createLangTags:pairs:error", String(error));
    }
    let metadata = null;
    try {
      metadata = await metadataPromise;
    } catch (error) {
      __dbg(__b, "parent:createLangTags:metadata:error", String(error));
    }
    __dbg(
      __b,
      "parent:createLangTags:metadata",
      metadata
        ? "len=" +
          (metadata.textSample?.length ?? "null") +
          " htmlLang=" +
          metadata.htmlLangAttribute
        : "null"
    );
    if (this.#isDestroyed || !metadata) {
      return null;
    }""",
    ),
    (
        """    try {
      const metadata = await windowGlobal.requestDocumentLanguageMetadata({
        textSampleMinCodeUnits: TranslationsParent.#TEXT_SAMPLE_MIN_CODE_UNITS,
        textSampleTargetCodeUnits:
          TranslationsParent.#TEXT_SAMPLE_TARGET_CODE_UNITS,
      });""",
        """    try {
      __dbg(
        this.#getBrowserFromContext(),
        "parent:requestMetadata:before",
        "hasWindowGlobal=" + !!windowGlobal
      );
      const metadata = await windowGlobal.requestDocumentLanguageMetadata({
        textSampleMinCodeUnits: TranslationsParent.#TEXT_SAMPLE_MIN_CODE_UNITS,
        textSampleTargetCodeUnits:
          TranslationsParent.#TEXT_SAMPLE_TARGET_CODE_UNITS,
      });
      __dbg(
        this.#getBrowserFromContext(),
        "parent:requestMetadata:after",
        metadata ? "len=" + (metadata.textSample?.length ?? "null") : "null"
      );""",
    ),
    (
        """    } catch (error) {
      lazy.console.warn("Unable to request document-language metadata.", error);
      return null;
    }""",
        """    } catch (error) {
      lazy.console.warn("Unable to request document-language metadata.", error);
      __dbg(
        this.#getBrowserFromContext(),
        "parent:requestMetadata:error",
        String(error)
      );
      return null;
    }""",
    ),
    (
        """    const tabBrowser = browser.getTabBrowser();
    const findBar = tabBrowser.getCachedFindBar();
    return findBar ? !findBar.hidden : false;
  }""",
        """    const tabBrowser = browser.getTabBrowser();
    if (!tabBrowser || typeof tabBrowser.getCachedFindBar !== "function") {
      // GeckoView has no tab browser / find bar. Without this guard,
      // #startDocumentTranslation() throws before the translation port is
      // created: "can't access property getCachedFindBar, tabBrowser is null".
      return false;
    }
    const findBar = tabBrowser.getCachedFindBar();
    return findBar ? !findBar.hidden : false;
  }""",
    ),
]

for old, new in reps:
    if old not in text:
        raise SystemExit(f"pattern not found in TranslationsParent.sys.mjs: {old[:160]!r}")
    text = text.replace(old, new, 1)

parent.write_text(text)
print("patched translations diagnostics OK")
