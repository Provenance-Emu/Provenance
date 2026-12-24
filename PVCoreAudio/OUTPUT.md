# Game audio output

Choose **Settings → Audio Engine → AVAudioEngine + DSP** and restart the game after changing the output mode. Stereo is the default. The DSP engine reads interleaved signed 8-bit or little-endian signed 16-bit PCM from buffer 0. Matching stereo rates bypass resampling.

| Source | Audio available to Provenance | Routing |
| --- | --- | --- |
| Thin libretro frontend | Stereo signed 16-bit, including cores that offer surround internally | Shared DSP graph |
| Mednafen | Mono or stereo according to the active module (`mednafen-src/src/git.h`, `soundchan`) | Shared DSP graph |
| Atari800 and ProSystem | Mono | Duplicate into left and right |
| Genesis Plus GX | Mono or stereo | Shared DSP graph |
| Azahar, FCEU, Gambatte, Mupen64Plus, PPSSPP, PicoDrive, Stella, TGBDual, VBA-M, emuThree, mGBA and Snes9x wrappers | Stereo declarations | DSP effects apply only when a wrapper feeds the ring |
| Dolphin | Its AVAudioEngine backend decodes matrix-encoded stereo to six speakers and can spatialize them on headphones | Native backend. Explicit OpenAL and Null choices take precedence. An in-process pass-through sends the front pair from the end of the native chain |

No audited bridge provides a discrete 5.1 or 7.1 stream to the ring. For future bridges, six channels must follow MPEG 5.1 A order and eight must follow MPEG 7.1 C order. Reorder other layouts before writing. Never put encoded Dolby or DTS packets into a PCM ring.

## Output behavior

- **5.1 speakers** requests six output channels. The shared engine expands stereo into front L/R, a quieter sum for center, silent LFE and opposite-polarity difference channels for surrounds. This is a simple upmix. Use stereo for an unmodified mix. The shared graph bypasses stereo inserts on multichannel paths.
- **Spatial headphones** uses an environment node with source channels anchored around the listener. Head tracking requires a compatible route, OS 18 or later on iOS or tvOS, and the Head Pose entitlement in the signed app. Unsupported tracking still allows fixed spatial rendering.
- **Audio Effects** applies the enabled built-ins in order, including the selected factory or saved preset. Use **Pause → Settings → Live Audio Effects** to resume play and edit the running chain. Changes persist automatically. Save a named preset to keep a copy. Dolphin loads them with either AVAudioEngine option. AVAudioEngine + DSP selects Dolphin’s AVAudioEngine backend even with an empty rack. Built-ins precede AUv3 inserts and the mixer send. With the standard engine, select Dolphin’s AVAudioEngine backend or start with effects enabled for live editing. Its native backend skips effects that reject the output format. Explicit OpenAL and Null backends bypass this chain.
- **Audio Unit effects** on iOS supports ordered stereo AUv3 inserts after the built-in chain. Save changes in the editor. The settings editor uses a separate instance. During gameplay, open **Pause → Settings → Live Audio Units** to resume playback and edit the running instances. Add installed effects from the list, swipe to remove, or use Edit to drag them into a new order. The live editor works with an empty rack on stereo routes and with Dolphin’s AVAudioEngine backend. Successful rack edits persist immediately. Bypass changes persist immediately. Tap Save to retain parameter edits across graph rebuilds. The shared engine restores property-list state or writable parameters. Dolphin restores archived state or applies writable parameters once per native instance, including after a route rebuild.
- **Send game audio to mixer** is opt-in in the full iOS App Store target. In the mixer, add **Provenance: Game Audio** as a generator, then return to the game. The host needs to keep playing in the background. The shared graph taps the front pair after effects and before local volume and spatial rendering. Dolphin sends after its native effects and spatial rendering. Lower local game volume to avoid doubling. Muting local monitoring does not mute the send. Turn the send off and restart playback to stop sharing.

## Device acceptance

1. Sign the full app and its `.mixer` extension with the same app group. Check that the generator appears in an AUv3 mixer. Test launch in either order, pause, stop, reconnect, and 44.1/48 kHz host rates.
2. Load two different AUv3 effects and two copies of the same effect. Save different presets, reorder, bypass, restart, and remove a plug-in. Check custom and generic editors. During gameplay, start empty, add two copies, adjust each independently, reorder them, toggle bypass, then remove both. Verify audio continues and the mixer still receives the processed front pair. Test both the shared graph and Dolphin, including after a route change.
3. Compare a known left/right test signal on speakers and headphones. On a six-channel HDMI route check center, rear polarity and silent LFE. Disconnect HDMI during playback and while paused.
4. On compatible AirPods compare fixed and tracked rendering while turning the head. Repeat with Dolphin using a game with matrix surround enabled. Confirm the receiver reports multichannel PCM and the headset follows movement.
