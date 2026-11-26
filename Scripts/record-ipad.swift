// Compile on the Mac: swiftc Scripts/record-ipad.swift -o /tmp/record-ipad
// Captures only the explicitly selected USB iPad screen, without microphone input.
import Foundation
import AVFoundation
import CoreMediaIO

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

final class RecordingDelegate: NSObject, AVCaptureFileOutputRecordingDelegate {
	let readyFile: String
	init(readyFile: String) { self.readyFile = readyFile }
	func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL, from connections: [AVCaptureConnection]) {
		try? Data(fileURL.path.utf8).write(to: URL(fileURLWithPath: self.readyFile), options: .atomic)
		log("Recording started: \(fileURL.path)")
	}
	func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo fileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
		if let error: NSError = error as NSError?, (error.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool) != true {
			log("Recording error: \(error)")
			exit(1)
		}
		log("Recording finished: \(fileURL.path)")
		exit(0)
	}
}
let session: AVCaptureSession = AVCaptureSession()
let input: AVCaptureDeviceInput = try AVCaptureDeviceInput(device: device)
let movie: AVCaptureMovieFileOutput = AVCaptureMovieFileOutput()
let delegate: RecordingDelegate = RecordingDelegate(readyFile: readyFile)
session.beginConfiguration()
session.sessionPreset = .high
guard session.canAddInput(input) else { fatalError("Cannot add iPad screen input") }
session.addInput(input)
guard session.canAddOutput(movie) else { fatalError("Cannot add movie output") }
session.addOutput(movie)
for connection: AVCaptureConnection in movie.connections where connection.inputPorts.allSatisfy({ $0.mediaType == .audio }) { connection.isEnabled = false }
if let connection: AVCaptureConnection = movie.connection(with: .video) {
	movie.setOutputSettings([AVVideoCodecKey: AVVideoCodecType.h264], for: connection)
}
session.commitConfiguration()
session.startRunning()
movie.startRecording(to: URL(fileURLWithPath: filename), recordingDelegate: delegate)
let timer: Timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true, block: { timer in
	if FileManager.default.fileExists(atPath: stopFile), movie.isRecording {
		timer.invalidate()
		movie.stopRecording()
	}
})
RunLoop.current.run()
