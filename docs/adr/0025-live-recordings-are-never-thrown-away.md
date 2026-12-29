# 0025 — Live recordings are never thrown away

Status: Accepted (2026-12-29)

## Context

A failed or cancelled download leaves nothing behind ([0016](0016-intermedios-en-temporal-aislado.md)), which is
right for a video that can be downloaded again. A **live stream can't**, and Grabby treated it the same way.
Reproduced with a local live stream; in all three cases the whole recording was deleted:

- **Stopping a long one.** yt-dlp takes the stop as the normal end and rewrites the file several times, which
  takes minutes for several GB. After 5 s the cancel escalation killed it.
- **Quitting Grabby** while recording.
- **Pressing stop twice**, or once when the stream had already ended: the signal aborts that finishing.

## Decision

- yt-dlp says whether it is recording a live stream, and in which file (`--print before_dl:` with `is_live` and
  `filename`). `LiveRecording` then leaves a **marker file in the sandbox** with that name, so both survive a crash
  or quitting. Only files with that name are the recording: a page can also have left there half of a video that
  failed before.
- After a stop, a marked job is given time **while yt-dlp processes the recording and its sandbox keeps
  changing**. Only after `recordingStallSeconds` without that does the escalation continue: recording on isn't
  finishing, and with nothing recorded there is nothing to wait for. A stop is only signalled once, and not at all
  when the stream is already over.
- A page can hold several streams, and yt-dlp takes a stop as the end of one. The escalation ends the rest, a few
  seconds later: killing yt-dlp as it announces the next one orphaned the ffmpeg it was launching, which kept
  recording and held the slot. The marker is about the video in progress: one that isn't live removes it.
- When a marked run ends without delivering its recording, whatever the reason, **what was recorded is delivered**
  and the job counts as completed.
- **Quitting ends the recording**: once the child processes are dead, the manager moves the file and completes the
  job; the service starts no other attempt, which would take the file away first. After a crash the same happens at
  the next launch, instead of starting it again.
- Removing a recording from the list stops it, and its row stays until the file is saved.
- The row says that it is recording and for how long, and that it is finishing; the button stops **and saves**.
- ffmpeg connects by itself to a live stream, unlike to ordinary videos. The one shipped since 1.0.1 (9.1) checks
  HTTPS certificates, but looks for them in a folder of the machine that built it, so **no real stream could be
  recorded**. `BinaryLocator.childEnvironment` points it at the ones of macOS (`SSL_CERT_FILE`).

## Consequences

- A rescued recording usually ends in `.ts`: yt-dlp records HLS as MPEG-TS, playable even if cut short, under
  the name of the final file. It has no cover art or metadata, and QuickTime doesn't open it.
- Quitting doesn't wait or ask, and a stream that is still live is not resumed on reopening.
- Pausing the queue ([0011](0011-pausa-reanudar-cola.md)) also ends and saves a recording instead of re-queuing it.
- A finishing recording keeps its slot, so with one simultaneous download the queue waits for it.
- **Known limits** that come from how yt-dlp records: it writes the cover art into an MP4 in place, so quitting in
  that instant can damage the file; a stream over plain HTTP whose server can't resume is overwritten when it
  reconnects; and a live DASH stream is recorded as plain MP4, which can't be played if ffmpeg is killed before it
  writes the index: a crash, or quitting after several hours of recording, because `teardownGraceMilliseconds`
  isn't enough then.
- **Known limit** if Grabby quits while a page goes on after its recording was delivered: the file is in its folder,
  but the job doesn't point to it. It is queued again, or cancelled if it had been stopped.
- **Known limit** of a page with two live streams whose folder stops being writable after the first: the second
  takes over the marker, and the first can be lost.
- **Discarded — telling the recording by its dates**: the line can be read late, when its file already exists.
- **Discarded — turning the certificate check off**, as ffmpeg 8 did by default: anyone in the network could then
  replace the stream.
- **Discarded — a longer fixed limit**: any figure is too short for some recording and too long for a hang.
- **Discarded — converting the rescued file to MP4**: another long step that can fail, right after one did.
- **Discarded — embedding the cover art through a temporary file**: it would rewrite every ordinary download once
  more to protect that instant.
- **Discarded — keeping the partial file of every download**: it would fill the folder with useless files.

## Tests

`LiveRecordingTests`; `BinaryLocatorTests.ffmpegIsToldWhereTheSystemCertificatesAre`. Sabotage: see the index in
`CLAUDE.md`. After updating ffmpeg, record a real HTTPS stream: the tests use local ones.

## Code

`Grabby/Services/LiveRecording.swift`, `Grabby/Services/YTDLPService.swift` (`runDownload`,
`waitWhileFinishingRecording`), `Grabby/Services/DownloadManager.swift`, `Grabby/GrabbyApp.swift`,
`Grabby/Views/DownloadRow.swift`, `Grabby/Services/BinaryLocator.swift` (certificates).
