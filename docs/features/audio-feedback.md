# Simulator audio and A/V recording

Owns the long-term contracts for `audio status`, `audio capture`, and `record`.
The [Swift recording API](automation.md#record-audio-and-video) uses the same recorder.

## Invariants

- `audio status` reads the current AVP Simulator input/output route and
  available host devices. Fail on lookup errors rather than substituting
  cached data or plists.
- `audio capture` captures only the set of audio processes belonging to
  the current AVP Simulator at startup. The native tap is refreshed when
  an existing member starts producing audio later. New processes do not
  join the set, and other Mac Apps are excluded.
- `record` reads the single AVP Simulator's native framebuffer directly
  and shares the same audio capture implementation. It does not run
  `simctl recordVideo`, create another audio backend, or capture the desktop.
- Defaults: fit within 1920×1080 without upscaling, target 30 fps, HEVC,
  and target video bitrate 4 Mbit/s. VideoToolbox scales before encoding
  while preserving aspect ratio and verified color information.
  Each frame is hardware-encoded once. `--native` uses original pixel
  dimensions and display refresh rate, with real-time lossy encoding.
  For example, a 3840×2160, 60 Hz source targets 32 Mbit/s by default.
  Custom fps cannot exceed actual refresh rate; do not interpolate or
  repeat frames to inflate the count. Publish only a decodable two-track
  MOV whose tracks end at the same integer PCM sample time.
- These operations do not change the user's input/output route, so failure
  and interruption require no route restoration.
- Roamer requires macOS 26.6+, Xcode 27+, and a visionOS 27+ Simulator.
  Earlier availability of CoreAudio Process Tap is not a product
  compatibility baseline.

## Capture state and recovery

CoreAudio Process Tap captures PCM from the selected Simulator sources.
HostRoute provides route state only. Audio capture, real-time video encoding,
and container writing each own their resources. Release this operation's
tap, aggregate, encoder, and writer on stop, interruption, or failure.
Do not fall back to host recording.

Refresh the tap only for original process identities. Do not add new
processes after an original object exits. When enumerating, registering,
or unregistering listeners, treat an object as retired only when HAL
reports BadObject and the current process list confirms its absence.
Preserve other errors. Stop refresh before cleaning up IOProc and writer.
Write failure or sustained lack of audio-frame progress fails the capture;
do not wait indefinitely.

The sole direct-recording video source is the CoreSimulator main display
IOSurface. Verify private protocol/selector ABI, unique main display,
boot and surface identity, dimensions, BGRA SDR color, and refresh rate.
Check source identity on an independent queue during capture. Fail on
source changes instead of rebinding to unknown content. Unknown pixel
formats and HDR sources are not supported; do not modify display settings.

Read the shared surface through ABI-verified native SimScreen frame
notifications. Frame notification, audio callback, encoding, and
container writing are independent. Sample against the host clock when
reducing frame rate. VideoToolbox converts pixels directly into the
compression session's source NV12 pool at the target dimensions, rather
than using a separate producer pool that may require an internal copy.
Discard a snapshot if its seed changes during copying; never pass a
mutable source surface to the encoder. Reuse an already captured immutable snapshot when its seed
is unchanged. Native notifications have no presentation timestamp;
use the actual snapshot host time. Record notification counts, dropped
frames, and maximum frame gap.

Create and prepare the hardware compression session on its owned serial
queue, separate from the MOV writer. Use the source pool it provides
through `VTCompressionSessionGetPixelBufferPool`. VideoToolbox performs
one hardware encoding pass per frame on the same queue. AVAssetWriter
writes compressed samples in submission order and PCM16 into the same MOV in real time.
Bound pending PCM and compressed samples to two seconds and bound the
pixel-buffer pool; do not grow memory with recording duration.

At normal completion, stop capture and release cached snapshots, submit
the finite captured tail, and request native encoder drain once. Each
media input finishes as soon as its own samples are exhausted, independently of the other track. Keep native submission,
drain and invalidation ordered on the encoder queue. Completion requires
the writer and encoder to finish; report queue state on drain timeout and
report native teardown failure separately. A stalled native encoder can
still prevent a successful recording. Report preparation and release
timeouts explicitly; do not block the writer queue on native compression
session calls. Never retry input or substitute software encoding. Average bitrate is a soft target, with a one-second limit of
150% of the target bitrate. Verify and publish the same MOV without
transcoding.

SIGINT/SIGTERM and Task cancellation do not publish `completed`.
Retain available WAV, partial files, and failure manifests. Before media
writes, allocate a small terminal-manifest reserve on the same output
volume; release it after closing media so a failed manifest can still
be published atomically if the disk fills. No reserve file remains after
successful completion or handled failure. Volume removal, permission
revocation, and SIGKILL are outside guaranteed cleanup conditions.

## Outputs and states

Use a new output directory for `audio capture`:

- `audio.wav`: captured PCM.
- `audio.json`: authoritative source, format, route, and timing information.

Publish `audio.json state=recording` only after the first actual audio
arrives. Duration follows the actual sample count. Round fixed-duration
requests up to one PCM sample and trim the final HAL buffer to the
target. WAV and MOV receive the same samples. Use RF64 WAV if ordinary
RIFF cannot represent the requested PCM size. SIGINT/SIGTERM stop this
capture, preserve available evidence, and clean up owned resources.

For `record`, write `recording.partial.mov` in the new directory in real
time. Do not generate a second raw video. After verifying both tracks,
dimensions, codec, and time window, rename that file to `recording.mov`.
Retain the PCM WAV during recording for audio evidence and failure
diagnostics. Remove it on success unless `--keep-raw` is specified.
By default, successful output contains only `recording.mov`,
`recording.json`, and `audio.json`. Scaling occurs after capture and
before encoding; it does not lower the Simulator rendering resolution.

- `recording.json` schemaVersion 3 records actual media paths, source
  framebuffer, target fps/bitrate, final format and size, audio first
  sample host time, video first sample offset, actual frame count, drops,
  and write statistics. It no longer describes intermediate video,
  recording subprocesses, or post-capture video trimming.
- `audio.json` schemaVersion 2 remains authoritative for audio source,
  format, route, and timing. Omit `audioFile` when WAV is removed.
- Publish `state=recording` after both video snapshot and actual audio
  are ready.
- `state=finalizing` means the finished movie has been verified and
  published and the intermediate WAV is being cleaned up. It is not
  operation completion. Cleanup failure reports `failed` and preserves
  actual remaining evidence. Publish `completed` only after publication
  and cleanup both succeed.

The first actual PCM host time is the audio origin; video snapshots use
the same host clock. Fixed-duration capture ends at the actual PCM sample
count. Normal early completion uses the number of received audio frames
to define the shared window. The first video snapshot comes from the image
displayed before audio begins, or a real first frame within tolerance.
Use an older snapshot outside tolerance only if source identity and
IOSurface seed prove it is unchanged; otherwise fail explicitly.

Even a request shorter than one video period does not wait for the next
frame. Encoded video does not extend beyond accepted PCM. Both tracks
end precisely at an integer sample time.

After `recording.json` reaches `state=recording`, send SIGUSR1 to the
Roamer process identified by `recordingProcessPID` to finish normally
before the requested duration. SIGINT/SIGTERM cancel. Early completion
during preparation fails explicitly. `completionReason` distinguishes
duration reached from requested completion.

## Private interface boundaries

Route state comes exclusively from current CoreSimulator HostRoute.
Fail fast on incompatible protocols or selectors; do not infer routes
from KVC, Device Hub text, Apple plists, or stale results.

CoreAudio Process Tap owns PCM; HostRoute reports routes only.
Transient AudioObjectIDs, taps, aggregates, IOSurfaces, and writer state
are not stored in `SimulatorStateStore`.

## Verification

Real acceptance covers:

- Capturing the Simulator tone and rejecting host interference.
- No owned resources remaining after normal completion, SIGUSR1 early
  completion, SIGINT/SIGTERM cancellation, and source exit.
- Decodable, synchronized A/V. Local native media integration regressions
  cover IOSurface snapshot ownership, H.264, HEVC, PCM16, dynamic images,
  actual ending time windows, dimensions, sampling statistics, WAV cleanup,
  invalid arguments, clock errors, and cancellation.
- Unchanged audio route, foreground macOS App, and host pointer.

See [Testing and acceptance](../testing.md).
