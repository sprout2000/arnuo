import DiskArbitration
import Foundation

/// Gets notified just before an external disk or SD card is ejected, and closes the original being edited.
/// The original is kept open while editing, so without closing it the disk can't be ejected ("in use")
@MainActor
final class VolumeUnmountWatcher {
    static let shared = VolumeUnmountWatcher()

    private var session: DASession?

    /// Starts receiving notifications (safe to call more than once)
    func start() {
        guard session == nil, let session = DASessionCreate(kCFAllocatorDefault) else { return }
        // Asked whether the disk may be unmounted. Close the original first, then approve (return nil)
        DARegisterDiskUnmountApprovalCallback(session, nil, { disk, _ in
            guard let description = DADiskCopyDescription(disk) as? [String: Any],
                  let volume = description[kDADiskDescriptionVolumePathKey as String] as? URL else { return nil }
            // Received on the main run loop, so this runs on the main actor
            MainActor.assumeIsolated {
                _ = ViewerModel.shared.editSession?.original.release(ifOn: volume)
            }
            return nil
        }, nil)
        // Use the common modes so it's received even while a save dialog is open
        DASessionScheduleWithRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        self.session = session
    }
}
