import ActivityKit
import Foundation

/// Datos que comparten la app y la Actividad en vivo (lo que se ve en CarPlay).
struct LyricsAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var current: String
        var next: String
        var title: String
        var artist: String
        var isPlaying: Bool
        /// 0 = chico, 1 = mediano, 2 = grande
        var textSize: Int? = nil
        var showNext: Bool? = nil
        /// Colores de la portada en hexadecimal ("E8386B"); nil = fondo negro.
        var colors: [String]? = nil
        var darkText: Bool? = nil
    }

    var appName: String
}
