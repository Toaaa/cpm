import Foundation
import Security

/// NEU (Epidemic-Sound-Integration): Fehler, die beim Abrufen von
/// Track-Metadaten von der Epidemic-Sound-API auftreten können. Bewusst
/// ein eigener Fehlertyp statt generischer `Error`-Weiterreichung, damit
/// aufrufende Views (z.B. `SoundFileMetadataEditorView`) dem Nutzer eine
/// passende, verständliche Meldung anzeigen können statt einer rohen
/// System-Fehlerbeschreibung.
enum EpidemicSoundServiceError: LocalizedError {
    case missingAPIKey
    case invalidResponse
    case requestFailed(Int)
    case decodingFailed

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Kein Epidemic-Sound-API-Key hinterlegt."
        case .invalidResponse:
            return "Ungültige Antwort von Epidemic Sound."
        case .requestFailed(let statusCode):
            return "Epidemic-Sound-Anfrage fehlgeschlagen (Status \(statusCode))."
        case .decodingFailed:
            return "Antwort von Epidemic Sound konnte nicht gelesen werden."
        }
    }
}

// MARK: - Response-Modelle

/// Gemeinsames Modell für Genre- und Mood-Einträge in der Such-Antwort –
/// beide haben laut API dieselbe Grundform (`id`/`name`; Genres tragen
/// laut Dokumentation zusätzlich ein optionales `parent`-Feld, das uns
/// hier für die reine Metadaten-Übernahme nicht interessiert und deshalb
/// nicht abgebildet wird).
struct EpidemicTag: Codable, Hashable {
    let id: String
    let name: String
}

/// Bildet NUR den Teil eines Suchtreffers ab, den wir für die
/// Metadaten-Übernahme brauchen (siehe geplante
/// `SoundFileMetadataEditorView`-Integration) – bewusst nicht das
/// komplette Epidemic-Sound-Schema 1:1 (Cover-Art-URLs, Stream-Links
/// etc. fehlen absichtlich).
///
/// GEÄNDERT/BUGFIX-VORSORGE (gleiches Muster wie `SoundFile.init(from:)`
/// im restlichen Projekt): eigener `init(from:)` statt der
/// synthetisierten `Decodable`-Konformität, damit ein einzelnes fehlendes
/// oder von Epidemic Sound umbenanntes Feld nicht die komplette Suche
/// zum Absturz bringt – im Zweifel wird ein leerer/`nil`-Wert verwendet
/// statt eines Decodier-Fehlers.
struct EpidemicTrackResult: Identifiable, Codable, Hashable {
    let id: String
    let title: String
    let mainArtists: [String]
    let bpm: Int?
    let genres: [EpidemicTag]
    let moods: [EpidemicTag]

    /// Komfort für die Anzeige in einer Ergebnisliste, z.B.
    /// "Sunset Dreams – Artist One, Artist Two".
    var displaySubtitle: String {
        mainArtists.joined(separator: ", ")
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? "Unbekannter Titel"
        mainArtists = try container.decodeIfPresent([String].self, forKey: .mainArtists) ?? []
        bpm = try container.decodeIfPresent(Int.self, forKey: .bpm)
        genres = try container.decodeIfPresent([EpidemicTag].self, forKey: .genres) ?? []
        moods = try container.decodeIfPresent([EpidemicTag].self, forKey: .moods) ?? []
    }
}

/// Reiner Antwort-Wrapper der Such-Endpoint-Response (`{ "tracks": [...] }`)
/// – wird nur intern zum Decodieren gebraucht, Aufrufer bekommen direkt
/// `[EpidemicTrackResult]` zurück (siehe `searchTracks` unten).
private struct EpidemicSearchResponse: Codable {
    let tracks: [EpidemicTrackResult]
}

/// NEU (Epidemic-Sound-Integration): Ruft Track-Metadaten (Genre,
/// Stimmung, BPM) über die OFFIZIELLE Epidemic-Sound-Partner-API ab –
/// Grundlage für einen künftigen "Von Epidemic Sound übernehmen"-Button
/// in `SoundFileMetadataEditorView`/`MediaFileMetadataEditorView`.
/// Bewusst KEIN Scraping der Website: der offizielle Such-Endpoint
/// (`/v0/tracks/search`) liefert dieselben Daten strukturiert und
/// verstößt nicht gegen die Nutzungsbedingungen. Tonart ("Key") liefert
/// die API nach aktuellem Kenntnisstand NICHT mit – `SoundFile.key`
/// bleibt bei übernommenen Ergebnissen also vorerst leer und muss
/// weiterhin manuell gepflegt werden.
///
/// Singleton nach demselben Muster wie `FileSystemService.shared` – ein
/// zustandsloser Netzwerk-Client braucht keine mehrfachen Instanzen.
final class EpidemicSoundMetadataService {
    static let shared = EpidemicSoundMetadataService()

