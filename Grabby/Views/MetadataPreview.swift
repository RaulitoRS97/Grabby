//
//  MetadataPreview.swift
//  Grabby
//
//  Shows the analyzed video's thumbnail + key metadata. Plain content card — no Liquid Glass
//  (glass is reserved for floating controls, per ADR-0004 UI rules / Apple HIG).
//

import SwiftUI

struct MetadataPreview: View {
    let metadata: VideoMetadata

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            thumbnail
            VStack(alignment: .leading, spacing: 4) {
                Text(metadata.title)
                    .font(.headline)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)   // or it gives up its second line for lack of height
                if let channel = metadata.channel ?? metadata.uploader {
                    Text(channel).font(.subheadline).foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    Label(metadata.durationString, systemImage: "clock")
                    if let views = Display.viewCount(metadata.viewCount) {
                        Text("·"); Text(views)
                    }
                    if let date = Display.uploadDate(metadata.uploadDate) {
                        Text("·"); Text(date)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(.background.secondary, in: .rect(cornerRadius: 12))
    }

    @ViewBuilder private var thumbnail: some View {
        let width: CGFloat = 120, height: CGFloat = 68
        if let urlString = metadata.thumbnailURL, let url = URL(string: urlString) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().aspectRatio(contentMode: .fill)
                case .failure:
                    placeholder
                default:
                    ProgressView()
                }
            }
            .frame(width: width, height: height)
            .clipShape(.rect(cornerRadius: 8))
        } else {
            placeholder.frame(width: width, height: height)
        }
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(.quaternary)
            .overlay(Image(systemName: "film").foregroundStyle(.secondary))
    }
}
