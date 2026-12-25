# AudioStreaming

Source: https://github.com/dimitris-c/AudioStreaming
Version: 1.2.8 (`4d9bb98aed4c4a3962fb31d4f7bb44c6696610de`)
License: MIT. See [AudioStreaming-LICENSE](AudioStreaming-LICENSE).

The retained iOS audio decoder/playback implementation is under `Sources/HapticEngineCore/Core/Player/Streaming`. The inherited MeloX patches cover packet-accurate seeks, buffering, codec priming and remainder trimming, final packet flushing, and sample-rate/channel preservation. The project's playback engine is used for local music. Synthetic audio test fixtures are under `Tests/StreamingPlaybackTests/Fixtures`. Retain upstream authorship and MIT notices.
