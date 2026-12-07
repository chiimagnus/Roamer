# Recording and audio

Read the selected executable's help before capture. Recording options,
manifest schemas, and early-finish support differ between builds.

## Select the evidence

- `roamer audio status` queries routes without changing them.
- `roamer audio capture 5 "$out/audio"` captures Simulator-only PCM and metadata.
  The source process set is fixed at startup, so prepare the target app first.
  This is the Simulator output, not an isolated app track.
- `roamer record 10 "$out/movie"` records audio and video for a bounded duration.
  Prepare the scene before recording; avoid unrelated setup, waiting, and exit.
  Use a whole performance only when the whole performance is the evidence.
- On builds supporting the new recording options, prefer the compact default.
  Use `--native` for necessary original-pixel detail or display refresh rate,
  not as a claim of lossless encoding or achieved fps. Do not combine native
  mode with custom size, fps, or bitrate. Retain raw PCM with `--keep-raw`
  only when the separate audio evidence is needed.

Use new output directories beneath an existing task-owned parent.

## Finish a recording early

Use this flow only if the selected executable's help explicitly documents
SIGUSR1 early completion. Otherwise use a fixed duration.

1. Start a recording as an owned background process with a bounded duration.
   Retain the actual Roamer process identity and the ability to wait for it.
   If launching directly from a persistent shell, use
   `roamer record 30 "$out/movie" &` and retain `$!` in that shell.
2. Wait, with a deadline, for the new `recording.json` to report
   `state=recording` and `recordingProcessPID` matching the owned live process.
   Do not perform the timed action while the recorder is still preparing.
3. Perform the action. If the recorder is still running and its current
   manifest and process identity match, send SIGUSR1 to that process.
   Never signal a PID read from a stale manifest or an unrelated process.
   SIGINT and SIGTERM cancel recording; they are not successful early finish.
4. Wait for exit. If it has already completed, inspect its output without
   sending a signal. Treat preparation failure or timeout as failure;
   stop only the recording owned by this task.

## Verify the captured result

Check process exit and the final manifest, not just a file's existence.
For the current recording schema, `finalizing` is intermediate and
`completed` means publication and cleanup succeeded. Use `finalRecordingFile`
and the actual file referenced by the manifest; do not require diagnostic WAV
when raw audio was not requested. Keep `audio.json` as the audio metadata.

Use the recorded schema and a media reader such as ffprobe when available
to verify the relevant tracks, actual duration, frame count, and content.
Independently decode the necessary audio and video for synchronization or
motion acceptance. A silent track does not prove an audible performance.
Preserve informative failure evidence without retaining redundant temporary
media. See the [audio and recording guide](https://github.com/chiimagnus/Roamer/blob/main/docs/features/audio-feedback.md)
for detailed state, format, timing, and cleanup contracts.
