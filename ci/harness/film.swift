// Makes the short film the tests' player plays: MP4 in pieces, like the ones streaming sites send.
//     swift ci/harness/film.swift <where to>
import AVFoundation
import UniformTypeIdentifiers

final class Pieces: NSObject, AVAssetWriterDelegate {
    var data = Data()
    func assetWriter(_ writer: AVAssetWriter, didOutputSegmentData piece: Data, segmentType: AVAssetSegmentType) { data.append(piece) }
}

let pieces = Pieces()
let writer = AVAssetWriter(contentType: UTType.mpeg4Movie)
writer.outputFileTypeProfile = .mpeg4AppleHLS
writer.preferredOutputSegmentInterval = CMTime(value: 1, timescale: 1)
writer.initialSegmentStartTime = .zero
writer.delegate = pieces
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180,
    AVVideoCompressionPropertiesKey: [AVVideoProfileLevelKey: AVVideoProfileLevelH264MainAutoLevel, AVVideoMaxKeyFrameIntervalKey: 10],
])
let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180,
])
writer.add(input)
guard writer.startWriting() else { fatalError("\(String(describing: writer.error))") }
writer.startSession(atSourceTime: .zero)
for number in 0..<200 {
    while !input.isReadyForMoreMediaData { usleep(2000) }
    var made: CVPixelBuffer?
    CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_32BGRA, nil, &made)
    guard let picture = made else { fatalError("no picture") }
    CVPixelBufferLockBaseAddress(picture, [])
    let row = CVPixelBufferGetBytesPerRow(picture), base = CVPixelBufferGetBaseAddress(picture)!.assumingMemoryBound(to: UInt8.self)
    // a bar that moves over green
    for y in 0..<180 { for x in 0..<320 {
        let isBar = abs(x - number * 8 % 320) < 12
        base[y * row + x * 4] = isBar ? 255 : 60; base[y * row + x * 4 + 1] = isBar ? 255 : 140; base[y * row + x * 4 + 2] = isBar ? 255 : 30; base[y * row + x * 4 + 3] = 255
    } }
    CVPixelBufferUnlockBaseAddress(picture, [])
    guard frames.append(picture, withPresentationTime: CMTime(value: CMTimeValue(number), timescale: 10)) else { fatalError("\(String(describing: writer.error))") }
}
input.markAsFinished()
let done = DispatchSemaphore(value: 0)
writer.finishWriting { done.signal() }
done.wait()
guard writer.status == .completed, !pieces.data.isEmpty else { fatalError("\(String(describing: writer.error))") }
try pieces.data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
print("film: \(pieces.data.count) bytes")
