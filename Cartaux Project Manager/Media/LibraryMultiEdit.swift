//
//  LibraryMultiEdit.swift
//  Cartaux Project Manager
//
//  NEU (Mehrfachauswahl, 2026-09-30): Die Datensprache für das gemeinsame
//  Bearbeiten mehrerer Bibliothekseinträge.
//

import Foundation

/// Beschreibt, was mit EINEM Feld beim gemeinsamen Bearbeiten passieren soll.
///
/// ⚠️ WARUM NICHT EINFACH `String?` MIT `nil` ALS „UNVERÄNDERT": Ein Feld kann
/// auch bewusst GELEERT werden (Artist entfernen, Tonart löschen). Mit `nil`
/// als „unverändert" wäre genau das nicht ausdrückbar – man bräuchte einen
/// zweiten Kanal, um „leeren" von „nicht anfassen" zu unterscheiden. Deshalb
/// ist jeder Fall ausgeschrieben.
enum FieldEdit<Value> {

    /// Das Feld wurde nicht angefasst – jeder Eintrag behält seinen Wert.
    ///
    /// Das ist der Kern des Gemischt-Prinzips: Bei gemischten Werten bleibt
    /// stehen, was jeder Eintrag vorher hatte, und ein einzelner Eintrag
    /// ändert sich nie, ohne dass der Nutzer es wollte.
    case unchanged

    /// Auf genau diesen Wert setzen (bei optionalen Feldern: `nil` = leeren).
    case set(Value)

    /// Der gesetzte Wert, oder `nil` bei `.unchanged`.
    var appliedValue: Value? {
        if case .set(let value) = self { return value }
        return nil
    }

    /// Wurde das Feld angefasst?
    var isSet: Bool {
        if case .set = self { return true }
        return false
    }
}

extension FieldEdit: Equatable where Value: Equatable {}

/// Eine Änderung an mehreren Sounddateien (Musik oder Soundeffekte) zugleich.
///
/// Jedes Feld ist einzeln `.unchanged` oder `.set(...)` – siehe `FieldEdit`.
/// Die Standardwerte sind bewusst „nichts anfassen": Ein Aufrufer, der nur
/// das Copyright umschalten will, beschreibt auch nur das Copyright.
struct SoundFileChange {

    var title: FieldEdit<String> = .unchanged
    /// `nil` = Artist entfernen.
    var artist: FieldEdit<String?> = .unchanged
    var genres: FieldEdit<[String]> = .unchanged
    var moods: FieldEdit<[String]> = .unchanged
    /// `nil` = Tonart entfernen.
    var key: FieldEdit<String?> = .unchanged
    /// `nil` = BPM entfernen.
    var bpm: FieldEdit<Int?> = .unchanged
    var isCopyrighted: FieldEdit<Bool> = .unchanged

    /// Wurde überhaupt ein Feld angefasst? Damit kann sich der Aufrufer einen
    /// unnötigen Durchlauf sparen.
    var isEmpty: Bool {
        !title.isSet && !artist.isSet && !genres.isSet && !moods.isSet
            && !key.isSet && !bpm.isSet && !isCopyrighted.isSet
    }
}

/// Eine Änderung an mehreren Mediendateien zugleich.
///
/// Gleiches Prinzip wie `SoundFileChange`: Was nicht angefasst wurde, bleibt
/// bei jedem Eintrag stehen.
///
/// GEÄNDERT (Medien-Überarbeitung, 2026-10-02): Statt `genres`/`moods`/`key`/
/// `bpm` gibt es jetzt nur noch `category`. Die vier alten Felder haben für
/// Medien-Dateien nie Sinn ergeben – ein Greenscreen-Clip hat kein Genre und
/// keinen BPM-Wert (siehe `MediaCategory`).
///
/// ⚠️ HINWEIS zum Titel: Er ändert hier nur die ANZEIGE. Bei mehreren Dateien
/// kann der Dateiname nicht für alle gleich lauten – das echte Umbenennen der
/// Dateien läuft über den Menüeintrag „N Dateien umbenennen …" (dort bekommt
/// jede Datei ihre Nummer, siehe `MultiRenamePlanner`).
struct MediaFileChange {

    var title: FieldEdit<String> = .unchanged
    /// Das Ablagefach im Medien-Tab.
    var category: FieldEdit<MediaCategory> = .unchanged

    var isEmpty: Bool {
        !title.isSet && !category.isSet
    }
}
