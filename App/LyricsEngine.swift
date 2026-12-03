import ActivityKit
import Foundation
import UIKit

/// Coordina todo: consulta Spotify, baja la letra, calcula la línea actual
/// y la envía a la Actividad en vivo (Pantalla bloqueada, Dynamic Island y CarPlay).
@MainActor
final class LyricsEngine: ObservableObject {
    @Published private(set) var nowPlaying: NowPlaying?
    @Published private(set) var lines: [LyricLine] = []
    @Published private(set) var plainLyrics: String?
    @Published private(set) var currentIndex: Int?
    @Published private(set) var status = "Detenido"
    @Published private(set) var isRunning = false
    /// Datos para saber por qué se pega la letra.
    @Published private(set) var diagnostics = ""

    /// Adelanto/atraso manual de la letra, en segundos (positivo = la letra va antes).
    /// Tamaño del texto en CarPlay: 0 chico, 1 mediano, 2 grande.
    @Published var textSize: Int = UserDefaults.standard.object(forKey: "textSize") as? Int ?? 1 {
        didSet {
            UserDefaults.standard.set(textSize, forKey: "textSize")
            lastPushed = nil
            updateCurrentLine()
        }
    }

    @Published var showNext: Bool = UserDefaults.standard.object(forKey: "showNext") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(showNext, forKey: "showNext")
            lastPushed = nil
            updateCurrentLine()
        }
    }

    /// Usar los colores de la portada del disco como fondo.
    @Published var albumColors: Bool = UserDefaults.standard.object(forKey: "albumColors") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(albumColors, forKey: "albumColors")
            lastPushed = nil
            refreshPush()
        }
    }

    private var palette: ArtworkColors.Palette?

    @Published var offset: Double = UserDefaults.standard.double(forKey: "lyricsOffset") {
        didSet {
            UserDefaults.standard.set(offset, forKey: "lyricsOffset")
            lastPushed = nil
        }
    }

    private let keeper = BackgroundKeeper()
    private let location = LocationKeeper()
    private var pollTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    private var activity: Activity<LyricsAttributes>?
    private var lastPushed: LyricsAttributes.ContentState?
    private var lyricsTrackID: String?

    // Diagnóstico
    private var pauses = 0
    private var lastPause: (seconds: Int, at: Date)?
    private var updatesSent = 0
    private var lastUpdateAt: Date?

    // Envío ordenado de actualizaciones a la Actividad en vivo
    private var pendingState: LyricsAttributes.ContentState?
    private var isUpdating = false
    private var updateStartedAt = Date.distantPast
    private var updateGeneration = 0
    private var stuckUpdates = 0
    private var waitingToSend = false

    // Letras: búsqueda en paralelo y memoria de las ya encontradas
    private var lyricsTask: Task<Void, Never>?
    private var isLoadingLyrics = false
    private var lyricsCache: [String: LyricsResult?] = [:]
    private var prefetchedNextID: String?
    private var prefetchCheckedFor: String?
    private var prefetchLateDone = false

    private let pollInterval: Double = 3

    // MARK: Control

    func start() {
        guard !isRunning else { return }
        guard SpotifyAuth.shared.isLoggedIn else {
            status = "Primero conecta Spotify"
            return
        }
        isRunning = true
        status = "Conectando con Spotify…"
        pauses = 0
        lastPause = nil
        updatesSent = 0
        keeper.start()
        location.start()
        // iOS solo muestra la letra al día con la app en pantalla:
        // mientras esté iniciada, el teléfono no se bloquea solo.
        UIApplication.shared.isIdleTimerDisabled = true
        startActivity()
        pollTask = Task { [weak self] in await self?.pollLoop() }
        tickTask = Task { [weak self] in await self?.tickLoop() }
    }

    func stop() {
        pollTask?.cancel()
        tickTask?.cancel()
        pollTask = nil
        tickTask = nil
        lyricsTask?.cancel()
        lyricsTask = nil
        isLoadingLyrics = false
        lyricsTrackID = nil
        pendingState = nil
        isUpdating = false
        keeper.stop()
        location.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        isRunning = false
        status = "Detenido"
        activity = nil
        lastPushed = nil
        Task {
            for running in Activity<LyricsAttributes>.activities {
                await running.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    /// Posición estimada de la canción en segundos, ya con el ajuste manual.
    var position: Double {
        guard let np = nowPlaying else { return 0 }
        var seconds = Double(np.progressMs) / 1000
        if np.isPlaying {
            seconds += Date().timeIntervalSince(np.fetchedAt)
        }
        return min(seconds, Double(np.durationMs) / 1000) + offset
    }

    // MARK: Bucles

    private func pollLoop() async {
        while !Task.isCancelled {
            var wait = pollInterval
            do {
                let np = try await SpotifyClient.currentlyPlaying()
                handle(np)
                // Si la canción está por terminar, preguntar justo después del final
                // para que el cambio a la siguiente se note al tiro.
                if let np, np.isPlaying {
                    let remaining = Double(np.durationMs - np.progressMs) / 1000
                        - Date().timeIntervalSince(np.fetchedAt)
                    if remaining > 0, remaining < wait {
                        wait = remaining + 0.4
                    }
                }
            } catch SpotifyError.rateLimited(let seconds) {
                wait = Double(max(seconds, 5))
                status = "Spotify pidió una pausa (\(seconds) s)"
            } catch is CancellationError {
                return
            } catch {
                status = error.localizedDescription
            }
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        }
    }

    private func tickLoop() async {
        var lastTick = Date()
        var lastCheck = Date()
        while !Task.isCancelled {
            let now = Date()
            // Si entre dos vueltas pasaron más de 2 s, iOS tuvo la app pausada.
            let gap = now.timeIntervalSince(lastTick)
            if gap > 2 {
                pauses += 1
                lastPause = (Int(gap.rounded()), now)
                keeper.ensureRunning()
            }
            lastTick = now
            if now.timeIntervalSince(lastCheck) > 2 {
                keeper.ensureRunning()
                lastCheck = now
                refreshDiagnostics()
            }
            updateCurrentLine()
            if isUpdating, now.timeIntervalSince(updateStartedAt) > 2.5, let activity {
                // iOS no respondió la última actualización: no esperar más.
                stuckUpdates += 1
                isUpdating = false
                sendPending(to: activity)
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    private func refreshDiagnostics() {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        var parts: [String] = []
        if let lastPause {
            parts.append("Pausas de iOS: \(pauses) (última \(lastPause.seconds) s a las \(formatter.string(from: lastPause.at)))")
        } else {
            parts.append("Pausas de iOS: 0")
        }
        parts.append("Audio revivido: \(keeper.restarts)")
        parts.append(location.authorizationText)
        var updates = "Actualizaciones enviadas: \(updatesSent)"
        if let lastUpdateAt {
            updates += " (última hace \(Int(Date().timeIntervalSince(lastUpdateAt))) s)"
        }
        parts.append(updates)
        if stuckUpdates > 0 {
            parts.append("Envíos trabados recuperados: \(stuckUpdates)")
        }
        diagnostics = parts.joined(separator: "\n")
    }

    // MARK: Lógica

    private func handle(_ np: NowPlaying?) {
        guard let np else {
            nowPlaying = nil
            status = "Nada sonando en Spotify"
            push(current: "Esperando canción…", next: "")
            return
        }
        nowPlaying = np
        if np.id != lyricsTrackID {
            lyricsTrackID = np.id
            palette = nil
            if let artwork = np.artworkURL {
                Task { [weak self] in
                    let found = await ArtworkColors.palette(for: artwork)
                    guard let self, self.lyricsTrackID == np.id else { return }
                    self.palette = found
                    self.refreshPush()
                }
            }
            lyricsTask?.cancel()
            lyricsTask = Task { [weak self] in await self?.loadLyrics(for: np) }
        } else if lines.isEmpty, !isLoadingLyrics {
            push(current: emptyMessage, next: "") // refresca título / pausa
        }
        // Mirar la cola solo al empezar la canción y cuando faltan ~20 s,
        // para no gastar el límite de consultas de Spotify.
        let remaining = Double(np.durationMs - np.progressMs) / 1000
        if prefetchCheckedFor != np.id {
            prefetchCheckedFor = np.id
            prefetchLateDone = false
            prefetchNext()
        } else if remaining < 20, !prefetchLateDone {
            prefetchLateDone = true
            prefetchNext()
        }
    }

    /// Pide a Spotify cuál es la próxima canción y deja su letra lista de antemano.
    private func prefetchNext() {
        Task { [weak self] in
            guard let self,
                  let next = try? await SpotifyClient.nextInQueue(),
                  self.lyricsCache[next.id] == nil else { return }
            self.prefetchedNextID = next.id
            let result = await LRCLib.fetch(
                title: next.title, artist: next.artist, album: next.album,
                durationSec: Double(next.durationMs) / 1000)
            self.lyricsCache[next.id] = .some(result)
        }
    }

    private func loadLyrics(for np: NowPlaying) async {
        lines = []
        plainLyrics = nil
        currentIndex = nil

        let result: LyricsResult?
        if let cached = lyricsCache[np.id] {
            isLoadingLyrics = false
            result = cached // ya estaba lista: cambio instantáneo
        } else {
            isLoadingLyrics = true
            status = "Buscando letra…"
            push(current: "Buscando letra…", next: "")
            let fetched = await LRCLib.fetch(
                title: np.title, artist: np.artist, album: np.album,
                durationSec: Double(np.durationMs) / 1000)
            guard !Task.isCancelled, lyricsTrackID == np.id else { return } // ya cambió la canción
            isLoadingLyrics = false
            result = fetched
            lyricsCache[np.id] = .some(fetched)
        }

        guard lyricsTrackID == np.id else { return }
        if lyricsCache.count > 40 { lyricsCache.removeAll() }
        lines = result?.synced ?? []
        plainLyrics = result?.plain
        lastPushed = nil

        if lines.isEmpty {
            status = plainLyrics == nil ? "No encontré la letra" : "Solo hay letra sin sincronizar"
            push(current: emptyMessage, next: "")
        } else {
            status = "Letra sincronizada ✓"
            updateCurrentLine()
        }
    }

    /// Vuelve a enviar lo que corresponde mostrar (p. ej. al llegar los colores).
    private func refreshPush() {
        lastPushed = nil
        if lines.isEmpty {
            push(current: lastText.current, next: lastText.next)
        } else {
            updateCurrentLine()
        }
    }

    private var emptyMessage: String {
        plainLyrics == nil ? "Sin letra disponible" : "Letra sin sincronizar (ver en el iPhone)"
    }

    private func updateCurrentLine() {
        guard !lines.isEmpty else { return }
        let pos = position
        let index = lines.lastIndex(where: { $0.time <= pos })
        if index != currentIndex { currentIndex = index }

        let current = index.map { lines[$0].text } ?? "♪"
        let nextIndex = (index ?? -1) + 1
        let next = nextIndex < lines.count ? lines[nextIndex].text : ""
        push(current: current, next: next)
    }

    // MARK: Actividad en vivo

    private func startActivity() {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            status = "Activa «Actividades en vivo» para LetrasCar en Ajustes"
            return
        }
        if let existing = Activity<LyricsAttributes>.activities.first {
            activity = existing
            return
        }
        let initial = LyricsAttributes.ContentState(
            current: "Esperando canción…", next: "", title: "LetrasCar", artist: "", isPlaying: false)
        do {
            activity = try Activity.request(
                attributes: LyricsAttributes(appName: "LetrasCar"),
                content: ActivityContent(state: initial, staleDate: nil),
                pushType: nil)
            lastPushed = initial
        } catch {
            status = "No se pudo crear la Actividad en vivo: \(error.localizedDescription)"
        }
    }

    private var lastText = (current: "Esperando canción…", next: "")

    private func push(current: String, next: String) {
        lastText = (current, next)
        let np = nowPlaying
        let state = LyricsAttributes.ContentState(
            current: current,
            next: next,
            title: np?.title ?? "LetrasCar",
            artist: np?.artist ?? "",
            isPlaying: np?.isPlaying ?? false,
            textSize: textSize,
            showNext: showNext,
            colors: albumColors ? palette?.hexes : nil,
            darkText: albumColors ? palette?.darkText : nil)
        guard state != lastPushed else { return }
        lastPushed = state

        guard let activity else { return }
        if activity.activityState == .ended || activity.activityState == .dismissed {
            self.activity = nil
            status = "La Actividad en vivo se cerró: abre la app y pulsa Detener e Iniciar"
            return
        }
        pendingState = state
        sendPending(to: activity)
    }

    /// Envía las actualizaciones de a una, siempre la más reciente,
    /// para que no lleguen desordenadas ni se acumulen.
    private func sendPending(to activity: Activity<LyricsAttributes>) {
        guard !isUpdating, pendingState != nil else { return }
        // En segundo plano, iOS frena las actualizaciones muy seguidas:
        // se deja al menos 2 s entre una y otra (siempre se envía la más reciente).
        if UIApplication.shared.applicationState != .active, let last = lastUpdateAt {
            let wait = 2.0 - Date().timeIntervalSince(last)
            if wait > 0 {
                guard !waitingToSend else { return }
                waitingToSend = true
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                    guard let self else { return }
                    self.waitingToSend = false
                    if let current = self.activity { self.sendPending(to: current) }
                }
                return
            }
        }
        guard let state = pendingState else { return }
        pendingState = nil
        isUpdating = true
        updateStartedAt = Date()
        updateGeneration += 1
        let generation = updateGeneration
        Task {
            await activity.update(ActivityContent(state: state, staleDate: nil, relevanceScore: 100))
            self.updatesSent += 1
            self.lastUpdateAt = Date()
            // Si el vigilante ya dio esta por trabada, no tocar el estado nuevo.
            guard generation == self.updateGeneration else { return }
            self.isUpdating = false
            self.sendPending(to: activity)
        }
    }
}