    private init() {}

    private let baseURL = URL(string: "https://partner-content-api.epidemicsound.com/v0")!
    private let session = URLSession.shared

    // MARK: - API-Key

    /// Der API-Key wird bewusst NICHT in der Bibliothek-JSON oder in
    /// UserDefaults gespeichert (dort läge er unverschlüsselt auf der
    /// Platte), sondern in der macOS-Keychain – der dafür vorgesehene
    /// Ort für Credentials dieser Art. Lesen/Schreiben läuft über die
    /// schlanken Helfer unten (`KeychainHelper`), damit diese Klasse
    /// nicht direkt mit der Security-Framework-C-API hantieren muss.
    ///
    /// WICHTIG: `keychainAccount` unten auf die eigene Bundle-ID
    /// anpassen, bevor das Ganze eingebaut wird.
    var apiKey: String? {
        get { KeychainHelper.read(account: Self.keychainAccount) }
        set {
            if let newValue, !newValue.isEmpty {
                KeychainHelper.save(account: Self.keychainAccount, value: newValue)
            } else {
                KeychainHelper.delete(account: Self.keychainAccount)
            }
        }
    }

    // ANPASSEN: "com.deinefirma.deineapp" durch die echte Bundle-ID ersetzen.
    private static let keychainAccount = "Laise-Moat.Cartaux-Projekt-Manager"

    // MARK: - Suche

    /// Sucht im Epidemic-Sound-Katalog nach `term` (i.d.R. der Titel der
    /// eigenen Datei bzw. des `SoundFile`s) und liefert die Treffer
    /// zurück. Der Aufrufer (Editor-View) entscheidet, welches Ergebnis
    /// tatsächlich zum eigenen Track passt – Titel-Matching ist unscharf
    /// (Library-Titel wie "Sunset Dreams" kommen mehrfach vor), daher
    /// bewusst KEIN automatisches "bestes" Ergebnis, sondern die
    /// komplette (begrenzte) Trefferliste zur Auswahl durch den Nutzer.
    ///
    /// `async throws` statt des im restlichen Projekt sonst üblichen
    /// "nil bei Fehler"-Musters (siehe `FileSystemService`) – hier
    /// bewusst mit Fehlerdetails, weil ein Netzwerk-/Auth-Fehler dem
    /// Nutzer sinnvoll angezeigt werden soll (siehe
    /// `EpidemicSoundServiceError.errorDescription`), statt nur "nichts
    /// gefunden" zu melden.
    func searchTracks(term: String, limit: Int = 10) async throws -> [EpidemicTrackResult] {
        guard let apiKey, !apiKey.isEmpty else {
            throw EpidemicSoundServiceError.missingAPIKey
        }
        guard !term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }

        var components = URLComponents(
            url: baseURL.appendingPathComponent("tracks/search"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "limit", value: String(min(max(1, limit), 60)))
        ]

        guard let url = components?.url else {
            throw EpidemicSoundServiceError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            print("⚠️ Netzwerkfehler bei der Epidemic-Sound-Suche: \(error)")
            throw error
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw EpidemicSoundServiceError.invalidResponse
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            throw EpidemicSoundServiceError.requestFailed(httpResponse.statusCode)
        }

        do {
            let decoded = try JSONDecoder().decode(EpidemicSearchResponse.self, from: data)
            return decoded.tracks
        } catch {
            print("⚠️ Fehler beim Decodieren der Epidemic-Sound-Antwort: \(error)")
            throw EpidemicSoundServiceError.decodingFailed
        }
    }
}

// MARK: - Keychain-Helfer

/// NEU: Minimaler Wrapper um die Keychain-Services-C-API – bewusst kein
/// externes Package für diesen einen Anwendungsfall (einen einzelnen
/// String sicher ablegen/lesen/löschen). Ausschließlich von
/// `EpidemicSoundMetadataService.apiKey` genutzt, daher `private` und
/// ohne eigene Datei.
private enum KeychainHelper {
    static func save(account: String, value: String) {
        guard let data = value.data(using: .utf8) else { return }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: account
        ]
        // Vorhandenen Eintrag zuerst löschen statt zu aktualisieren –
        // einfacher als SecItemUpdate und für einen einzelnen API-Key
        // völlig ausreichend.
        SecItemDelete(query as CFDictionary)

        var attributes = query
        attributes[kSecValueData as String] = data
        SecItemAdd(attributes as CFDictionary, nil)
    }

    static func read(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
