# DeepCW for macOS

A native macOS app that decodes Morse code (CW) in real time from any audio input on your Mac, such as a microphone, a USB radio interface or a virtual audio device. It uses a neural network to do the decoding.

![Screenshot](images/screenshot.png)

This app is a Swift port of [**web-deep-cw-decoder**](https://github.com/e04/web-deep-cw-decoder) by **e04**. The decoding method and the neural network model are e04's work. This project brings them to a native macOS app. See [Credits](#credits) below.

## Features

- **Neural-network CW decoding** using the original DeepCW English model. It is robust to weak signals, fading (QSB) and noise.
- **Choice of audio input:** any Core Audio input device can be used, and the list updates as devices are connected or removed.
- **Waterfall display** from 100 to 1500 Hz. Click or drag to tune the decoder to a signal, and use the scroll wheel to fine-tune in 12.5 Hz steps.
- **Selectable decode bandwidth:** 100, 150, 250, 500 or 800 Hz.
- **Streaming transcript:** text becomes final at word gaps. Text that may still change is shown dimmed.
- Copy (toolbar) and Clear (⌘K) for the decoded text, and Start/Stop with ⌘R.

## How it works

The decoding pipeline is a direct port of the original TypeScript code:

1. **Capture:** audio from the selected device is converted to mono at 9600 Hz (first channel only).
2. **Spectrogram:** a short-time Fourier transform with a 768-point FFT, 144-sample hop and Hann window (12.5 Hz bins). The chosen band is shifted to the model's 800 Hz centre and cropped to 65 bins. It is then normalized with the model's "noise q90 log1p" scheme.
3. **Inference:** the spectrogram goes into the DeepCW ONNX model, run with ONNX Runtime. The model outputs a probability for each of 42 characters at every time step.
4. **CTC decoding:** greedy CTC decoding turns these into characters, word spaces and the time span of each character.
5. **Streaming:** about once a second, up to 30 seconds of audio that hasn't been finalized yet is decoded again. When the model finds a word space safely inside the analysed audio, the text before it is committed and that audio is dropped.

| File | Ported from |
| --- | --- |
| `Spectrogram.swift` | `src/const.ts`, `src/stft.ts`, `src/utils/spectrogramUtils.ts` |
| `CTCDecoder.swift` | `src/const.ts` (vocabulary), `src/utils/textDecoder.ts` |
| `CWModel.swift` | `src/workers/inferenceWorker.ts` |
| `StreamingDecoder.swift` | `src/hooks/useStreamingDecode.ts` |
| `AudioInput.swift`, `Waterfall.swift`, `DecoderController.swift`, `ContentView.swift` | New for macOS (Core Audio / AVAudioEngine / SwiftUI) |

### Differences from the web version

- English decoding only. The Japanese model is not part of the source repository.
- Not ported: pileup (multi-signal) mode, neural noise-reduction audio pass-through, and the benchmark panel.
- Changing the frequency or bandwidth applies from the next decode pass. Unlike the web version, it does not discard the audio waiting to be decoded.

## Requirements

- macOS 27 or later
- Xcode 27 or later to build

## Building

1. Open `DeepCW.xcodeproj` in Xcode.
2. Xcode resolves the [ONNX Runtime Swift package](https://github.com/microsoft/onnxruntime-swift-package-manager) automatically.
3. Build and run the **DeepCW** scheme.

The first time you press Start, macOS asks for microphone permission. Without it, the app can't read any audio input. If you declined, re-enable it in **System Settings › Privacy & Security › Microphone**.

### Debug file decoding

Debug builds can decode a WAV file without the UI. They print the result and exit:

```sh
DEEPCW_DECODE_WAV=/path/to/cw.wav DEEPCW_FREQ=700 \
  path/to/DeepCW.app/Contents/MacOS/DeepCW
```

The app is sandboxed, so for arbitrary file paths build with `ENABLE_APP_SANDBOX=NO`.

## Credits

### DeepCW by e04

All credit for the CW decoding method, the signal processing design and the trained neural network goes to **e04**, the author of DeepCW.

- **web-deep-cw-decoder:** <https://github.com/e04/web-deep-cw-decoder>. This is the source of this port. The decoding pipeline, streaming logic, constants and character set all come from it, and the bundled model `DeepCW/Model/model_en.onnx` is the English model from its `public/models/en/` directory.
- **DeepCW (web app):** <https://deepcw.cc/>
- **DeepCW Engine:** <https://github.com/e04/deepcw-engine>. This is the model and reference implementation.
- Related projects by the same author: [DeepRTTY](https://github.com/e04/DeepRTTY) and [HamNoise](https://github.com/e04/HamNoise).

web-deep-cw-decoder is released under the MIT License, Copyright (c) 2026 e04. A copy of that licence is included at [`DeepCW/Model/DeepCW-web-LICENSE.txt`](DeepCW/Model/DeepCW-web-LICENSE.txt) and is bundled inside the app.

If you find DeepCW useful, please star and support the [original project](https://github.com/e04/web-deep-cw-decoder).

### Third-party software

- **[ONNX Runtime](https://github.com/microsoft/onnxruntime)** by Microsoft, which runs the model. MIT License. It is included via [onnxruntime-swift-package-manager](https://github.com/microsoft/onnxruntime-swift-package-manager).
- Apple's Accelerate (vDSP), AVFoundation, Core Audio and SwiftUI frameworks.

### This port

Ported to Swift/macOS by Peter B Marks, VK3TPM, with the help of Claude Code (Anthropic).

## License

MIT License. See [`LICENSE`](LICENSE). The port is © 2026 Peter B Marks. The original decoder and model are © 2026 e04, and that copyright notice is kept as the MIT License requires.
