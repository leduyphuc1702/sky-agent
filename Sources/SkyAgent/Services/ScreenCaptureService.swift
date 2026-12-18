import AppKit
import CoreGraphics
import ScreenCaptureKit

/// Captures the primary display as a 1280px-wide JPEG for the vision model.
@MainActor
final class ScreenCaptureService {
    enum CaptureError: LocalizedError {
        case permissionDenied
        case noDisplay
        case captureFailed(String)

        var errorDescription: String? {
            switch self {
            case .permissionDenied:
                return "Screen Recording permission is required to see the screen."
            case .noDisplay:
                return "No display is available to capture."
            case .captureFailed(let message):
                return "Screen capture failed: \(message)"
            }
        }
    }

    static let targetWidth: CGFloat = 1280

    private var cachedContent: (content: SCShareableContent, at: Date, displayID: CGDirectDisplayID, hasOwnApp: Bool)?

    /// Coordinate mapping the primary display capture will produce, computed
    /// without touching ScreenCaptureKit so AX outline extraction can overlap
    /// the capture call.
    static func expectedCoordinateMapping() -> CoordinateMapping? {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let width = Int(targetWidth)
        let aspect = bounds.height / bounds.width
        let height = max(2, Int((CGFloat(width) * aspect).rounded()))
        return CoordinateMapping(
            screenshotSize: CGSize(width: width, height: height),
            screenBounds: bounds
        )
    }

    func preflightPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// Capture one specific window, independent of which app is frontmost and
    /// even when another window overlaps it. Used by parallel subagents that
    /// each watch their own window.
    func captureWindow(windowID: CGWindowID, showsCursor: Bool = false) async throws -> ScreenCaptureFrame {
        guard CGPreflightScreenCaptureAccess() else {
            throw CaptureError.permissionDenied
        }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
                throw CaptureError.captureFailed("Window \(windowID) is no longer available.")
            }
            let bounds = window.frame
            guard bounds.width > 1, bounds.height > 1 else {
                throw CaptureError.captureFailed("Window \(windowID) has an empty frame.")
            }
            let width = Int(Self.targetWidth)
            let height = max(2, Int((CGFloat(width) * bounds.height / bounds.width).rounded()))
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let configuration = SCStreamConfiguration()
            configuration.width = width
            configuration.height = height
            configuration.showsCursor = showsCursor
            configuration.capturesAudio = false
            configuration.queueDepth = 1

            let image = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: configuration
            )
            let bitmap = NSBitmapImageRep(cgImage: image)
            guard let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.6]) else {
                throw CaptureError.captureFailed("Could not encode the window screenshot.")
            }
            return ScreenCaptureFrame(
                jpegData: data,
                pixelSize: CGSize(width: image.width, height: image.height),
                screenBounds: bounds,
                capturedAt: Date()
            )
        } catch let error as CaptureError {
            throw error
        } catch {
            throw CaptureError.captureFailed(error.localizedDescription)
        }
    }

    func capture(excludingOwnWindows: Bool = true, showsCursor: Bool = false) async throws -> ScreenCaptureFrame {
        guard CGPreflightScreenCaptureAccess() else {
            throw CaptureError.permissionDenied
        }

        do {
            let mainID = CGMainDisplayID()
            // Enumerating shareable content costs tens of milliseconds per
            // turn. Excluding SkyAgent by application (not by window) stays
            // correct for windows created later, so the content can be reused.
            let content: SCShareableContent
            if let cached = cachedContent,
               Date().timeIntervalSince(cached.at) < 20,
               cached.displayID == mainID,
               !excludingOwnWindows || cached.hasOwnApp {
                content = cached.content
            } else {
                content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                let hasOwnApp = content.applications.contains { $0.processID == getpid() }
                cachedContent = (content, Date(), mainID, hasOwnApp)
            }
            guard let display = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first else {
                cachedContent = nil
                throw CaptureError.noDisplay
            }

            let bounds = CGDisplayBounds(display.displayID)
            let width = Int(Self.targetWidth)
            let aspect = bounds.height / max(bounds.width, 1)
            let height = max(2, Int((CGFloat(width) * aspect).rounded()))

            var excludedApps: [SCRunningApplication] = []
            if excludingOwnWindows {
                let ownBundle = Bundle.main.bundleIdentifier
                let ownPID = getpid()
                excludedApps = content.applications.filter { app in
                    if app.processID == ownPID { return true }
                    if let ownBundle, app.bundleIdentifier == ownBundle { return true }
                    return false
                }
            }

            let filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])
            let configuration = SCStreamConfiguration()
            configuration.width = width
            configuration.height = height
            configuration.showsCursor = showsCursor
            configuration.capturesAudio = false
            configuration.queueDepth = 1

            let image = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: configuration
            )
            let bitmap = NSBitmapImageRep(cgImage: image)
            guard let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.6]) else {
                throw CaptureError.captureFailed("Could not encode the screenshot.")
            }

            return ScreenCaptureFrame(
                jpegData: data,
                pixelSize: CGSize(width: image.width, height: image.height),
                screenBounds: bounds,
                capturedAt: Date()
            )
        } catch let error as CaptureError {
            throw error
        } catch {
            cachedContent = nil
            throw CaptureError.captureFailed(error.localizedDescription)
        }
    }
}
