# Multichannel regression checks
- CheckMulti: builds against MusicStereoLayout; tests standard Apple layouts, canonical FLAC channel ordering, fixed headroom, exact bounded PCM transform and non-finite input rejection.
- CheckDecode: builds against MusicAlignmentAudioClip plus its normal dependencies; uses the repository's existing non-musical FLAC test fixture to derive a bounded 6-channel FLAC in a temporary path; checks the actual decoder returns finite stereo PCM and the expected frame count. This fixture is not bundled or played.
- The existing StreamingPlaybackTests/MusicSingingMixerTests.swift additionally verifies six-channel passthrough, front L/R singing playback and restoration at full vocal gain.
