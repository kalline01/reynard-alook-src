//
//  RuntimePreferences.swift
//  Reynard
//
//  Created by Minh Ton on 30/8/26.
//

import Darwin
import GeckoView

enum RuntimePreferences {
    private static var isApplied = false
    
    static func apply() {
        guard !isApplied else {
            return
        }
        isApplied = true
        
        // Firefox full-page translations engine (toolkit/components/translations).
        // GeckoView ports set this in geckoview-prefs.js; the iOS port keeps
        // browser/translations disabled in greprefs.js, so enable it here.
        GeckoRuntime.setDefaultPrefs([
            "browser.translations.enable": true,
            "browser.translations.automaticallyPopup": false
        ])
        
        // On sites with heavy graphics, the GPU process would crash
        // multiple times during user interactions on the iPad Air 2.
        // I originally thought this is due to OOM, but it turns out
        // to be an AGXGLDriver crash caused by by PBO uploads.
        
        // I'm not entirely sure why this happens or if it is related
        // to bug 1773128 on Android (as the iPad Air 2 uses a PowerVR
        // GX6850 GPU which belongs to the same Series6* as in the bug)
        // or not, but disabling PBO uploads seems to fix the issue.
        
        // TODO: The Apple A8 also uses the same Series6* GPU, but I don't
        // have a device to see if the issue also happens there.
        
        // Therefore I'll just disable PBO uploads for A8X for now.
        // batched-texture-uploads is also enabled to prevent texture
        // corruption when PBO uploads are disabled on the device.
        var systemInfo = utsname()
        uname(&systemInfo)
        let hardware = withUnsafePointer(to: &systemInfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(cString: $0)
            }
        }
        
        if hardware == "iPad5,3" || hardware == "iPad5,4" {
            GeckoRuntime.setDefaultPrefs([
                "gfx.webrender.pbo-uploads": false,
                "gfx.webrender.batched-texture-uploads": true
            ])
        }
        
        // Disable mobile viewport on iPad
        if UIDevice.current.userInterfaceIdiom == .pad {
            GeckoRuntime.setDefaultPrefs([
                "dom.meta-viewport.enabled": false
            ])
        }
        
        // Scrolling feel. On iOS, touch flings are driven by Gecko's
        // DesktopFlingPhysics: velocity *= (1 - friction)^ms, so a friction of
        // 0.002 is the same 0.998 per-millisecond deceleration rate as
        // UIScrollView. The stock 0.5 parent-px/ms minimum fling velocity drops
        // gentle flicks without any inertia; lower it so short swipes coast.
        // MSD smooth scrolling only affects programmatic smooth scrolls such as
        // tapping the status bar to return to the top.
        GeckoRuntime.setDefaultPrefs([
            "general.smoothScroll.msdPhysics.enabled": true,
            "general.smoothScroll.msdPhysics.slowdownMinDeltaRatio": 1.3,
            "apz.overscroll.enabled": true,
            "apz.fling_friction": 0.002,
            "apz.fling_min_velocity_threshold": 0.1,
            "apz.fling_stopped_threshold": 0.01
        ])
        
        // Page text selection is handled by UIKit's native UITextInteraction
        // (the same path WKWebView/Alook uses for native grabbers and loupe).
        // Disable Gecko AccessibleCaret so its compiled-in grabbers do not
        // consume touches or overlap UIKit's handles.
        GeckoRuntime.setDefaultPrefs([
            "layout.accessiblecaret.enabled": false,
            "layout.accessiblecaret.enabled_on_touch": false,
            "layout.accessiblecaret.magnifier.enabled": false
        ])
        
        // Startup / network / animation overhead reductions
        GeckoRuntime.setDefaultPrefs([
            "toolkit.telemetry.enabled": false,
            "toolkit.telemetry.archive.enabled": false,
            "datareporting.healthreport.uploadEnabled": false,
            "datareporting.policy.dataSubmissionEnabled": false,
            "browser.ping-centre.telemetry": false,
            "network.predictor.enabled": false,
            "network.dns.disablePrefetch": true,
            "toolkit.cosmeticAnimations.enabled": false,
            // Keep decoded image memory bounded on iOS.
            "image.cache.size": 33554432
        ])
        
        // Website appearance settings
        WebsiteAppearancePolicyController.applyForceDarkMode()
        WebsiteAppearancePolicyController.applyBlockImages()
        
        // Native full-screen video player
        GeckoRuntime.setDefaultPrefs([
            "widget.uikit.video.native_player": Prefs.VideoSettings.nativeFullScreenPlayer
        ])
        
        // HTTPS-only mode
        HTTPSOnlyModePolicyController.applyHTTPSOnlyMode()
        
        // DNS over HTTPS
        DNSOverHTTPSPolicyController.applyDNSOverHTTPS()
        
        // Tracking Protection
        TrackingProtectionPolicyController.applyEnhancedTrackingProtection()
        TrackingProtectionPolicyController.applyGlobalPrivacyControl()
        
        // Remote Debugging
        RemoteDebuggingSettingController.applyRemoteDebugging()
    }
}
