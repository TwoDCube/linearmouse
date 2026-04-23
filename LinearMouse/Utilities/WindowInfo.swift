// MIT License
// Copyright (c) 2021-2026 LinearMouse

import CoreGraphics
import Foundation

// Cache for `topmostWindowOwnerPid`. The lookup lives on the event-tap
// hot path (`GlobalEventTap.callback` → `MouseEventView` →
// `topmostWindowOwnerPid`), which fires for every `leftMouseDragged` /
// `rightMouseDragged` / `otherMouseDragged` event. At 1000 Hz polling an
// uncached `CGWindowListCopyWindowInfo` pins WindowServer and turns every
// drag into a stutter.
//
// We cache the full window-list snapshot (not just the last hit) so the
// fast path is a cheap local iteration regardless of whether the cursor
// is over a window, a *different* window, or the desktop. Staleness is
// bounded by `cacheTTL` so per-app scheme matching self-heals when a
// window is created, destroyed, moved, or re-ordered.
private struct CachedWindow {
    let ownerPid: pid_t?
    let bounds: CGRect
}

private struct WindowListSnapshot {
    // Windows in topmost-first order, matching the order returned by
    // `CGWindowListCopyWindowInfo` with `.optionOnScreenOnly`.
    let windows: [CachedWindow]
    let timestamp: CFAbsoluteTime
}

private let topmostWindowCacheLock = NSLock()
private var topmostWindowCache: WindowListSnapshot?
private let cacheTTL: CFAbsoluteTime = 0.1

extension CGPoint {
    /// Returns the owner pid of the topmost normal-level window that contains this point.
    var topmostWindowOwnerPid: pid_t? {
        let now = CFAbsoluteTimeGetCurrent()

        if let cached = topmostWindowCacheLock.withLock({ topmostWindowCache }),
           now - cached.timestamp < cacheTTL {
            return cached.windows.first { $0.bounds.contains(self) }?.ownerPid
        }

        let options = CGWindowListOption(arrayLiteral: [.excludeDesktopElements, .optionOnScreenOnly])
        guard let windowListInfo = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as NSArray? as? [[String: Any]]
        else {
            return nil
        }

        var windows: [CachedWindow] = []
        windows.reserveCapacity(windowListInfo.count)

        for windowInfo in windowListInfo {
            // Only consider normal application windows (NSWindow.Level.normal == 0) so that
            // overlays such as the menu bar, Dock, status-bar panels, and click-through HUDs
            // (including our own auto-scroll indicator) don't take precedence.
            guard let layer = windowInfo[kCGWindowLayer as String] as? Int, layer == 0 else {
                continue
            }

            guard let boundsDictionary = windowInfo[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary) else {
                continue
            }

            if let alpha = windowInfo[kCGWindowAlpha as String] as? Double, alpha <= 0 {
                continue
            }

            let ownerPid = windowInfo[kCGWindowOwnerPID as String] as? pid_t
            windows.append(CachedWindow(ownerPid: ownerPid, bounds: bounds))
        }

        topmostWindowCacheLock.withLock {
            topmostWindowCache = WindowListSnapshot(windows: windows, timestamp: now)
        }

        return windows.first { $0.bounds.contains(self) }?.ownerPid
    }
}
