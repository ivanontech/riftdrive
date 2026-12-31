import AVFoundation

/// Resumes a wait exactly once, whichever answer comes first.
final class Once<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock(); private var c: CheckedContinuation<T, Never>?
    init(_ c: CheckedContinuation<T, Never>) { self.c = c }
    func end(_ r: T) { lock.lock(); let c = self.c; self.c = nil; lock.unlock(); c?.resume(returning: r) }
}

/// Writes the watched pictures to one silent movie in riftdrive's own folder.
/// riftdrive owns the file from start to finish, so Stop never waits for macOS to finalise it, and it
/// needs no Documents, Desktop or Downloads access. The file is written in two-second parts, so an
/// interrupted recording should still open up to the last part.
final class Movie: @unchecked Sendable {
    enum Result: Sendable { case saved(URL, Double), nothing, failed(String) }
    let url: URL
    private let writer: AVAssetWriter, input: AVAssetWriterInput, pictures: AVAssetWriterInputPixelBufferAdaptor
    private let lock = NSLock(), work = DispatchQueue(label: "local.opendive.movie")
    private var first: CMTime?, last: (CVPixelBuffer, CMTime)?, open = true, dropped = 0

    init(url: URL, width: Int, height: Int) throws {
        self.url = url
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(value: 2, timescale: 1)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
        input.expectsMediaDataInRealTime = true
        pictures = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        guard writer.canAdd(input) else { throw NSError(domain: "OpenDive.Movie", code: 1) }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? NSError(domain: "OpenDive.Movie", code: 2) }
    }
    /// Called from the capture queue. macOS sends a picture only when something changes.
    func add(_ image: CVPixelBuffer, at time: CMTime) {
        lock.lock(); defer { lock.unlock() }
        guard open, writer.status == .writing, time.isValid else { return }
        if first == nil { first = time; writer.startSession(atSourceTime: time) }
        if let l = last, time <= l.1 { return }
        guard input.isReadyForMoreMediaData, pictures.append(image, withPresentationTime: time) else { dropped += 1; return }
        last = (image, time)
    }
    var problem: String? { lock.lock(); defer { lock.unlock() }; return writer.status == .failed ? "code \((writer.error as NSError?)?.code ?? 0)" : nil }

    /// Always answers within the limit. Safe to call once capture has been told to stop.
    func finish(within limit: Double = 6) async -> Result {
        await withCheckedContinuation { (done: CheckedContinuation<Result, Never>) in
            let once = Once(done)
            DispatchQueue.global().asyncAfter(deadline: .now() + limit) { once.end(.failed("macOS did not finish the file in \(Int(limit)) s. What was written is in \(self.url.lastPathComponent).")) }
            work.async {
                self.lock.lock()
                guard self.open else { self.lock.unlock(); return once.end(.failed("Already finished.")) }
                self.open = false
                guard let start = self.first, let l = self.last, self.writer.status == .writing else {
                    let code = (self.writer.error as NSError?)?.code; self.writer.cancelWriting(); self.lock.unlock()
                    return once.end(code == nil ? .nothing : .failed("The movie could not be written (\(code ?? 0))."))
                }
                // Hold the last picture until now, because a still screen sends nothing.
                let now = CMClockGetTime(CMClockGetHostTimeClock())
                if now > l.1, self.input.isReadyForMoreMediaData { _ = self.pictures.append(l.0, withPresentationTime: now) }
                self.last = nil; self.input.markAsFinished(); self.lock.unlock()
                let length = max(0, CMTimeGetSeconds(now) - CMTimeGetSeconds(start))
                self.writer.finishWriting {
                    guard self.writer.status == .completed else { return once.end(.failed("The movie could not be finished (\((self.writer.error as NSError?)?.code ?? 0)).")) }
                    let bytes = (try? FileManager.default.attributesOfItem(atPath: self.url.path)[.size] as? Int) ?? 0
                    once.end(bytes > 0 ? .saved(self.url, length) : .failed("The movie file is empty."))
                }
            }
        }
    }
    static func newFile() -> (URL?, String) {
        guard let base = SafeFile.folder else { return (nil, "No Application Support folder.") }
        if let why = SafeFile.prepare(base) { return (nil, why) }
        let folder = base.appendingPathComponent("Recordings", isDirectory: true)
        if let why = SafeFile.prepare(folder) { return (nil, why) }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let url = folder.appendingPathComponent("riftdrive \(f.string(from: Date())).mov")
        return FileManager.default.fileExists(atPath: url.path) ? (nil, "Try again in a second.") : (url, "")
    }
}
