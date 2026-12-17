// Shows the iPhone screen sent over Wi-Fi: the helper serves it on a local port
// as HEVC frames, and the Mac's hardware decoder draws them.
import AVFoundation
import CoreMedia

/// Reads the local video feed and draws it in `layer`.
///
/// The feed is a series of messages: 4-byte big-endian length, then a type byte,
/// then the body. Types 0, 1 and 2 are frames (key, other, key after a reset),
/// each a run of length-prefixed HEVC units; 3 and 4 are JSON with the screen's
/// rotation; 5 says whether the phone is still sending.
nonisolated final class WirelessVideo: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let layer: AVSampleBufferDisplayLayer
    /// Takes frames from any thread, unlike the layer itself.
    private let renderer: AVSampleBufferVideoRenderer
    /// The picture's size as shown, on the main thread, whenever it changes.
    var onSize: (@MainActor (CGSize, Int) -> Void)?
    /// The feed ended; on the main thread.
    var onEnd: (@MainActor () -> Void)?

    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1  // Messages must be handled in order.
        return queue
    }()
    private var session: URLSession?
    private var pending = [UInt8]()
    private var format: CMVideoFormatDescription?
    private var parameterSets = [[UInt8]]()
    private var rotation = 0
    private var shownSize = CGSize.zero
    private var shownRotation = 0

    @MainActor override init() {
        layer = AVSampleBufferDisplayLayer()
        renderer = layer.sampleBufferRenderer
        super.init()
    }

    func start(port: Int, password: String) {
        stop()
        queue.addOperation { [self] in
            pending = []
            format = nil
            parameterSets = []
            shownSize = .zero
        }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/stream.bin")!)
        request.setValue("Basic " + Data(":\(password)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 120  // A still screen can send little for a while.
        let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        self.session = session
        session.dataTask(with: request).resume()
    }

    func stop() {
        session?.invalidateAndCancel()
        session = nil
        renderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }

    // MARK: Feed

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard session === self.session else { return }
        pending.append(contentsOf: data)
        var start = 0
        while pending.count - start >= 4 {
            let length = pending[start..<start + 4].reduce(0) { $0 << 8 | Int($1) }
            guard pending.count - start - 4 >= length else { break }
            if length > 0 {
                handle(type: pending[start + 4], body: pending[(start + 5)..<(start + 4 + length)])
            }
            start += 4 + length
        }
        pending.removeFirst(start)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard session === self.session else { return }
        let onEnd = onEnd
        Task { @MainActor in onEnd?() }
    }

    private func handle(type: UInt8, body: ArraySlice<UInt8>) {
        switch type {
        case 0, 1, 2:
            if type == 2 { renderer.flush() }
            show(frame: body)
        case 3, 4:
            guard let json = try? JSONSerialization.jsonObject(with: Data(body)) as? [String: Any] else { return }
            let display = json["display"] as? [String: Any] ?? json
            if let degrees = display["rotation"] as? Int {
                rotation = degrees
                reportSize()
            }
        default:
            break
        }
    }

    // MARK: Decoding

    private func show(frame: ArraySlice<UInt8>) {
        // Split into units; the parameter sets describe the stream, the rest is the picture.
        var units = [ArraySlice<UInt8>]()
        var index = frame.startIndex
        while frame.endIndex - index >= 4 {
            let length = frame[index..<index + 4].reduce(0) { $0 << 8 | Int($1) }
            index += 4
            guard length > 0, frame.endIndex - index >= length else { return }
            units.append(frame[index..<index + length])
            index += length
        }
        let isParameterSet = { (unit: ArraySlice<UInt8>) in (32...34).contains(Int(unit.first! >> 1 & 0x3F)) }
        let sets = units.filter(isParameterSet).map(Array.init)
        if sets.count == 3, sets != parameterSets {
            parameterSets = sets
            format = makeFormat(sets)
            reportSize()
        }
        guard let format else { return }

        var picture = [UInt8]()
        for unit in units where !isParameterSet(unit) {
            let length = UInt32(unit.count).bigEndian
            withUnsafeBytes(of: length) { picture.append(contentsOf: $0) }
            picture.append(contentsOf: unit)
        }
        guard !picture.isEmpty, let sample = makeSample(picture, format: format) else { return }
        if renderer.status == .failed { renderer.flush() }
        renderer.enqueue(sample)
    }

    private func makeFormat(_ sets: [[UInt8]]) -> CMVideoFormatDescription? {
        var format: CMVideoFormatDescription?
        sets[0].withUnsafeBufferPointer { vps in
            sets[1].withUnsafeBufferPointer { sps in
                sets[2].withUnsafeBufferPointer { pps in
                    let pointers = [vps.baseAddress!, sps.baseAddress!, pps.baseAddress!]
                    let sizes = sets.map(\.count)
                    CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: nil, parameterSetCount: 3, parameterSetPointers: pointers,
                        parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil,
                        formatDescriptionOut: &format)
                }
            }
        }
        return format
    }

    private func makeSample(_ bytes: [UInt8], format: CMVideoFormatDescription) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
                allocator: nil, memoryBlock: nil, blockLength: bytes.count, blockAllocator: nil,
                customBlockSource: nil, offsetToData: 0, dataLength: bytes.count, flags: 0,
                blockBufferOut: &block) == noErr, let block,
              CMBlockBufferReplaceDataBytes(with: bytes, blockBuffer: block, offsetIntoDestination: 0,
                                            dataLength: bytes.count) == noErr else { return nil }
        var sample: CMSampleBuffer?
        var size = bytes.count
        guard CMSampleBufferCreateReady(
                allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
                sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1,
                sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample else { return nil }
        // No clock: show each frame as soon as it is decoded.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }

    private func reportSize() {
        guard let format else { return }
        let encoded = CMVideoFormatDescriptionGetDimensions(format)
        var size = CGSize(width: Int(encoded.width), height: Int(encoded.height))
        if rotation % 180 != 0 { size = CGSize(width: size.height, height: size.width) }
        guard size != shownSize || rotation != shownRotation else { return }
        shownSize = size
        shownRotation = rotation
        let onSize = onSize, rotation = rotation
        Task { @MainActor in onSize?(size, rotation) }
    }
}
