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

# 7) GeckoView:SetDefaultPrefs routed every number through setIntPref, so float
# prefs passed from Swift (apz.fling_friction, apz.fling_min_velocity_threshold,
# etc.) were truncated or rejected. Gecko stores float prefs as string prefs
# (nsIPrefBranch has no setFloatPref; getFloatPref parses the string), so write
# non-integer numbers with setStringPref(name, String(value)).
patch(
    root / "moz-src/mobile/shared/components/geckoview/GeckoViewStartup.sys.mjs",
    [(
        """              case "number":
                prefs.setIntPref(name, value);
                break;""",
        """              case "number":
                if (Number.isInteger(value)) {
                  prefs.setIntPref(name, value);
                } else {
                  prefs.setStringPref(name, String(value));
                }
                break;""",
    )],
)
print("patched float default prefs OK")

# 8) Let the GeckoViewContent child actor observe DOMContentLoaded so tap
# feedback can be installed as soon as the document exists instead of waiting
# for the window load event.
patch(
    root / "chrome/geckoview/content/geckoview.js",
    [(
        """              events: {
                mozcaretstatechanged: { capture: true, mozSystemGroup: true },
                pageshow: { mozSystemGroup: true },
              },""",
        """              events: {
                DOMContentLoaded: { mozSystemGroup: true },
                mozcaretstatechanged: { capture: true, mozSystemGroup: true },
                pageshow: { mozSystemGroup: true },
              },""",
    )],
)
print("registered DOMContentLoaded for GeckoViewContent child OK")

