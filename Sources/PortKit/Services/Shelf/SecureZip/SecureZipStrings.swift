// SPDX-License-Identifier: GPL-3.0-or-later
// Mac Island original code (MIS). Not derived from Vorssaint.

import Foundation

/// The protected ZIP's wording. Mac Island ships its interface in French only (`L10n` never leaves French), so these
/// strings are not routed through the bilingual `Strings` catalog.
enum SecureZipStrings {
    static let menuTitle = "ZIP protégé"
    static let buttonHelp = "Créer un ZIP chiffré (AES-256) avec une phrase de passe générée"

    static let nothingTitle = "Rien à zipper"
    static let nothingMessage = "La sélection (ou la shelf) ne contient aucun fichier : seuls des textes ou des liens."

    static let confirmTitle = "Créer un ZIP protégé ?"
    static let confirmAction = "Créer le ZIP"
    static let cancel = "Annuler"

    static func confirmMessage(count: Int, size: String) -> String {
        let items = count == 1 ? "1 élément" : "\(count) éléments"
        return "\(items), \(size). Le contenu est chiffré en AES-256 avec une phrase de passe unique, générée pour cette "
            + "archive, et le ZIP est enregistré dans Téléchargements.\n\n"
            + "Attention : les noms des fichiers et des dossiers restent lisibles sans la phrase de passe."
    }

    static let doneTitle = "ZIP protégé créé"

    static func doneMessage(name: String, skipped: Int) -> String {
        var text = "\(name)\n\n"
            + "La phrase de passe est copiée dans le presse-papiers (effacée au bout de 60 secondes). "
            + "Envoyez-la par un autre canal que le ZIP (SMS, appel), sinon la protection ne sert à rien.\n\n"
            + "Pour l'ouvrir, le destinataire utilise 7-Zip, Keka ou The Unarchiver : l'ouverture par double-clic "
            + "(Finder, Explorateur Windows) n'est pas garantie avec le chiffrement AES."
        if skipped > 0 {
            let what = skipped == 1 ? "1 élément n'est pas inclus" : "\(skipped) éléments ne sont pas inclus"
            text += "\n\n\(what) : liens symboliques ou fichiers spéciaux trouvés dans un dossier, jamais suivis par prudence."
        }
        return text
    }

    static let close = "Fermer"
    static let copyAgain = "Copier à nouveau"
    static let reveal = "Afficher dans le Finder"

    static let failedTitle = "ZIP impossible"

    static func failedMessage(_ error: Error) -> String {
        switch error {
        case SecureZipError.nothingToArchive:
            return nothingMessage
        case SecureZipError.inputMissing(let url):
            return "Le fichier « \(url.lastPathComponent) » n'existe plus à son emplacement. Aucune archive n'a été créée."
        default:
            return "L'archive n'a pas pu être écrite (fichier illisible, accès refusé ou disque plein). "
                + "Aucune archive n'a été créée."
        }
    }
}
