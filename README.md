# Murmur

A small Mac menu bar app that types what you say, wherever your cursor is. Speech is recognized on your Mac, in English and Albanian (shqip), and the words appear while you speak.

| Shortcut | Language |
|---|---|
| ⌘⇧Space | English |
| ⌃⇧Space | Albanian |

Tap to start and tap again to finish, or hold while you speak. Esc stops.

## Install

You need a Mac with Apple silicon, macOS 14 or later, and Xcode with Swift 6.2 or later.

```sh
git clone https://github.com/elbani/murmur.git
cd murmur
./build.sh --install
open ~/Applications/Murmur.app
```

Allow **Microphone** and **Accessibility** when macOS asks. Without Accessibility, Murmur copies the text instead of typing it.

Each language downloads its model (about 600 MB) from Hugging Face on first use. The first load can take a minute or two while macOS prepares the model.

macOS ties permissions to the app's signature. To keep them when you rebuild, put the name of a code signing certificate in a file called `.signing-identity`.

## Privacy

Audio is never saved and never leaves your Mac. The only network use is downloading the models.

Dictated text is saved as plain text in `~/Library/Application Support/Murmur/History`. You can turn this off or clear it in the menu.

## Limits

- Albanian is less accurate than English: about 22% of words were wrong on 90 VoxForge recordings from nine sets. It works best with short pauses between sentences.
- Dictation stops when you switch apps, but not when you switch windows, tabs or fields within an app.
- To change the shortcuts, edit `Language.shortcut` in `Sources/Murmur/main.swift`.

## Test with a recording

```sh
~/Applications/Murmur.app/Contents/MacOS/Murmur --stream recording.wav
MURMUR_LANGUAGE=sq ~/Applications/Murmur.app/Contents/MacOS/Murmur --stream recording.wav
```

## Credits and licences

Murmur's code is under the [MIT licence](LICENSE). The models are not part of this repository and have their own terms:

- English: [Parakeet Unified EN 0.6B](https://huggingface.co/nvidia/parakeet-unified-en-0.6b) by NVIDIA, [converted to Core ML](https://huggingface.co/FluidInference/parakeet-unified-en-0.6b-coreml) by FluidInference. See both pages for the terms.
- Albanian: [Whisper large-v3-turbo fine-tuned](https://huggingface.co/Flutra/whisper-large-v3-turbo-sq-v2) by Flutra, [converted to Core ML](https://huggingface.co/antonbanderi/fjale) by antonbanderi. The fine-tune states no licence, so ask its author before using it commercially or redistributing it.

Built with [FluidAudio](https://github.com/FluidInference/FluidAudio) and [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift).