# 9) Native-style tap highlight. Gecko on iOS has no compositor tap highlight
# and pages do not get WebKit's automatic link/button dimming, so taps feel
# like they did nothing until navigation completes. Install a pointer-events:
# none overlay in the content process that paints the tapped control's box for
# as long as a finger rests on it (and removes it as soon as the gesture turns
# into a scroll, or after a long-press timeout). It never prevents default or
# stops propagation, so clicks and scrolling are untouched.
patch(
    root / "actors/GeckoViewContentChild.sys.mjs",
    [(
        """  // eslint-disable-next-line complexity
  handleEvent(aEvent) {""",
        """  installTapFeedback() {
    const win = this.contentWindow;
    if (!win) {
      return;
    }
    let doc;
    try {
      doc = win.document;
    } catch (e) {
      return;
    }
    if (!doc || !doc.documentElement) {
      return;
    }
    const HOST_ID = "__reynard_native_tap_feedback__";
    if (doc.getElementById(HOST_ID)) {
      return;
    }

    const INTERACTIVE_SELECTOR = [
      "a[href]",
      "area[href]",
      "button",
      "summary",
      "label",
      "select",
      "input[type='button']",
      "input[type='submit']",
      "input[type='reset']",
      "input[type='checkbox']",
      "input[type='radio']",
      "input[type='image']",
      "[role='button']",
      "[role='link']",
      "[role='tab']",
      "[role='menuitem']",
      "[role='option']",
      "[onclick]",
    ].join(",");

    const host = doc.createElement("div");
    host.id = HOST_ID;
    host.setAttribute("aria-hidden", "true");
    const hostProperties = [
      ["all", "initial"],
      ["position", "fixed"],
      ["left", "0"],
      ["top", "0"],
      ["width", "100%"],
      ["height", "100%"],
      ["margin", "0"],
      ["padding", "0"],
      ["border", "0"],
      ["background", "transparent"],
      ["opacity", "1"],
      ["visibility", "visible"],
      ["pointer-events", "none"],
      ["z-index", "2147483647"],
      ["overflow", "hidden"],
      ["transform", "none"],
      ["transition", "none"],
      ["animation", "none"],
      ["filter", "none"],
    ];
    for (const [name, value] of hostProperties) {
      host.style.setProperty(name, value, "important");
    }

    let boxRoot = host;
    try {
      boxRoot = host.attachShadow({ mode: "closed" });
    } catch (e) {}

    const boxes = [];
    for (let i = 0; i < 8; i++) {
      const box = doc.createElement("div");
      const boxProperties = [
        ["position", "fixed"],
        ["display", "none"],
        ["box-sizing", "border-box"],
        ["margin", "0"],
        ["padding", "0"],
        ["border", "0"],
        ["pointer-events", "none"],
        ["z-index", "2147483647"],
        ["transform", "none"],
        ["opacity", "1"],
        ["transition", "none"],
        ["animation", "none"],
        ["filter", "none"],
        ["box-shadow", "none"],
        ["outline", "none"],
      ];
      for (const [name, value] of boxProperties) {
        box.style.setProperty(name, value, "important");
      }
      boxRoot.appendChild(box);
      boxes.push(box);
    }

    const highlightColor = () => {
      try {
        if (
          win.matchMedia &&
          win.matchMedia("(prefers-color-scheme: dark)").matches
        ) {
          return "rgba(255, 255, 255, 0.22)";
        }
      } catch (e) {}
      return "rgba(0, 0, 0, 0.16)";
    };

    let activePointerId = null;
    let startX = 0;
    let startY = 0;
    let hideTimer = 0;

    const hide = () => {
      activePointerId = null;
      if (hideTimer) {
        win.clearTimeout(hideTimer);
        hideTimer = 0;
      }
      for (const box of boxes) {
        box.style.setProperty("display", "none", "important");
      }
    };

    const findInteractive = target => {
      let node = target;
      if (!node) {
        return null;
      }
      if (node.nodeType !== 1) {
        node = node.parentElement;
      }
      if (!node || !node.closest) {
        return null;
      }
      let el = null;
      try {
        el = node.closest(INTERACTIVE_SELECTOR);
      } catch (e) {
        return null;
      }
      if (!el || el === doc.documentElement || el === doc.body) {
        return null;
      }
      if (el.disabled || el.getAttribute("aria-disabled") === "true") {
        return null;
      }
      return el;
    };

    const collectRects = el => {
      const rects = [];
      const add = r => {
        if (r && r.width >= 2 && r.height >= 2) {
          rects.push(r);
        }
      };
      let display = "";
      try {
        display = win.getComputedStyle(el).display;
      } catch (e) {}
      if (display === "inline" || display === "contents") {
        let list = null;
        try {
          list = el.getClientRects();
        } catch (e) {}
        if (list) {
          for (let i = 0; i < list.length; i++) {
            add(list[i]);
          }
        }
      }
      if (!rects.length) {
        let r = null;
        try {
          r = el.getBoundingClientRect();
        } catch (e) {}
        add(r);
      }
      return rects.slice(0, boxes.length);
    };

    const show = el => {
      const rects = collectRects(el);
      if (!rects.length) {
        return;
      }
      let radius = "5px";
      try {
        const computedRadius = win.getComputedStyle(el).borderTopLeftRadius;
        if (computedRadius && computedRadius !== "0px") {
          radius = computedRadius;
        }
      } catch (e) {}
      const color = highlightColor();
      for (let i = 0; i < boxes.length; i++) {
        const style = boxes[i].style;
        if (i >= rects.length) {
          style.setProperty("display", "none", "important");
          continue;
        }
        const r = rects[i];
        style.setProperty("left", r.left + "px", "important");
        style.setProperty("top", r.top + "px", "important");
        style.setProperty("width", Math.max(0, r.width) + "px", "important");
        style.setProperty("height", Math.max(0, r.height) + "px", "important");
        style.setProperty("border-radius", i === 0 ? radius : "4px", "important");
        style.setProperty("background-color", color, "important");
        style.setProperty("display", "block", "important");
      }
    };

    const onPointerDown = ev => {
      if (ev.pointerType === "mouse" && ev.button !== 0) {
        return;
      }
      if (typeof ev.button === "number" && ev.button !== 0) {
        return;
      }
      hide();
      const el = findInteractive(ev.target);
      if (!el) {
        return;
      }
      activePointerId = ev.pointerId;
      startX = ev.clientX;
      startY = ev.clientY;
      show(el);
      hideTimer = win.setTimeout(hide, 500);
    };

    const onPointerMove = ev => {
      if (activePointerId === null || ev.pointerId !== activePointerId) {
        return;
      }
      if (
        Math.abs(ev.clientX - startX) > 8 ||
        Math.abs(ev.clientY - startY) > 8
      ) {
        hide();
      }
    };

    const onPointerEnd = ev => {
      if (ev.pointerId === activePointerId) {
        hide();
      }
    };

    const onVisibilityChange = () => {
      if (doc.hidden) {
        hide();
      }
    };

    const passiveCapture = { capture: true, passive: true };
    win.addEventListener("pointerdown", onPointerDown, passiveCapture);
    win.addEventListener("pointermove", onPointerMove, passiveCapture);
    win.addEventListener("pointerup", onPointerEnd, passiveCapture);
    win.addEventListener("pointercancel", onPointerEnd, passiveCapture);
    win.addEventListener("scroll", hide, passiveCapture);
    win.addEventListener("blur", hide);
    win.addEventListener("contextmenu", hide, passiveCapture);
    doc.addEventListener("visibilitychange", onVisibilityChange);

    doc.documentElement.appendChild(host);
  }

  // eslint-disable-next-line complexity
  handleEvent(aEvent) {""",
    ), (
        """      case "pageshow": {
        this.receivedPageShow();
        break;
      }""",
        """      case "DOMContentLoaded":
        this.installTapFeedback();
        break;

      case "pageshow": {
        this.receivedPageShow();
        this.installTapFeedback();
        break;
      }""",
    )],
)
print("patched native tap feedback OK")
# 10) AccessibleCaret magnifier coordinates. Gecko's mozcaretstatechanged
# event already carries the touch point in root-frame (document layout) CSS
# pixels, which toTopLevelWidgetRect converts to widget device pixels. Avoid
# the stock _getBetterMagnifierPoint(), whose getClientRects() values are in
# viewport space and drift when the page is scrolled.
patch(
    root / "actors/SelectionActionDelegateChild.sys.mjs",
    [(
        """  _getDefaultMagnifierPoint(aEvent) {
    const win = aEvent.target.documentGlobal || aEvent.target;
    const rect = win.windowUtils.toScreenRect(
      aEvent.clientX,
      aEvent.clientY - this._accessiblecaretHeight,
      0,
      0
    );
    return { x: rect.left, y: rect.top };
  }""",
        """  _getDefaultMagnifierPoint(aEvent) {
    const win = aEvent.target.documentGlobal || aEvent.target;
    const rect = win.windowUtils.toTopLevelWidgetRect(
      aEvent.clientX,
      aEvent.clientY,
      1,
      1
    );
    return { x: rect.left, y: rect.top };
  }""",
    ), (
        """      const screenPoint = this._getBetterMagnifierPoint(aEvent);""",
        """      const screenPoint = this._getDefaultMagnifierPoint(aEvent);""",
    )],
)
print("patched selection magnifier coordinates OK")

