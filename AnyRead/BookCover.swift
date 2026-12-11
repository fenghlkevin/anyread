import SwiftUI

struct BookCover: View {
    let book: Book
    let availability: BookAvailability
    var showsTitle = true

    private struct Artwork {
        let asset: String
        let paper: Color
        var fillsCover = false
    }

    private static let artworks = [
        Artwork(asset: "ShelfCoast", paper: Color(red: 0.83, green: 0.90, blue: 0.93)),
        Artwork(asset: "ShelfGarden", paper: Color(red: 0.97, green: 0.94, blue: 0.86)),
        Artwork(asset: "ShelfHills", paper: Color(red: 0.98, green: 0.88, blue: 0.79)),
        Artwork(asset: "ShelfMoon", paper: Color(red: 0.84, green: 0.82, blue: 0.93)),
        Artwork(asset: "ShelfValley", paper: Color(red: 0.88, green: 0.93, blue: 0.89), fillsCover: true),
        Artwork(asset: "ShelfMagnolia", paper: Color(red: 0.97, green: 0.90, blue: 0.90), fillsCover: true),
        Artwork(asset: "ShelfDunes", paper: Color(red: 0.96, green: 0.90, blue: 0.81), fillsCover: true),
        Artwork(asset: "ShelfRain", paper: Color(red: 0.88, green: 0.92, blue: 0.96), fillsCover: true),
        Artwork(asset: "ShelfBamboo", paper: Color(red: 0.87, green: 0.92, blue: 0.84), fillsCover: true),
        Artwork(asset: "ShelfSnow", paper: Color(red: 0.87, green: 0.90, blue: 0.95), fillsCover: true),
        Artwork(asset: "ShelfLighthouse", paper: Color(red: 0.97, green: 0.88, blue: 0.83), fillsCover: true),
        Artwork(asset: "ShelfGinkgo", paper: Color(red: 0.96, green: 0.92, blue: 0.82), fillsCover: true),
        Artwork(asset: "ShelfLanterns", paper: Color(red: 0.93, green: 0.88, blue: 0.94), fillsCover: true),
        Artwork(asset: "ShelfLotus", paper: Color(red: 0.86, green: 0.94, blue: 0.92), fillsCover: true)
    ]

    private var artwork: Artwork {
        let former = Int((UInt32(book.id.prefix(8), radix: 16) ?? 0) % 4)
        let seed = UInt32(book.id.suffix(8), radix: 16) ?? 0
        let choices = Self.artworks.count
        // Offset away from the old cover while keeping the result stable across devices.
        return Self.artworks[(former + 1 + Int(seed % UInt32(choices - 1))) % choices]
    }

    var body: some View {
        let cover = artwork
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                cover.paper
                if cover.fillsCover {
                    Image(cover.asset)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                    if showsTitle {
                        LinearGradient(colors: [cover.paper.opacity(0.92), cover.paper.opacity(0)],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: geometry.size.height * 0.64)
                    }
                } else {
                    Image(cover.asset)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height * (showsTitle ? 0.57 : 0.70),
                               alignment: .bottom)
                        .clipped()
                        .mask {
                            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.32)],
                                           startPoint: .top, endPoint: .bottom)
                        }
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }

                if showsTitle {
                    Text(book.title)
                        .font(.system(size: 14, weight: .semibold, design: .serif))
                        .lineLimit(3)
                        .minimumScaleFactor(0.85)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Color(red: 0.16, green: 0.18, blue: 0.16))
                        .padding(.horizontal, 9)
                        .padding(.top, 15)
                }
            }
        }
        .clipShape(.rect(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.black.opacity(0.10), lineWidth: 0.5) }
        .overlay(alignment: .bottomTrailing) {
            Label(availability.title, systemImage: availability.symbol)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.primary)
                .symbolRenderingMode(.hierarchical)
                .labelStyle(AvailabilityLabelStyle(availability: availability))
                .padding(.horizontal, 5)
                .padding(.vertical, 4)
                .background(.regularMaterial, in: .capsule)
                .padding(5)
        }
        .shadow(color: .black.opacity(0.14), radius: 3, x: 0, y: 2)
        .accessibilityHidden(true)
    }
}

private struct AvailabilityLabelStyle: LabelStyle {
    let availability: BookAvailability

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.foregroundStyle(symbolColor)
            configuration.title
        }
        .fixedSize()
    }

    private var symbolColor: Color {
        switch availability {
        case .downloaded: .green
        case .downloading: .blue
        case .cloud: .secondary
        case .missing: .orange
        }
    }
}

struct BookFormatBadge: View {
    let format: BookFormat

    var body: some View {
        Text(format.label)
            .font(.system(size: 9, weight: .semibold, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(Color.secondary.opacity(0.10), in: .rect(cornerRadius: 4))
            .fixedSize()
    }
}
