//
//  FormatPicker.swift
//  Grabby
//
//  Format/quality controls. The QuickTime-vs-4K toggle materializes ADR-0004: H.264 by default for
//  QuickTime compatibility, with an opt-in to AV1/VP9 for higher resolutions.
//

import SwiftUI

/// The quality asked for is above what H.264 usually offers, and 4K is off (ADR-0004).
struct QualityNotice: View {
    var body: some View {
        Label {
            Text("It will probably be downloaded at 1080p. Above that, YouTube usually has only AV1/VP9, and “Allow 4K” is off.")
                .foregroundStyle(.secondary)
        } icon: {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
        }
        .font(.caption)
        .fixedSize(horizontal: false, vertical: true)   // in full: cut short, it lost the part that matters
    }
}

struct FormatPicker: View {
    @Bindable var composer: Composer
    /// Analyzed metadata, used to offer only the resolutions this video actually has and to show
    /// size estimates.
    var metadata: VideoMetadata?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Format", selection: $composer.kind) {
                ForEach(DownloadKind.allCases) { kind in
                    Label(kind.displayName, systemImage: kind.systemImage).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch composer.kind {
            case .video: videoControls
            case .audio: audioControls
            }

            extras
        }
    }

    @ViewBuilder private var extras: some View {
        DisclosureGroup("More options") {
            VStack(alignment: .leading, spacing: 8) {
                if composer.kind == .video || composer.audioFormat.supportsCoverArt {
                    Toggle("Embed cover art", isOn: $composer.embedThumbnail)
                }
                Toggle("Embed metadata and chapters", isOn: $composer.embedMetadata)
                if composer.kind == .video {
                    Toggle("Download subtitles", isOn: $composer.downloadSubtitles)
                    if composer.downloadSubtitles {
                        Picker("Subtitle language", selection: $composer.subtitleLanguage) {
                            ForEach(SubtitleLanguage.common) { language in
                                Text(language.name).tag(language.code)
                            }
                        }
                        .frame(maxWidth: 220)
                    }
                }
            }
            .toggleStyle(.checkbox)
            .padding(.top, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.callout)
    }

    private var availableQualities: [VideoQuality] {
        metadata?.availableQualities ?? VideoQuality.allCases
    }

    private func qualityLabel(_ quality: VideoQuality) -> String {
        guard let metadata,
              let bytes = metadata.estimatedVideoBytes(maxHeight: quality.maxHeight,
                                                       preferH264: !composer.allowAV1VP9)
        else { return quality.displayName }
        return String(localized: "\(quality.displayName) · ~\(Display.bytes(bytes))")
    }

    private func audioLabel(_ rate: Int) -> String {
        guard let bytes = metadata?.estimatedAudioBytes(bitrateKbps: rate) else { return String(localized: "\(rate) kbps") }
        return String(localized: "\(rate) kbps · ~\(Display.bytes(bytes))")
    }

    @ViewBuilder private var videoControls: some View {
        HStack {
            Picker("Quality", selection: $composer.quality) {
                ForEach(availableQualities) { quality in
                    Text(qualityLabel(quality)).tag(quality)
                }
            }
            .fixedSize()

            Picker("Container", selection: $composer.videoContainer) {
                ForEach(VideoContainer.allCases) { Text($0.rawValue.uppercased()).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            Spacer()
        }
        Toggle("Allow 4K (AV1/VP9)", isOn: $composer.allowAV1VP9)
            .toggleStyle(.switch)

        if !composer.allowAV1VP9 && composer.quality.typicallyRequiresAV1VP9 {
            QualityNotice()
        } else if composer.allowAV1VP9 {
            Label("AV1/VP9 may not play in QuickTime Player.", systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var audioControls: some View {
        HStack {
            Picker("Format", selection: $composer.audioFormat) {
                ForEach(AudioFormat.allCases) { Text($0.displayName).tag($0) }
            }
            .frame(maxWidth: 170)

            if composer.audioFormat.appliesBitrate {
                // MP3 is the only format re-encoded to a lossy target → the bitrate applies (ADR-0014).
                Picker("Bitrate", selection: $composer.audioBitrateKbps) {
                    ForEach(Constants.audioBitratesKbps, id: \.self) { rate in
                        Text(audioLabel(rate)).tag(rate)
                    }
                }
                .frame(maxWidth: 200)
            } else if composer.audioFormat.isLossless {
                Text("Lossless").font(.caption).foregroundStyle(.secondary)
            } else {
                // Opus/M4A: yt-dlp copies YouTube's native stream, so there's no bitrate to choose —
                // when the video has that stream, which a list or batch can't tell in advance.
                Group {
                    switch metadata?.canCopyAudio(as: composer.audioFormat) {
                    case true?: Text("Original quality (copy without re-encoding)")
                    case false?: Text("Re-encoded (this video has no audio in this format)")
                    case nil: Text("Original quality when the video offers this format")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }

        if composer.audioFormat.isLossless {
            Label("YouTube audio is already compressed (Opus/AAC). FLAC/WAV won't improve quality, they just take up far more space. Useful only if you're going to edit.", systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if composer.audioFormat == .opus {
            // The file is correct (verified: right duration + embedded cover), but macOS can't read the
            // Ogg/Opus container — Spotlight returns a null duration and ignores the cover, so Finder/
            // Music/QuickTime render it wrong. M4A is Apple-native and shows everything (ADR-0014).
            Label("macOS apps (Finder, Music, QuickTime) don't show Opus cover art or duration — the file is fine, but choose M4A for Apple apps.", systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }
}