# 11) Keep the page-level handle drag fallback in sync with the app loupe:
# when Gecko's own caret press is not consumed and the page touch handler drags
# the DOM selection, still report the finger position so the magnifier shows
# and hides with the drag.
patch(
    root / "actors/SelectionActionDelegateChild.sys.mjs",
    [(
        """        drag = {
          kind,
          touchId: t.identifier,
          fixedNode:
            kind === "start"
              ? info.range.endContainer
              : info.range.startContainer,
          fixedOffset:
            kind === "start"
              ? info.range.endOffset
              : info.range.startOffset,
        };
        try {
          ev.preventDefault();""",
        """        drag = {
          kind,
          touchId: t.identifier,
          fixedNode:
            kind === "start"
              ? info.range.endContainer
              : info.range.startContainer,
          fixedOffset:
            kind === "start"
              ? info.range.endOffset
              : info.range.startOffset,
        };
        try {
          const magRect = win.windowUtils.toTopLevelWidgetRect(
            t.clientX + win.scrollX,
            t.clientY + win.scrollY,
            1,
            1
          );
          this.sendAsyncMessage("GeckoView:ShowMagnifier", {
            screenPoint: { x: magRect.left, y: magRect.top },
          });
        } catch (e) {}
        try {
          ev.preventDefault();""",
    ), (
        """        if (!touch) {
          return;
        }
        ev.preventDefault();""",
        """        if (!touch) {
          return;
        }
        try {
          const magRect = win.windowUtils.toTopLevelWidgetRect(
            touch.clientX + win.scrollX,
            touch.clientY + win.scrollY,
            1,
            1
          );
          this.sendAsyncMessage("GeckoView:ShowMagnifier", {
            screenPoint: { x: magRect.left, y: magRect.top },
          });
        } catch (e) {}
        ev.preventDefault();""",
    ), (
        """    const onEnd = () => {
      drag = null;
    };""",
        """    const onEnd = () => {
      if (drag) {
        try {
          this.sendAsyncMessage("GeckoView:HideMagnifier");
        } catch (e) {}
      }
      drag = null;
    };""",
    )],
)
print("patched page fallback magnifier forwarding OK")

