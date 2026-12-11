import DiskArbitration
import Foundation

/// 外付けディスクや SD カードが取り出される直前に知らせを受け、編集中の元のファイルを閉じる。
/// 編集中は元のファイルを開いたままにしているので、閉じないと「使用中のため取り出せません」になる
@MainActor
final class VolumeUnmountWatcher {
    static let shared = VolumeUnmountWatcher()

    private var session: DASession?

    /// 知らせを受け始める（何度呼んでもよい）
    func start() {
        guard session == nil, let session = DASessionCreate(kCFAllocatorDefault) else { return }
        // 取り出してよいかを尋ねられる。元のファイルを閉じてから、取り出してよいと答える（nil を返す）
        DARegisterDiskUnmountApprovalCallback(session, nil, { disk, _ in
            guard let description = DADiskCopyDescription(disk) as? [String: Any],
                  let volume = description[kDADiskDescriptionVolumePathKey as String] as? URL else { return nil }
            // メインのランループで受けるので、メインアクターの上で動いている
            MainActor.assumeIsolated {
                _ = ViewerModel.shared.editSession?.original.release(ifOn: volume)
            }
            return nil
        }, nil)
        // 保存のダイアログなどを開いている間も受けられるよう、common モードで受ける
        DASessionScheduleWithRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        self.session = session
    }
}
