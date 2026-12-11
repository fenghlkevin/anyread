import Foundation
import SwiftUI

struct BookDownloadProgress: Equatable, Sendable {
    var fraction: Double?
    var totalBytes: Int64?
    var bytesPerSecond: Int64?
    var isComplete = false

    var downloadedBytes: Int64? {
        guard let fraction, let totalBytes else { return nil }
        if fraction >= 1 { return totalBytes }
        return Int64(Double(totalBytes) * fraction)
    }
}

typealias BookDownloadObserver = @MainActor @Sendable (BookDownloadProgress) -> Void

struct BookDownloadMeter {
    private let clock = ContinuousClock()
    private var sample: (bytes: Int64, time: ContinuousClock.Instant)?
    private var speed: Int64?

    mutating func update(fraction: Double?, totalBytes: Int64?, isComplete: Bool = false) -> BookDownloadProgress {
        let fraction = fraction.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
        var progress = BookDownloadProgress(fraction: fraction, totalBytes: totalBytes, isComplete: isComplete)
        guard let bytes = progress.downloadedBytes else { return progress }
        let now = clock.now
        if let sample, bytes >= sample.bytes {
            let elapsed = sample.time.duration(to: now).components
            let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
            if seconds >= 0.75, bytes > sample.bytes {
                speed = Int64(clamping: UInt64(Double(bytes - sample.bytes) / seconds))
                self.sample = (bytes, now)
            } else if seconds > 3 {
                speed = nil
            }
        } else {
            sample = (bytes, now)
            speed = nil
        }
        progress.bytesPerSecond = speed
        return progress
    }
}

struct BookLoadingView: View {
    let downloading: Bool
    let progress: BookDownloadProgress?
    let onCancel: () -> Void
    var localMessage = "正在打开…"
    var title: String?

    var body: some View {
        VStack(spacing: 12) {
            if let title {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(2)
            }
            if downloading {
                Text("正在从 iCloud 下载")
                    .font(.headline)
                if let fraction = progress?.fraction {
                    ProgressView(value: fraction) {
                        Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                            .monospacedDigit()
                    }
                    .accessibilityLabel("图书下载进度")
                } else {
                    ProgressView()
                    Text("等待 iCloud 提供进度")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let downloaded = progress?.downloadedBytes, let total = progress?.totalBytes {
                    Text("\(fileSize(downloaded)) / \(fileSize(total))")
                        .font(.footnote.monospacedDigit())
                }
                Text(progress?.bytesPerSecond.map { "约 \(fileSize($0))/秒" } ?? "正在测量下载速度")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)

                Button("取消下载", action: onCancel)
                    .buttonStyle(.bordered)
            } else {
                ProgressView(localMessage)
            }
        }
        .frame(maxWidth: 270)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func fileSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
