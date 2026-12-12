import CoreImage
import ReplayKit

// The recording add-on. iOS runs it while Bill records the screen from Baseline's "Record a Vitruvian workout"
// button. It never saves a video: twice a second it looks at the newest screen, and once the screen has stopped
// moving somewhere new, it sends one picture of it to the site (/api/capture). The page reads those pictures
// with its screenshot reader and deletes them.
// Extensions get about 50 MB of memory, so at most one screen is held at a time and pictures go out as they're taken.
final class SampleHandler: RPBroadcastSampleHandler {
    private let q = DispatchQueue(label: "baseline.frames")
    private let ctx = CIContext(options: [.cacheIntermediates: false])
    private let uploads = DispatchGroup()
    private var timer: DispatchSourceTimer?
    private var latest: CIImage?            // newest screen not yet looked at
    private var changedSinceTick = false    // iOS only delivers screens when something on screen changes
    private var movingSince: CFTimeInterval?
    private var keptSignature: [Float]?
    private var sent = 0
    private var startedAt = CACurrentMediaTime()
    private var session = ""
    private var token: String?

    private let maxPictures = 40
    private let skipStart: CFTimeInterval = 1.5     // the first moment shows Baseline and the start sheet
    private let sameScreen: Float = 0.03            // average brightness difference below which two screens count as the same

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        token = SharedToken.read()
        guard token != nil else {
            finishBroadcastWithError(NSError(domain: "Baseline", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Open Baseline and sign in first, then record again."]))
            return
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        session = "rec-\(f.string(from: Date()))-\(UUID().uuidString.prefix(6))"
        startedAt = CACurrentMediaTime()
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 0.5, repeating: 0.5)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    override func processSampleBuffer(_ buffer: CMSampleBuffer, with type: RPSampleBufferType) {
        guard type == .video, let pixels = CMSampleBufferGetImageBuffer(buffer) else { return }
        var image = CIImage(cvPixelBuffer: pixels)
        if let raw = CMGetAttachment(buffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber,
           let orientation = CGImagePropertyOrientation(rawValue: raw.uint32Value) {
            image = image.oriented(orientation)
        }
        q.async {
            self.latest = image
            self.changedSinceTick = true
        }
    }

    override func broadcastFinished() {
        q.sync {
            timer?.cancel()
            timer = nil
            if let image = latest { latest = nil; consider(image) }   // wherever the screen ended up
        }
        _ = uploads.wait(timeout: .now() + 20)
        guard sent > 0 else { return }
        post(["session": session, "done": true], wait: true)
    }

    // Twice a second: if the screen changed since last time, it's still moving; if it didn't, it has settled.
    private func tick() {
        let now = CACurrentMediaTime()
        if changedSinceTick {
            changedSinceTick = false
            if movingSince == nil { movingSince = now }
            // Something that never stops moving (a timer, an animation) would block "settled"; take one every 2 seconds.
            if let since = movingSince, now - since > 2, let image = latest {
                movingSince = now
                consider(image)
            }
            return
        }
        movingSince = nil
        guard let image = latest else { return }
        latest = nil
        consider(image)
    }

    private func consider(_ image: CIImage) {
        guard sent < maxPictures, CACurrentMediaTime() - startedAt > skipStart else { return }
        let signature = thumbnail(image)
        if let kept = keptSignature, difference(signature, kept) < sameScreen { return }
        keptSignature = signature
        guard let jpeg = encode(image) else { return }
        post(["session": session, "i": sent, "jpeg": jpeg.base64EncodedString()], wait: false)
        sent += 1
    }

    // A 20 x 40 grey thumbnail, enough to tell whether the screen shows something new.
    private func thumbnail(_ image: CIImage) -> [Float] {
        let w = 20, h = 40
        let e = image.extent
        let scale = CGFloat(h) / e.height
        let small = image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            .applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: scale,
                kCIInputAspectRatioKey: (CGFloat(w) / e.width) / scale,
            ])
        var px = [UInt8](repeating: 0, count: w * h * 4)
        ctx.render(small, toBitmap: &px, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                   format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        return stride(from: 0, to: px.count, by: 4).map { (Float(px[$0]) + Float(px[$0 + 1]) + Float(px[$0 + 2])) / 765 }
    }

    private func difference(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 1 }
        return zip(a, b).reduce(0) { $0 + abs($1.0 - $1.1) } / Float(a.count)
    }

    // 900 pixels wide is plenty to read the numbers and keeps each picture around 200 KB.
    private func encode(_ image: CIImage) -> Data? {
        let e = image.extent
        let scale = min(1, 900 / e.width)
        let scaled = image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return ctx.jpegRepresentation(of: scaled, colorSpace: space,
            options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.7])
    }

    private func post(_ body: [String: Any], wait: Bool) {
        guard let token, let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        var req = URLRequest(url: Shared.site.appendingPathComponent("api/capture"))
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(token, forHTTPHeaderField: "x-app-token")
        let done = DispatchSemaphore(value: 0)
        uploads.enter()
        URLSession.shared.uploadTask(with: req, from: data) { _, _, _ in
            self.uploads.leave()
            done.signal()
        }.resume()
        if wait { _ = done.wait(timeout: .now() + 10) }
    }
}
