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

# 2b) Expose Gecko's own document language detection to the embedder so
# Swift can request the correct source language instead of assuming English.
patch(
    root / "modules/GeckoViewTranslations.sys.mjs",
    [
        (
            """      "GeckoView:Translations:RestorePage",
""",
            """      "GeckoView:Translations:RestorePage",
      "GeckoView:Translations:GetLangTags",
""",
        ),
        (
            """      case "GeckoView:Translations:RestorePage":
""",
            """      case "GeckoView:Translations:GetLangTags": {
        try {
          const actor = this.getActor("Translations");
          Promise.resolve(actor.getLangTags()).then(
            langTags => {
              if (!langTags) {
                aCallback.onSuccess(null);
                return;
              }
              aCallback.onSuccess({
                docLangTag: langTags.docLangTag || null,
                userLangTag: langTags.userLangTag || null,
                isDocLangTagSupported: !!langTags.isDocLangTagSupported,
                htmlLangAttribute: langTags.htmlLangAttribute || null,
              });
            },
            error =>
              aCallback.onError(`Could not get language tags: ${error}`)
          );
        } catch (error) {
          aCallback.onError(`Could not get language tags: ${error}`);
        }
        break;
      }

      case "GeckoView:Translations:RestorePage":
""",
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
    (
        """  /**
   * Restore the page to the original language by doing a hard reload.
   */
  restorePage() {
    if (!this.languageState) {
      lazy.console.error(
        "Restore page requested but actor not fully initialized"
      );
      return;
    }
    TranslationsParent.telemetry().onRestorePage();

    const browser = this.#getBrowserFromContext();
    if (!browser) {
      return;
    }

    const tabState = StatePerTab.getOrCreate(browser);
    tabState.skipAutoTranslate = true;
    tabState.needsReloadBeforeTranslation = false;
    tabState.detectedLanguages = this.languageState.detectedLanguages;
    tabState.url = browser.currentURI?.spec;
    this.languageState.hasVisibleChange = false;
    this.languageState.requestedLanguagePair = null;
    this.#removeSubFrameTranslationProgressListener();

    browser.reload();
  }""",
        """  /**
   * Restore the page to the original language by restoring the translated DOM
   * in place, without reloading the document.
   */
  restorePage() {
    if (!this.languageState) {
      lazy.console.error(
        "Restore page requested but actor not fully initialized"
      );
      return;
    }
    TranslationsParent.telemetry().onRestorePage();

    const browser = this.#getBrowserFromContext();
    if (!browser) {
      return;
    }

    const tabState = StatePerTab.getOrCreate(browser);
    tabState.skipAutoTranslate = true;
    tabState.needsReloadBeforeTranslation = false;
    tabState.detectedLanguages = this.languageState.detectedLanguages;
    tabState.url = browser.currentURI?.spec;

    try {
      this.sendAsyncMessage("Translations:RestorePage", {});
    } catch (error) {
      lazy.console.error("Failed to restore top-level translations.", error);
    }
    try {
      this.#forEachSubFrameActor(actor => {
        try {
          actor.sendAsyncMessage("Translations:RestorePage", {});
          if (actor.languageState) {
            actor.languageState.hasVisibleChange = false;
            actor.languageState.requestedLanguagePair = null;
          }
        } catch (error) {
          lazy.console.error("Failed to restore sub-frame translations.", error);
        }
      });
    } catch (error) {
      lazy.console.error("Failed to enumerate sub-frame translations.", error);
    }

    this.#removeSubFrameTranslationProgressListener();
    this.languageState.hasVisibleChange = false;
    this.languageState.requestedLanguagePair = null;
    this.languageState.dispatch({ reason: "restorePage" });
  }""",
    ),
]

for old, new in reps:
    if old not in text:
        raise SystemExit(f"pattern not found in TranslationsParent.sys.mjs: {old[:160]!r}")
    text = text.replace(old, new, 1)

parent.write_text(text)
print("patched translations diagnostics OK")


# 4) Restore original page in place, without reloading the document. The stock
# restorePage() calls browser.reload(), which destroys editable state and breaks
# the translated/not-translated menu state. Keep snapshots of the original DOM
# before translations mutate it, and reverse them in TranslationsDocument.
patch(
    root / "actors/TranslationsChild.sys.mjs",
    [(
        """      case "Translations:EngineTerminated": {
        this.#translatedDoc?.handleEngineTerminated();
        return undefined;
      }""",
        """      case "Translations:EngineTerminated": {
        this.#translatedDoc?.handleEngineTerminated();
        return undefined;
      }
      case "Translations:RestorePage": {
        const translatedDoc = this.#translatedDoc;
        this.#translatedDoc = null;
        translatedDoc?.restoreOriginal();
        return undefined;
      }""",
    )],
)

doc_path = (
    root
    / "chrome/toolkit/content/global/translations/translations-document.sys.mjs"
)
doc = doc_path.read_text()

helpers = """
function __captureDomSnapshot(node) {
  if (node.nodeType === 3) {
    return { type: "text", node, data: node.data };
  }
  if (node.nodeType === 1) {
    return {
      type: "element",
      node,
      attrs: Array.from(node.attributes, attr => [attr.name, attr.value]),
      children: Array.from(node.childNodes, __captureDomSnapshot),
    };
  }
  return { type: "node", node };
}

function __restoreDomSnapshot(snapshot) {
  try {
    const node = snapshot.node;
    if (!node || Cu.isDeadWrapper(node)) {
      return;
    }
    if (snapshot.type === "text") {
      node.data = snapshot.data;
      return;
    }
    if (snapshot.type !== "element") {
      return;
    }
    for (const attr of Array.from(node.attributes)) {
      if (
        attr.name === "data-moz-translations-id" ||
        !snapshot.attrs.some(([name]) => name === attr.name)
      ) {
        node.removeAttribute(attr.name);
      }
    }
    for (const [name, value] of snapshot.attrs) {
      if (name === "data-moz-translations-id") {
        continue;
      }
      if (node.getAttribute(name) !== value) {
        node.setAttribute(name, value);
      }
    }
    if (node.hasAttribute("data-moz-translations-id")) {
      node.removeAttribute("data-moz-translations-id");
    }
    while (node.firstChild) {
      node.removeChild(node.firstChild);
    }
    for (const child of snapshot.children) {
      __restoreDomSnapshot(child);
      if (child.node && !Cu.isDeadWrapper(child.node)) {
        node.appendChild(child.node);
      }
    }
  } catch (error) {}
}

"""

marker = "export class TranslationsDocument {"
if "function __captureDomSnapshot(" not in doc:
    if marker not in doc:
        raise SystemExit("TranslationsDocument class marker not found")
    doc = doc.replace(marker, helpers + marker, 1)

reps = [
    (
        """  #sourceDocument;

  /**
   * A callback that will report that the first visible change has been made to the page.""",
        """  #sourceDocument;

  #restoreElementSnapshots = [];
  #restoreTextSnapshots = [];
  #restoreAttributeSnapshots = new Map();
  #restoreSeenNodes = new WeakSet();
  #isRestored = false;

  /**
   * A callback that will report that the first visible change has been made to the page.""",
    ),
    (
        """  #registerElementForAttributeTranslationUpdate(
    element,
    translation,
    attribute,
    translationId
  ) {
    // Add the nodes to be populated with the next translation update.""",
        """  #registerElementForAttributeTranslationUpdate(
    element,
    translation,
    attribute,
    translationId
  ) {
    if (this.#isRestored) {
      return;
    }
    // Add the nodes to be populated with the next translation update.""",
    ),
    (
        """  #registerElementForContentTranslationUpdate(
    element,
    targetNode,
    translatedContent,
    translationId
  ) {
    // Add the nodes to be populated with the next translation update.""",
        """  #registerElementForContentTranslationUpdate(
    element,
    targetNode,
    translatedContent,
    translationId
  ) {
    if (this.#isRestored) {
      return;
    }
    // Add the nodes to be populated with the next translation update.""",
    ),
    (
        """  #updateElementsWithAttributeTranslations = () => {
    this.#hasPendingUpdateAttributesCallback = false;

    let staleRequestCount = 0;""",
        """  #updateElementsWithAttributeTranslations = () => {
    this.#hasPendingUpdateAttributesCallback = false;
    if (this.#isRestored) {
      return;
    }

    let staleRequestCount = 0;""",
    ),
    (
        """        } else {
          updatedAttributeCount++;
          element.setAttribute(attribute, translation);
        }""",
        """        } else {
          updatedAttributeCount++;
          this.#captureAttributeSnapshot(element, attribute);
          element.setAttribute(attribute, translation);
        }""",
    ),
    (
        """  #updateNodesWithContentTranslations = () => {
    this.#hasPendingUpdateContentCallback = false;

    let staleRequestCount = 0;""",
        """  #updateNodesWithContentTranslations = () => {
    this.#hasPendingUpdateContentCallback = false;
    if (this.#isRestored) {
      return;
    }

    let staleRequestCount = 0;""",
    ),
    (
        """          const targetElement = asElement(targetNode);
          if (targetElement) {
            elementCount++;

            const translationsDocument = this.#domParser.parseFromSafeString(""",
        """          const targetElement = asElement(targetNode);
          if (targetElement) {
            elementCount++;
            this.#captureElementSnapshot(targetElement);

            const translationsDocument = this.#domParser.parseFromSafeString(""",
    ),
    (
        """          } else {
            textNodeCount++;

            targetNode.textContent = translatedContent;""",
        """          } else {
            textNodeCount++;
            this.#captureTextSnapshot(targetNode);

            targetNode.textContent = translatedContent;""",
    ),
    (
        """  /**
   * Remove any dangling event handlers.
   */
  destroy() {""",
        """  #markSnapshotSeen(snapshot) {
    if (!snapshot?.node) {
      return;
    }
    this.#restoreSeenNodes.add(snapshot.node);
    if (snapshot.children) {
      for (const child of snapshot.children) {
        this.#markSnapshotSeen(child);
      }
    }
  }

  #captureElementSnapshot(element) {
    if (this.#isRestored || this.#restoreSeenNodes.has(element)) {
      return;
    }
    const snapshot = __captureDomSnapshot(element);
    this.#restoreElementSnapshots.push(snapshot);
    this.#markSnapshotSeen(snapshot);
  }

  #captureTextSnapshot(node) {
    if (this.#isRestored || this.#restoreSeenNodes.has(node)) {
      return;
    }
    this.#restoreSeenNodes.add(node);
    this.#restoreTextSnapshots.push({ node, data: node.data });
  }

  #captureAttributeSnapshot(element, attribute) {
    if (this.#isRestored) {
      return;
    }
    let attrs = this.#restoreAttributeSnapshots.get(element);
    if (!attrs) {
      attrs = new Map();
      this.#restoreAttributeSnapshots.set(element, attrs);
    }
    if (!attrs.has(attribute)) {
      attrs.set(attribute, element.getAttribute(attribute));
    }
  }

  restoreOriginal() {
    if (this.#isRestored) {
      return;
    }
    this.#isRestored = true;
    try {
      this.destroy();
    } catch (error) {}

    this.#elementsThatNeedContentUpdates.clear();
    this.#elementsThatNeedAttributeUpdates.clear();
    this.#nodesWithMutatedContent.clear();
    this.#elementsWithMutatedAttributes.clear();
    this.#pendingContentTranslations.clear();
    this.#pendingAttributeTranslations.clear();
    this.#queuedIntersectionPrunableContentElements.clear();
    this.#queuedIntersectionExemptContentElements.clear();
    this.#queuedIntersectionPrunableAttributeElements.clear();
    this.#queuedIntersectionExemptAttributeElements.clear();

    for (let i = this.#restoreElementSnapshots.length - 1; i >= 0; i--) {
      __restoreDomSnapshot(this.#restoreElementSnapshots[i]);
    }
    for (const { node, data } of this.#restoreTextSnapshots) {
      try {
        if (!Cu.isDeadWrapper(node)) {
          node.data = data;
        }
      } catch (error) {}
    }
    for (const [element, attrs] of this.#restoreAttributeSnapshots) {
      try {
        if (Cu.isDeadWrapper(element)) {
          continue;
        }
        for (const [name, value] of attrs) {
          if (value === null) {
            element.removeAttribute(name);
          } else if (element.getAttribute(name) !== value) {
            element.setAttribute(name, value);
          }
        }
      } catch (error) {}
    }
    this.#restoreElementSnapshots.length = 0;
    this.#restoreTextSnapshots.length = 0;
    this.#restoreAttributeSnapshots.clear();
  }

  /**
   * Remove any dangling event handlers.
   */
  destroy() {""",
    ),
]

for old, new in reps:
    if old not in doc:
        raise SystemExit(f"pattern not found in translations-document.sys.mjs: {old[:120]!r}")
    doc = doc.replace(old, new, 1)
doc_path.write_text(doc)
print("patched translations-document in-place restore OK")

# 5) Cookie inspector: expose first-party cookies for a URL to the embedder.
# This only adds a query handler; no timers or document mutation.
patch(
    root / "modules/GeckoViewStorageController.sys.mjs",
    [(
        """    switch (aEvent) {
      case "GeckoView:ClearData": {""",
        """    switch (aEvent) {
      case "GeckoView:GetCookiesForURI": {
        try {
          const uri = Services.io.newURI(aData.uri);
          const host = uri.host.toLowerCase();
          let baseDomain = host;
          try {
            baseDomain = Services.eTLD.getBaseDomain(uri).toLowerCase();
          } catch (e) {}
          const isPrivate = !!aData.privateBrowsingId;
          const rawCookies = isPrivate
            ? Services.cookies.getCookiesWithOriginAttributes(
                JSON.stringify({ privateBrowsingId: 1 }),
                uri.host,
                /* sorted: */ true
              )
            : Services.cookies.cookies;
          const cookies = [];
          for (const cookie of rawCookies) {
            const cookieDomain = String(cookie.host || cookie.domain || "")
              .replace(/^\\./, "")
              .toLowerCase();
            if (
              !cookieDomain ||
              !(host === cookieDomain || host.endsWith("." + cookieDomain))
            ) {
              continue;
            }
            const oaPrivate = (cookie.originAttributes?.privateBrowsingId || 0) != 0;
            if (oaPrivate !== isPrivate) {
              continue;
            }
            const partition = cookie.originAttributes?.partitionKey;
            if (partition) {
              let topLevelSite = "";
              try {
                const parsed = typeof partition === "string"
                  ? JSON.parse(partition)
                  : partition;
                topLevelSite = String(parsed.topLevelSite || "");
              } catch (e) {
                topLevelSite = String(partition);
              }
              if (
                topLevelSite &&
                !topLevelSite.toLowerCase().includes(baseDomain) &&
                !topLevelSite.toLowerCase().includes(host)
              ) {
                continue;
              }
            }
            cookies.push({
              name: cookie.name || "",
              value: cookie.value || "",
              domain: cookie.host || cookie.domain || "",
              path: cookie.path || "/",
              expires: cookie.isSession ? 0 : Math.round(cookie.expiry / 1000),
              secure: !!cookie.isSecure,
              httpOnly: !!cookie.isHttpOnly,
              session: !!cookie.isSession,
              sameSite: cookie.sameSite || 0,
            });
          }
          cookies.sort((a, b) =>
            a.domain.localeCompare(b.domain) ||
            a.path.localeCompare(b.path) ||
            a.name.localeCompare(b.name)
          );
          aCallback.onSuccess({ cookies });
        } catch (error) {
          aCallback.onError(`Could not read cookies: ${error}`);
        }
        break;
      }
      case "GeckoView:ClearData": {""",
    )],
)
print("patched cookie inspector OK")

# 6) GeckoViewStartup does not listen for the new cookie query event unless it
# is listed in the GeckoViewStorageController event list. Without this entry
# the runtime query never reaches GeckoViewStorageController.onEvent and the
# embedder receives an empty result.
patch(
    root / "moz-src/mobile/shared/components/geckoview/GeckoViewStartup.sys.mjs",
    [(
        """          ged: [
            "GeckoView:ClearData",""",
        """          ged: [
            "GeckoView:ClearData",
            "GeckoView:GetCookiesForURI",""",
    )],
)
print("registered cookie inspector event OK")

