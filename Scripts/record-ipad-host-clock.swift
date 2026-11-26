// Compile on the Mac: swiftc Scripts/record-ipad-host-clock.swift -o /tmp/record-ipad
// Captures only the explicitly selected USB iPad screen, without microphone input.
// Presentation timestamps use the Mac's monotonic clock, not the USB source clock.
import Foundation
import AVFoundation
import CoreMediaIO
import CoreImage
import ImageIO

func argument(_ name: String) -> String? {
	guard let index: Int = CommandLine.arguments.firstIndex(of: name), index + 1 < CommandLine.arguments.count else { return nil }
	return CommandLine.arguments[index + 1]
}
func log(_ text: String) { FileHandle.standardOutput.write(Data((text + "\n").utf8)) }
var enabled: UInt32 = 1
var address: CMIOObjectPropertyAddress = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices), mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal), mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
let result: OSStatus = CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout.size(ofValue: enabled)), &enabled)
guard result == 0 else { fatalError("Cannot enable USB screen sources: \(result)") }

func devices() -> [AVCaptureDevice] {
	// USB iOS screen sources are muxed CMIO devices and aren't returned by
	// DiscoverySession's external-camera device-type filter on this macOS.
	return AVCaptureDevice.devices(for: .muxed) + AVCaptureDevice.devices(for: .video)
}
if CommandLine.arguments.contains("--list") {
	for device: AVCaptureDevice in devices() { log("\(device.uniqueID)\t\(device.localizedName)") }
	exit(0)
}
guard let identifier: String = argument("--device"), let filename: String = argument("--output"), let stopFile: String = argument("--stop-file"), let readyFile: String = argument("--ready-file") else {
	fatalError("Required: --device <capture UID> --output <new.mov> --stop-file <path> --ready-file <path>")
}
guard !FileManager.default.fileExists(atPath: filename) else { fatalError("Output already exists") }
try FileManager.default.createDirectory(at: URL(fileURLWithPath: filename).deletingLastPathComponent(), withIntermediateDirectories: true)
var selected: AVCaptureDevice?
for _ in 0..<20 {
	selected = devices().first(where: { $0.uniqueID == identifier })
	if selected != nil { break }
	RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
}
guard let device: AVCaptureDevice = selected else { fatalError("Selected iPad capture source is unavailable") }
log("Selected USB screen: \(device.localizedName) [\(device.uniqueID)]")

let captureFilename = filename
let captureReadyFile = readyFile
let captureTimelineFile: String? = argument("--timeline-file")
let capturePreviewFile: String? = argument("--preview-file")
final class HostClockRecorder: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
 let queue = DispatchQueue(label: "Bonsai.USBRecording")
 var writer: AVAssetWriter?
 var input: AVAssetWriterInput?
 var adaptor: AVAssetWriterInputPixelBufferAdaptor?
 var start: CMTime?
 var last: CMTime?
 var frames = 0
 var startUnix: Double?
 let imageContext = CIContext()
 var lastPreviewSeconds: Double = -10
 func saveClockInfo() {
  guard let filename: String = captureTimelineFile, let start: CMTime = self.start, let startUnix: Double = self.startUnix else { return }
  let info: [String: Any] = ["video": captureFilename, "first_frame_host_seconds": CMTimeGetSeconds(start), "first_frame_unix_seconds": startUnix, "last_frame_video_seconds": self.last.map({ CMTimeGetSeconds($0) }) ?? 0, "frames": self.frames, "clock": "CMClockGetHostTimeClock / mach_absolute_time", "audio": false]
  if let data: Data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: URL(fileURLWithPath: filename), options: .atomic) }
 }
 func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
  guard let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
  let now = CMClockGetTime(CMClockGetHostTimeClock())
  if start == nil {
   do {
    let writer = try AVAssetWriter(outputURL: URL(fileURLWithPath: captureFilename), fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: CVPixelBufferGetWidth(pixel), AVVideoHeightKey: CVPixelBufferGetHeight(pixel), AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 4000000, AVVideoExpectedSourceFrameRateKey: 30, AVVideoMaxKeyFrameIntervalKey: 60]])
    input.expectsMediaDataInRealTime = true
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
    guard writer.canAdd(input) else { fatalError("Cannot configure writer") }
    writer.add(input)
    guard writer.startWriting() else { fatalError("Cannot start writer: \(String(describing: writer.error))") }
    writer.startSession(atSourceTime: .zero)
    self.writer = writer; self.input = input; self.adaptor = adaptor; self.start = now
    self.startUnix = Date().timeIntervalSince1970
   } catch { fatalError("Writer: \(error)") }
  }
  let elapsed = CMTimeSubtract(now, start!)
  if let last, CMTimeGetSeconds(CMTimeSubtract(elapsed, last)) < 1.0/30.0 { return }
  guard let input, input.isReadyForMoreMediaData else { return }
  guard adaptor!.append(pixel, withPresentationTime: elapsed) else { log("Append failed: \(String(describing: writer?.error))"); return }
  self.last = elapsed; self.frames += 1
  if let filename: String = capturePreviewFile, CMTimeGetSeconds(elapsed) - self.lastPreviewSeconds >= 2 {
   let image = CIImage(cvPixelBuffer: pixel)
   if let cgImage = self.imageContext.createCGImage(image, from: image.extent) {
    let data = NSMutableData()
    if let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) {
     CGImageDestinationAddImage(destination, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
     if CGImageDestinationFinalize(destination) { try? (data as Data).write(to: URL(fileURLWithPath: filename), options: .atomic) }
    }
   }
   self.lastPreviewSeconds = CMTimeGetSeconds(elapsed)
  }
  if frames == 1 {
   self.saveClockInfo()
   try? Data(captureFilename.utf8).write(to: URL(fileURLWithPath: captureReadyFile), options: .atomic)
   log("Recording started (host clock): \(captureFilename)")
  }
 }
 func finish() {
  queue.async {
   self.saveClockInfo()
   guard let writer = self.writer, let input = self.input else { log("No frames captured"); exit(1) }
   input.markAsFinished()
   writer.finishWriting {
    guard writer.status == .completed else { log("Writer failed: \(String(describing: writer.error))"); exit(1) }
    log("Recording finished: \(self.frames) frames"); exit(0)
   }
  }
 }
}
let session = AVCaptureSession()
let recorder = HostClockRecorder()
let input = try AVCaptureDeviceInput(device: device)
let output = AVCaptureVideoDataOutput()
output.alwaysDiscardsLateVideoFrames = true
output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
output.setSampleBufferDelegate(recorder, queue: recorder.queue)
session.beginConfiguration()
session.sessionPreset = .high
guard session.canAddInput(input), session.canAddOutput(output) else { fatalError("Cannot configure screen capture") }
session.addInput(input); session.addOutput(output)
session.commitConfiguration()
session.startRunning()
let timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { timer in
 if FileManager.default.fileExists(atPath: stopFile) {
  timer.invalidate(); session.stopRunning(); recorder.finish()
 }
}
RunLoop.current.run()
