import AVFoundation
import Observation
import SwiftUI

@Observable
final class DecoderController {
    static let bandwidthOptions: [Double] = [100, 150, 250, 500, CW.defaultBandwidthHz]
    static let displayMinFreqHz = 100.0
    static let displayMaxFreqHz = 1500.0

    private(set) var devices: [AudioInputDevice] = []
    var selectedDeviceUID: String? {
        didSet {
            UserDefaults.standard.set(selectedDeviceUID, forKey: "deviceUID")
            if isRunning { restart() }
        }
    }

    var centerFreq: Double = CW.defaultCenterFreqHz {
        didSet { decoder?.setFilter(centerFreq: centerFreq, bandwidth: bandwidth) }
    }
    var bandwidth: Double = UserDefaults.standard.object(forKey: "bandwidth") as? Double ?? CW.defaultBandwidthHz {
        didSet {
            UserDefaults.standard.set(bandwidth, forKey: "bandwidth")
            decoder?.setFilter(centerFreq: centerFreq, bandwidth: bandwidth)
        }
    }

    private(set) var isRunning = false
    private(set) var isLoadingModel = false
    private(set) var errorMessage: String?

    /// Committed transcript, oldest first.
    private(set) var transcript = ""
    /// Provisional text for audio the decoder has not committed yet.
    private(set) var pendingText = ""

    let waterfall = Waterfall(
        minFreqHz: DecoderController.displayMinFreqHz,
        maxFreqHz: DecoderController.displayMaxFreqHz
    )

    private var model: CWModel?
    private var decoder: StreamingDecoder?
    private var capture: AudioCapture?

    init() {
        selectedDeviceUID = UserDefaults.standard.string(forKey: "deviceUID")
        refreshDevices()
        AudioDevices.observeDeviceChanges { [weak self] in self?.refreshDevices() }
    }

    var selectedDevice: AudioInputDevice? {
        devices.first { $0.uid == selectedDeviceUID }
    }

    func refreshDevices() {
        devices = AudioDevices.inputDevices()
        if selectedDevice == nil {
            let defaultID = AudioDevices.defaultInputDeviceID()
            selectedDeviceUID = (devices.first { $0.id == defaultID } ?? devices.first)?.uid
        }
    }

    func toggle() {
        if isRunning { stop() } else { Task { await start() } }
    }

    func start() async {
        guard !isRunning, !isLoadingModel else { return }
        errorMessage = nil

        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            errorMessage = "Microphone access is off. Allow DeepCW in System Settings › Privacy & Security › Microphone."
            return
        }
        guard let device = selectedDevice else {
            errorMessage = "No audio input device selected."
            return
        }

        if model == nil {
            isLoadingModel = true
            defer { isLoadingModel = false }
            do {
                model = try await Task.detached(priority: .userInitiated) { try CWModel() }.value
            } catch {
                errorMessage = "Could not load the decode model: \(error.localizedDescription)"
                return
            }
        }
        guard let model else { return }

        weak let weakSelf = self
        let decoder = decoder ?? StreamingDecoder(model: model) { event in
            Task { @MainActor in weakSelf?.handle(event) }
        }
        self.decoder = decoder
        decoder.setFilter(centerFreq: centerFreq, bandwidth: bandwidth)
        decoder.start()

        let waterfall = waterfall
        do {
            capture = try AudioCapture(deviceID: device.id) { samples in
                decoder.append(samples)
                waterfall.append(samples)
            }
            isRunning = true
        } catch {
            decoder.stop()
            errorMessage = "Could not start \(device.name): \(error.localizedDescription)"
        }
    }

    func stop() {
        capture?.stop()
        capture = nil
        decoder?.stop()
        isRunning = false
        commitPendingText()
    }

    func clear() {
        transcript = ""
        pendingText = ""
    }

    var fullText: String {
        [transcript, pendingText].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func restart() {
        stop()
        Task { await start() }
    }

    private func handle(_ event: StreamingDecoder.Event) {
        guard isRunning else { return }
        switch event {
        case .pending(let text):
            pendingText = text
        case .commit(let text):
            pendingText = ""
            appendToTranscript(text)
        case .error(let message):
            errorMessage = message
        }
    }

    /// Keeps whatever was provisionally decoded when capture stops.
    private func commitPendingText() {
        appendToTranscript(pendingText)
        pendingText = ""
    }

    private func appendToTranscript(_ text: String) {
        guard !text.isEmpty else { return }
        transcript = transcript.isEmpty ? text : transcript + " " + text
    }
}
