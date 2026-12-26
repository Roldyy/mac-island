import Foundation

/// The vocabulary of the island's search: what a word is, which words mean the same thing, which ones only dress the
/// request. Everything is local and fixed, so the same query always gives the same answer.
enum IslandSearchWords {
    /// Lowercase words without accents or punctuation, plural endings dropped.
    static func tokens(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "fr_FR"))
            .split { !$0.isLetter && !$0.isNumber }
            .map { singular(String($0)) }
    }

    private static func singular(_ word: String) -> String {
        guard word.count > 3, word.hasSuffix("s") || word.hasSuffix("x"), !word.hasSuffix("ss") else { return word }
        return String(word.dropLast())
    }

    /// Words with no meaning of their own here: dropped from the query.
    static let stop = folded(["le", "la", "les", "l", "un", "une", "des", "de", "du", "d", "a", "au", "aux", "en", "et", "ou",
                              "mon", "ma", "mes", "ce", "cette", "pour", "sur", "dans", "par", "avec", "je", "j", "veux",
                              "voudrais", "comment", "qu", "que", "quel", "quelle", "est", "se", "s", "ne", "pas", "the", "of", "to",
                              "my", "how", "i", "on", "in", "for"])

    /// Words that may go unmatched: a verb of request, or "raccourci" and "réglage" asked about something else.
    static let soft = folded(["empêcher", "éviter", "activer", "désactiver", "allumer", "éteindre", "ouvrir", "lancer", "faire", "mettre", "changer",
                              "modifier", "régler", "configurer", "afficher", "voir", "mise", "trouver", "utiliser", "prendre",
                              "raccourci", "shortcut", "hotkey", "touche", "réglage", "paramètre", "préférence", "settings",
                              "option", "fonction", "open", "enable", "disable", "change", "set", "show", "mac", "app"])

    static let shortcutWords = folded(["raccourci", "shortcut", "hotkey", "touche"])

    /// Asking to switch something on or off: the switches come first.
    static let switchWords = folded(["activer", "désactiver", "couper", "allumer", "éteindre", "enable", "disable"])

    private static let groups: [[String]] = [
        ["capture", "screenshot", "snagit", "snip"],
        ["enregistrer", "enregistrement", "record", "recorder", "recording", "vidéo", "filmer"],
        ["éveillé", "éveil", "veille", "sommeil", "dormir", "sleep", "awake", "caféine", "caffeine", "amphetamine"],
        ["son", "audio", "volume", "sound", "speaker"],
        ["micro", "microphone", "mic", "mute", "muet"],
        ["presse", "clipboard", "copie"],
        ["coller", "paste"],
        ["écran", "display", "screen"],
        ["luminosité", "brightness", "éclairage"],
        ["fenêtre", "window"],
        ["raccourci", "shortcut", "hotkey"],
        ["réglage", "paramètre", "préférence", "settings", "option", "configuration"],
        ["clavier", "keyboard"],
        ["souris", "mouse", "pointeur", "curseur", "trackpad"],
        ["défilement", "scroll", "scrolling"],
        ["ventilateur", "ventilo", "fan"],
        ["verrouiller", "verrouillage", "lock"],
        ["nettoyer", "nettoyage", "clean", "cleaner", "cleaning", "ménage"],
        ["désinstaller", "désinstallation", "uninstall", "uninstaller"],
        ["jour", "update", "maj"],
        ["minuteur", "timer", "chrono", "pomodoro"],
        ["musique", "music", "lecture", "spotify", "chanson"],
        ["couleur", "color", "pipette"],
        ["réseau", "network", "wifi", "ip"],
        ["batterie", "battery", "autonomie"],
        ["ia", "ai", "claude", "agent"],
        ["étagère", "shelf"],
        ["brouillon", "note", "scratchpad", "mémo"],
        ["langue", "language"],
        ["apparence", "thème", "theme", "sombre", "dark", "clair"],
        ["encoche", "notch", "île", "island"],
        ["moniteur", "monitor", "cpu", "processeur", "mémoire", "ram", "température"],
        ["quitter", "fermer", "quit", "close"],
        ["démarrage", "connexion", "login", "startup", "session"],
        ["extrait", "snippet"],
        ["renommer", "rename"],
        ["ocr", "reconnaissance"],
        ["webcam", "caméra", "camera"],
    ]

    /// Word -> every word of the same meaning (itself left out).
    static let synonyms: [String: Set<String>] = {
        var result: [String: Set<String>] = [:]
        for group in groups {
            let words = folded(group)
            for word in words { result[word, default: []].formUnion(words.subtracting([word])) }
        }
        return result
    }()

    private static func folded(_ words: [String]) -> Set<String> { Set(words.flatMap(tokens)) }
}
