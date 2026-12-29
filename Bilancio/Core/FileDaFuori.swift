import Foundation

/// File scelti dall'utente o mandati da un'altra app (estratti, chiave della banca, scontrini digitali).
enum FileDaFuori {
    /// Mail e altre app lasciano una copia nella casella di Bilancio (`Documents/Inbox`, a volte `tmp/<app>-Inbox`): dopo averla letta, in
    /// chiaro non serve più. «Apri con Bilancio» apre
    /// invece il file dov'è, anche in una cartella dell'utente che si chiama "Inbox": quello è suo e non si tocca.
    /// Da chiamare solo dopo una lettura riuscita.
    static func eliminaCopia(_ url: URL, casella: URL = .documentsDirectory.appending(path: "Inbox"), temporanei: URL = FileManager.default.temporaryDirectory) {
        func vero(_ u: URL) -> URL { u.resolvingSymlinksInPath().standardizedFileURL }
        let file = vero(url), cartella = file.deletingLastPathComponent()
        guard file.path.hasPrefix(vero(casella).path + "/")
                || (cartella.lastPathComponent.hasSuffix("-Inbox") && cartella.deletingLastPathComponent().path == vero(temporanei).path) else { return }
        try? FileManager.default.removeItem(at: file)
    }

    #if DEBUG
    static func autoverifica() throws {
        let fm = FileManager.default, base = fm.temporaryDirectory.appending(path: "verifica-casella-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        let casella = base.appending(path: "Documents/Inbox"), utente = base.appending(path: "Dell'utente/Inbox")
        let tmp = base.appending(path: "tmp"), diSistema = tmp.appending(path: "it.app-Inbox"), suaSimile = base.appending(path: "Dell'utente/Banca-Inbox")
        for c in [casella, utente, diSistema, suaSimile] { try fm.createDirectory(at: c, withIntermediateDirectories: true) }
        func file(_ u: URL) throws -> URL { try Data("x".utf8).write(to: u); return u }
        let mia = try file(casella.appending(path: "estratto.pdf")), sua = try file(utente.appending(path: "estratto.pdf")), fuori = try file(base.appending(path: "Documents/altro.pdf"))
        let temporanea = try file(diSistema.appending(path: "estratto.pdf")), simile = try file(suaSimile.appending(path: "estratto.pdf"))
        // un collegamento nella casella che porta fuori, e un percorso che esce dalla casella
        let collegamento = casella.appending(path: "collegamento.pdf")
        try fm.createSymbolicLink(at: collegamento, withDestinationURL: sua)
        for u in [mia, sua, fuori, collegamento, casella.appending(path: "../altro.pdf"), casella, temporanea, simile] { eliminaCopia(u, casella: casella, temporanei: tmp) }
        precondition(!fm.fileExists(atPath: mia.path) && !fm.fileExists(atPath: temporanea.path), "la copia nella casella resta")
        precondition([sua, simile, fuori, casella].allSatisfy { fm.fileExists(atPath: $0.path) }, "eliminato un file dell'utente")
        print("FileDaFuori.autoverifica OK")
    }
    #endif
}
