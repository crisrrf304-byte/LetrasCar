import ActivityKit
import SwiftUI
import WidgetKit

@main
struct LetrasWidgetBundle: WidgetBundle {
    var body: some Widget {
        LyricsLiveActivity()
    }
}

struct LyricsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LyricsAttributes.self) { context in
            LyricsActivityView(state: context.state)
                .activityBackgroundTint(Theme(state: context.state).baseColor)
                .activitySystemActionForegroundColor(Theme(state: context.state).text)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "music.note")
                        .foregroundStyle(Theme(state: context.state).accent)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.title)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(context.state.current)
                            .font(.headline)
                            .lineLimit(2)
                            .minimumScaleFactor(0.6)
                        if !context.state.next.isEmpty {
                            Text(context.state.next)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                Image(systemName: "music.note")
                    .foregroundStyle(Theme(state: context.state).accent)
            } compactTrailing: {
                Text(context.state.current)
                    .font(.caption2)
                    .lineLimit(1)
                    .frame(maxWidth: 90)
            } minimal: {
                Image(systemName: "music.note")
                    .foregroundStyle(Theme(state: context.state).accent)
            }
        }
        // .small es el tamaño que usan CarPlay y el Apple Watch.
        .supplementalActivityFamilies([.small, .medium])
    }
}

// MARK: - Colores

extension Color {
    init?(hex: String) {
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }
}

/// Decide fondo y colores de texto según la portada del disco.
struct Theme {
    let colors: [Color]
    let darkText: Bool

    init(state: LyricsAttributes.ContentState) {
        let parsed = (state.colors ?? []).compactMap(Color.init(hex:))
        if parsed.count >= 2 {
            colors = parsed
            darkText = state.darkText ?? false
        } else {
            colors = [Color(red: 0.08, green: 0.08, blue: 0.09), .black]
            darkText = false
        }
    }

    var baseColor: Color { colors.last ?? .black }
    var text: Color { darkText ? Color(red: 0.08, green: 0.06, blue: 0.1) : .white }
    var secondaryText: Color { text.opacity(darkText ? 0.6 : 0.62) }
    var accent: Color { colors.first ?? .green }

    var background: some View {
        ZStack {
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            // Velo suave para que el texto siempre se lea bien.
            (darkText ? Color.white.opacity(0.12) : Color.black.opacity(0.28))
        }
    }
}

// MARK: - Vistas

struct LyricsActivityView: View {
    let state: LyricsAttributes.ContentState
    @Environment(\.activityFamily) private var family

    private var theme: Theme { Theme(state: state) }

    var body: some View {
        Group {
            if family == .small {
                smallView
            } else {
                mediumView
            }
        }
        .background(theme.background)
    }

    private var baseSize: CGFloat {
        switch state.textSize ?? 1 {
        case 0: return 17
        case 2: return 26
        default: return 21
        }
    }

    /// Si la línea es larga, se oculta la siguiente para darle todo el espacio.
    private var nextVisible: Bool {
        (state.showNext ?? true) && !state.next.isEmpty && state.current.count <= 40
    }

    /// Vista compacta (CarPlay): la línea actual se achica sola hasta caber completa.
    private var smallView: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(state.current)
                .font(.system(size: baseSize, weight: .bold, design: .rounded))
                .foregroundStyle(theme.text)
                .lineLimit(nextVisible ? 3 : 5)
                .minimumScaleFactor(0.4)
                .id(state.current)
                .transition(.push(from: .bottom))
            if nextVisible {
                Text(state.next)
                    .font(.system(size: baseSize * 0.62, weight: .medium, design: .rounded))
                    .foregroundStyle(theme.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .id("next-" + state.next)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(10)
    }

    /// Vista de pantalla bloqueada.
    private var mediumView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: state.isPlaying ? "music.note" : "pause.fill")
                Text(state.artist.isEmpty ? state.title : "\(state.title) · \(state.artist)")
                    .lineLimit(1)
            }
            .font(.caption)
            .foregroundStyle(theme.secondaryText)

            Text(state.current)
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundStyle(theme.text)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .id(state.current)
                .transition(.push(from: .bottom))

            if !state.next.isEmpty {
                Text(state.next)
                    .font(.system(size: 15, weight: .medium, design: .rounded))
                    .foregroundStyle(theme.secondaryText)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }
}