# 12) iOS text selection handle geometry. The stock patch made #text-overlay
# the stem hit target and #image only a 28px knob box, so touching the vertical
# stem did not count as a press on CaretImage and could not start a drag.
# Mirror the system/Alook handles (start knob above the line, end knob below)
# and paint the entire stem + knob inside #image so the whole visible handle is
# Gecko's CaretImage hit rect.
reynard_accessiblecaret_css = r"""/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at http://mozilla.org/MPL/2.0/. */

:host {
  /* Add transition effect to make caret size changing smoother. */
  transition-property: width, height, margin-left;
  position: absolute;
  z-index: 2147483647;
  overflow: visible;
  --accessiblecaret-color: #0077e0;
  --accessiblecaret-knob-size: 11px;
  --accessiblecaret-hit-width: 34px;
  --accessiblecaret-stem-width: 2px;
}

:host(.none) {
  display: none;
}

:host(.hidden) {
  visibility: hidden;
}

#image,
#text-overlay {
  /* Override this property in moz-custom-content-container to make dummy
   * touch listener work. */
  pointer-events: auto;
}

/* The host's height is driven by #text-overlay's inline line-height. Keep it
 * transparent and non-interactive: the whole visible handle (stem + knob) is
 * painted and hit-tested by #image below. */
#text-overlay {
  width: 100%;
  position: relative;
  background: none;
  pointer-events: none;
}

/* #image spans the entire visible handle, not just the knob. Gecko's
 * AccessibleCaret::Contains(CaretImage) hit-tests this element's layout rect,
 * so touching anywhere on the vertical stem or the knob starts a drag. */
#image {
  position: absolute;
  left: calc(50% - var(--accessiblecaret-hit-width) / 2);
  width: var(--accessiblecaret-hit-width) !important;
  background-repeat: no-repeat;
  background-color: transparent;
  top: 0;
  height: calc(100% + var(--accessiblecaret-knob-size)) !important;
  background-image:
    linear-gradient(var(--accessiblecaret-color), var(--accessiblecaret-color)),
    radial-gradient(
      circle closest-side at center,
      var(--accessiblecaret-color) 0%,
      var(--accessiblecaret-color) 96%,
      transparent 100%
    );
  background-size:
    var(--accessiblecaret-stem-width) calc(100% - var(--accessiblecaret-knob-size)),
    var(--accessiblecaret-knob-size) var(--accessiblecaret-knob-size);
  background-position:
    center top,
    center bottom;
}

/* Start handle: knob sits above the selected line, stem runs down through
 * the line. Matches the system/Alook grabber geometry. */
:host(.left) > #image {
  top: calc(-1 * var(--accessiblecaret-knob-size));
  height: calc(100% + var(--accessiblecaret-knob-size)) !important;
  background-image:
    radial-gradient(
      circle closest-side at center,
      var(--accessiblecaret-color) 0%,
      var(--accessiblecaret-color) 96%,
      transparent 100%
    ),
    linear-gradient(var(--accessiblecaret-color), var(--accessiblecaret-color));
  background-size:
    var(--accessiblecaret-knob-size) var(--accessiblecaret-knob-size),
    var(--accessiblecaret-stem-width) calc(100% - var(--accessiblecaret-knob-size));
  background-position:
    center top,
    center bottom;
}

/* End handle: stem runs through the line and the knob hangs below it. */
:host(.right) > #image {
  top: 0;
  height: calc(100% + var(--accessiblecaret-knob-size)) !important;
  background-image:
    linear-gradient(var(--accessiblecaret-color), var(--accessiblecaret-color)),
    radial-gradient(
      circle closest-side at center,
      var(--accessiblecaret-color) 0%,
      var(--accessiblecaret-color) 96%,
      transparent 100%
    );
  background-size:
    var(--accessiblecaret-stem-width) calc(100% - var(--accessiblecaret-knob-size)),
    var(--accessiblecaret-knob-size) var(--accessiblecaret-knob-size);
  background-position:
    center top,
    center bottom;
}

/* Editing hosts use UIKit's native selection handles. */
:host(.hidden-for-native-selection) {
  opacity: 0;
}

:host(.hidden-for-native-selection) > #image,
:host(.hidden-for-native-selection) > #text-overlay {
  width: 0 !important;
  height: 0 !important;
  margin: 0 !important;
  padding: 0 !important;
  opacity: 0;
}
"""
caret_css_path = root / "chrome/toolkit/res/accessiblecaret.css"
if not caret_css_path.exists():
    raise SystemExit("accessiblecaret.css not found in Gecko framework")
caret_css_path.write_text(reynard_accessiblecaret_css)
print("patched accessible caret handle geometry and full-handle hit target OK")
