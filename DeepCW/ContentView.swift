import SwiftUI

struct ContentView: View {
    @State private var controller = DecoderController()

    var body: some View {
        VStack(spacing: 0) {
            WaterfallView(controller: controller)
                .frame(height: 170)
            Divider()
            TranscriptView(transcript: controller.transcript, pendingText: controller.pendingText)
            if let error = controller.errorMessage {
                Divider()
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
            }
        }
        .frame(minWidth: 640, minHeight: 420)
        .toolbar { toolbar }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                controller.toggle()
            } label: {
                if controller.isLoadingModel {
                    ProgressView().controlSize(.small)
                } else {
                    Label(controller.isRunning ? "Stop" : "Start",
                          systemImage: controller.isRunning ? "stop.fill" : "play.fill")
                }
            }
            .help(controller.isRunning ? "Stop decoding" : "Start decoding")
            .keyboardShortcut("r", modifiers: .command)
        }
        ToolbarItem {
            Picker("Input", selection: $controller.selectedDeviceUID) {
                if controller.devices.isEmpty {
                    Text("No input devices").tag(String?.none)
                }
                ForEach(controller.devices) { device in
                    Text(device.name).tag(Optional(device.uid))
                }
            }
            .frame(minWidth: 180)
            .help("Audio input device")
        }
        ToolbarItem {
            Picker("Bandwidth", selection: $controller.bandwidth) {
                ForEach(DecoderController.bandwidthOptions, id: \.self) { width in
                    Text("\(Int(width)) Hz").tag(width)
                }
            }
            .help("Decode bandwidth around the tuned frequency")
        }
        ToolbarItem {
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(controller.fullText, forType: .string)
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
            .help("Copy the decoded text")
            .disabled(controller.fullText.isEmpty)
        }
        ToolbarItem {
            Button {
                controller.clear()
            } label: {
                Label("Clear", systemImage: "trash")
            }
            .help("Clear the decoded text")
            .keyboardShortcut("k", modifiers: .command)
        }
    }
}

/// Decoded text: committed text in the primary color, provisional text dimmed.
struct TranscriptView: View {
    let transcript: String
    let pendingText: String

    private var attributed: AttributedString {
        var text = AttributedString(transcript)
        if !pendingText.isEmpty {
            var pending = AttributedString((transcript.isEmpty ? "" : " ") + pendingText)
            pending.foregroundColor = .secondary
            text += pending
        }
        return text
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(attributed)
                    .font(.system(size: 22, weight: .medium, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(12)
                Color.clear.frame(height: 1).id("end")
            }
            .background(Color(nsColor: .textBackgroundColor))
            .overlay {
                if transcript.isEmpty && pendingText.isEmpty {
                    Text("Decoded text appears here")
                        .foregroundStyle(.tertiary)
                }
            }
            .onChange(of: attributed) {
                proxy.scrollTo("end", anchor: .bottom)
            }
        }
    }
}

/// Waterfall display. Click or drag to tune the decoder; scroll to fine-tune.
struct WaterfallView: View {
    let controller: DecoderController

    private var minFreq: Double { DecoderController.displayMinFreqHz }
    private var maxFreq: Double { DecoderController.displayMaxFreqHz }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let xFor = { (freq: Double) in (freq - minFreq) / (maxFreq - minFreq) * width }

            ZStack(alignment: .topLeading) {
                Color(red: 0.02, green: 0.03, blue: 0.12)
                if let image = controller.waterfall.image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                }

                // Decode passband
                let low = max(controller.centerFreq - controller.bandwidth / 2, minFreq)
                let high = min(controller.centerFreq + controller.bandwidth / 2, maxFreq)
                Rectangle()
                    .fill(.white.opacity(0.12))
                    .frame(width: max(xFor(high) - xFor(low), 1))
                    .offset(x: xFor(low))
                Rectangle()
                    .fill(.red)
                    .frame(width: 1.5)
                    .offset(x: xFor(controller.centerFreq))

                frequencyScale(width: width, xFor: xFor)

                Text("\(Int(controller.centerFreq)) Hz")
                    .font(.caption.monospacedDigit().bold())
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.6), in: .rect(cornerRadius: 4))
                    .foregroundStyle(.white)
                    .offset(x: min(xFor(controller.centerFreq) + 6, width - 70), y: 22)
            }
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { value in
                    tune(to: minFreq + value.location.x / width * (maxFreq - minFreq))
                }
            )
            .onScrollWheel { delta in
                tune(to: controller.centerFreq + (delta > 0 ? CW.binResolution : -CW.binResolution))
            }
        }
        .clipped()
    }

    private func frequencyScale(width: Double, xFor: @escaping (Double) -> Double) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(stride(from: 200.0, through: 1400.0, by: 200.0)), id: \.self) { freq in
                Text("\(Int(freq))")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize()
                    .offset(x: xFor(freq) - 12, y: 3)
            }
        }
    }

    private func tune(to freq: Double) {
        // Snap to the model's 12.5 Hz bins.
        let snapped = (freq / CW.binResolution).rounded() * CW.binResolution
        controller.centerFreq = min(max(snapped, minFreq), maxFreq)
    }
}

private extension View {
    /// Reports vertical scroll-wheel steps over the view.
    func onScrollWheel(_ action: @escaping (Double) -> Void) -> some View {
        background(ScrollWheelCatcher(action: action))
    }
}

private struct ScrollWheelCatcher: NSViewRepresentable {
    let action: (Double) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.action = action
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.action = action
    }

    final class CatcherView: NSView {
        var action: ((Double) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window == window else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(point), event.scrollingDeltaY != 0 else { return event }
                self.action?(event.scrollingDeltaY)
                return nil
            }
        }
    }
}

#Preview {
    ContentView()
}
