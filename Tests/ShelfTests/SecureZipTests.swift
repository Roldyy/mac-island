import AppKit
import Foundation
import Testing
import ZipArchive
@testable import PortKit

/// Replays a fixed sequence, then repeats its last value.
private struct ScriptedRandom: RandomSource {
    var values: [UInt32]
    private(set) var drawn = 0
    init(_ values: [UInt32]) { self.values = values }
    mutating func nextUInt32() -> UInt32 {
        let v = values[min(drawn, values.count - 1)]
        drawn += 1
        return v
    }
}

@Suite("Passphrase generator")
struct PassphraseGeneratorTests {
    private let list = (0..<4096).map { "mot\($0)x" }

    @Test func formatIsSixListedWordsThenOneDigit() {
        let generator = PassphraseGenerator(words: list, wordCount: 6)
        let parts = generator.generate().split(separator: "-").map(String.init)
        #expect(parts.count == 7)
        #expect(parts.dropLast().allSatisfy { list.contains($0) })
        #expect(parts.last?.count == 1 && parts.last?.first?.isNumber == true)
    }

    @Test func thousandPassphrasesAreAllDistinct() {
        let generator = PassphraseGenerator(words: list, wordCount: 6)
        let drawn = Set((0..<1000).map { _ in generator.generate() })
        #expect(drawn.count == 1000)
    }

    @Test func biasedTailIsRedrawn() {
        // 2^32 % 3 == 1: UInt32.max sits in the biased tail and must be rejected, then 1 gives index 1.
        var random = ScriptedRandom([UInt32.max, 1])
        let index = PassphraseGenerator.uniform(below: 3, using: &random)
        #expect(index == 1)
        #expect(random.drawn == 2)
    }

    @Test func indexStaysInsideTheBound() {
        var random = SystemRandomSource()
        for _ in 0..<5000 {
            let i = PassphraseGenerator.uniform(below: 4096, using: &random)
            #expect((0..<4096).contains(i))
        }
    }

    @Test func defaultsPinTheEntropy() {
        // The WinZip AES key derivation is only PBKDF2-HMAC-SHA1 x1000: the passphrase carries the whole load.
        // 4 words would be about 51 bits, 6 words about 75. Do not lower either number without a new security review.
        #expect(PassphraseGenerator().wordCount >= 6)
        #expect(FrenchWordList.words.count == 4096)
    }

    @Test func listHasNoInsultOrSensitiveWord() {
        let banned: Set<String> = [
            "tapette", "abruti", "orgasme", "charnier", "ivrogne", "poignard", "pistolet", "fusil", "grenade", "gibet",
            "potence", "enfer", "diable", "islam", "rabbin", "imam", "bible", "crapule", "fumier", "charogne", "porc",
            "vermine", "dinde", "fiente", "nazisme", "racisme", "haine", "baiser", "assassin", "violence", "sang",
        ]
        #expect(Set(FrenchWordList.words).isDisjoint(with: banned))
    }

    @Test func realListIsLargeAsciiAndUnique() {
        let words = FrenchWordList.words
        #expect(words.count >= 4096)
        #expect(Set(words).count == words.count)
        #expect(words.allSatisfy { $0.range(of: "^[a-z]{4,8}$", options: .regularExpression) != nil })
    }
}

@MainActor
@Suite("Secure ZIP clipboard")
struct SecureZipClipboardTests {
    private func freshPasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("be.roldy.macisland.test.\(UUID().uuidString)"))
    }

    @Test func passphraseIsFlaggedConcealedAndTransient() {
        let pb = freshPasteboard()
        SecureZipClipboard.copy("a-b-c-1", to: pb, lifetime: 60)
        #expect(pb.string(forType: .string) == "a-b-c-1")
        let types = pb.types ?? []
        #expect(types.contains(SecureZipClipboard.concealedType))
        #expect(types.contains(SecureZipClipboard.transientType))
        pb.releaseGlobally()
    }

    @Test func clipboardIsWipedAfterTheLifetimeWhenUntouched() async throws {
        let pb = freshPasteboard()
        SecureZipClipboard.copy("a-b-c-1", to: pb, lifetime: 0.15)
        try await Task.sleep(for: .milliseconds(500))
        #expect(pb.string(forType: .string) == nil)
        pb.releaseGlobally()
    }

    @Test func somethingElseCopiedMeanwhileIsNeverWiped() async throws {
        let pb = freshPasteboard()
        SecureZipClipboard.copy("a-b-c-1", to: pb, lifetime: 0.15)
        pb.clearContents()
        pb.setString("autre chose", forType: .string)
        try await Task.sleep(for: .milliseconds(500))
        #expect(pb.string(forType: .string) == "autre chose")
        pb.releaseGlobally()
    }
}

@Suite("Secure ZIP size")
struct SecureZipSizeTests {
    @Test func sumsFilesAndFolderContents() {
        let dir = makeTempDir("SecureZipSize")
        let a = makeFile("a.txt", in: dir, bytes: 100)
        let folder = dir.appendingPathComponent("sub", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        makeFile("b.txt", in: folder, bytes: 250)
        makeFile("c.txt", in: folder, bytes: 50)
        #expect(SecureZipSize.totalBytes(of: [a, folder]) == 400)
    }
}

@Suite("Secure ZIP")
struct SecureZipServiceTests {
    private func sampleInputs(_ dir: URL) -> [URL] {
        let a = makeFile("contrat.txt", in: dir, bytes: 600)
        let folder = dir.appendingPathComponent("dossier", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        makeFile("annexe.txt", in: folder, bytes: 300)
        try? FileManager.default.createDirectory(at: folder.appendingPathComponent("vide", isDirectory: true),
                                                 withIntermediateDirectories: true)
        let deep = folder.appendingPathComponent("sous", isDirectory: true)
        try? FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        makeFile("profond.txt", in: deep, bytes: 80)
        return [a, folder]
    }

    @Test func roundTripOpensWithRightPassphraseOnly() throws {
        let work = makeTempDir("SecureZipIn")
        let out = makeTempDir("SecureZipOut")
        let passphrase = "tulipe-carton-mardi-bleu-ferme-orage-7"
        let zip = try SecureZipService.makeArchive(inputs: sampleInputs(work), destination: out, passphrase: passphrase).url
        #expect(zip.pathExtension == "zip")

        let good = makeTempDir("SecureZipGood")
        #expect(SSZipArchive.unzipFile(atPath: zip.path, toDestination: good.path, preserveAttributes: true, overwrite: true, password: passphrase, error: nil, delegate: nil))
        #expect(FileManager.default.fileExists(atPath: good.appendingPathComponent("contrat.txt").path))
        #expect(FileManager.default.fileExists(atPath: good.appendingPathComponent("dossier/annexe.txt").path))
        #expect(FileManager.default.fileExists(atPath: good.appendingPathComponent("dossier/sous/profond.txt").path))
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: good.appendingPathComponent("dossier/vide").path, isDirectory: &isDir) && isDir.boolValue)

        let bad = makeTempDir("SecureZipBad")
        #expect(!SSZipArchive.unzipFile(atPath: zip.path, toDestination: bad.path, preserveAttributes: true, overwrite: true, password: "mauvaise-phrase", error: nil, delegate: nil))
        #expect(!FileManager.default.fileExists(atPath: bad.appendingPathComponent("contrat.txt").path))
    }

    @Test func entriesUseWinZipAesMethod99() throws {
        let work = makeTempDir("SecureZipIn")
        let out = makeTempDir("SecureZipOut")
        let zip = try SecureZipService.makeArchive(inputs: sampleInputs(work), destination: out, passphrase: "x-y-z-1").url
        let data = try Data(contentsOf: zip)
        // Local file header "PK\x03\x04": flags at offset 6, compression method at 8, name length at 26, name at 30.
        let signature = Data([0x50, 0x4B, 0x03, 0x04])
        var fileMethods: [UInt16] = []
        var folderEncrypted: [Bool] = []
        var cursor = data.startIndex
        while let hit = data.range(of: signature, in: cursor..<data.endIndex) {
            let o = hit.lowerBound
            if o + 30 <= data.endIndex {
                let flags = UInt16(data[o + 6]) | UInt16(data[o + 7]) << 8
                let method = UInt16(data[o + 8]) | UInt16(data[o + 9]) << 8
                let nameLength = Int(data[o + 26]) | Int(data[o + 27]) << 8
                let nameEnd = min(o + 30 + nameLength, data.endIndex)
                let name = String(decoding: data[(o + 30)..<nameEnd], as: UTF8.self)
                if name.hasSuffix("/") { folderEncrypted.append(flags & 1 == 1) } else { fileMethods.append(method) }
            }
            cursor = hit.upperBound
        }
        #expect(!fileMethods.isEmpty)
        #expect(fileMethods.allSatisfy { $0 == 99 })
        // The empty "vide" folder is stored as an entry of its own: no data to protect, and it must not be ZipCrypto-flagged.
        #expect(!folderEncrypted.isEmpty)
        #expect(folderEncrypted.allSatisfy { !$0 })

        // WinZip AES extra field: id 0x9901, size 7, version(2), vendor "AE"(2), strength(1): 1 = AES-128, 2 = AES-192, 3 = AES-256.
        let extraHeader = Data([0x01, 0x99, 0x07, 0x00])
        var strengths: [UInt8] = []
        cursor = data.startIndex
        while let hit = data.range(of: extraHeader, in: cursor..<data.endIndex) {
            let o = hit.lowerBound
            if o + 9 <= data.endIndex, data[o + 6] == 0x41, data[o + 7] == 0x45 { strengths.append(data[o + 8]) }
            cursor = hit.upperBound
        }
        #expect(!strengths.isEmpty)
        #expect(strengths.allSatisfy { $0 == 3 }, "entries must be AES-256, got strengths \(strengths)")
    }

    @Test func secondArchiveNeverOverwritesTheFirst() throws {
        let work = makeTempDir("SecureZipIn")
        let out = makeTempDir("SecureZipOut")
        let inputs = sampleInputs(work)
        let first = try SecureZipService.makeArchive(inputs: inputs, destination: out, passphrase: "a-b-c-1").url
        let second = try SecureZipService.makeArchive(inputs: inputs, destination: out, passphrase: "a-b-c-2").url
        #expect(first != second)
        #expect(FileManager.default.fileExists(atPath: first.path))
    }

    @Test func emptyInputThrowsAndLeavesNothing() throws {
        let out = makeTempDir("SecureZipOut")
        #expect(throws: SecureZipError.nothingToArchive) {
            try SecureZipService.makeArchive(inputs: [], destination: out, passphrase: "a-b-c-1")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
    }

    @Test func missingInputThrowsWithoutPartialZip() throws {
        let out = makeTempDir("SecureZipOut")
        let ghost = makeTempDir("SecureZipIn").appendingPathComponent("absent.txt")
        #expect(throws: SecureZipError.inputMissing(ghost)) {
            try SecureZipService.makeArchive(inputs: [ghost], destination: out, passphrase: "a-b-c-1")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
    }
}

@Suite("Secure ZIP safety")
struct SecureZipSafetyTests {
    private func extract(_ zip: URL, passphrase: String) -> URL {
        let dir = makeTempDir("SecureZipExtract")
        _ = SSZipArchive.unzipFile(atPath: zip.path, toDestination: dir.path, preserveAttributes: true, overwrite: true,
                                   password: passphrase, error: nil, delegate: nil)
        return dir
    }

    private func regularFiles(in dir: URL) -> Set<String> {
        let walker = FileManager.default.enumerator(atPath: dir.path)
        var found = Set<String>()
        while let relative = walker?.nextObject() as? String {
            if (walker?.fileAttributes?[.type] as? FileAttributeType) == .typeRegular { found.insert(relative) }
        }
        return found
    }

    @Test func symlinksInsideAFolderAreNeverFollowedNorArchived() throws {
        let secretDir = makeTempDir("SecureZipSecret")
        let secret = makeFile("secret.txt", in: secretDir, bytes: 64)
        let folder = makeTempDir("SecureZipIn").appendingPathComponent("projet", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        makeFile("ok.txt", in: folder, bytes: 10)
        let fm = FileManager.default
        try fm.createSymbolicLink(at: folder.appendingPathComponent("lien-fichier"), withDestinationURL: secret)
        try fm.createSymbolicLink(at: folder.appendingPathComponent("lien-dossier"), withDestinationURL: secretDir)
        try fm.createSymbolicLink(atPath: folder.appendingPathComponent("lien-casse").path, withDestinationPath: "/nonexistent/xyz")

        let result = try SecureZipService.makeArchive(inputs: [folder], destination: makeTempDir("SecureZipOut"), passphrase: "a-b-1")
        #expect(result.skippedItems == 3)
        #expect(regularFiles(in: extract(result.url, passphrase: "a-b-1")) == ["projet/ok.txt"])
    }

    @Test func aSymlinkPutOnTheShelfIsFollowedAndKeepsItsName() throws {
        let target = makeFile("vrai.txt", in: makeTempDir("SecureZipTarget"), bytes: 20)
        let link = makeTempDir("SecureZipIn").appendingPathComponent("raccourci.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let result = try SecureZipService.makeArchive(inputs: [link], destination: makeTempDir("SecureZipOut"), passphrase: "a-b-1")
        #expect(result.skippedItems == 0)
        #expect(regularFiles(in: extract(result.url, passphrase: "a-b-1")) == ["raccourci.txt"])
    }

    @Test func aDanglingLinkOnTheShelfIsReportedMissing() throws {
        let link = makeTempDir("SecureZipIn").appendingPathComponent("casse.txt")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/nonexistent/xyz")
        #expect(throws: SecureZipError.inputMissing(link)) {
            try SecureZipService.makeArchive(inputs: [link], destination: makeTempDir("SecureZipOut"), passphrase: "a-b-1")
        }
    }

    @Test func sameNameFromDifferentFoldersAllSurvive() throws {
        let a = makeFile("note.txt", in: makeTempDir("SecureZipA"), bytes: 5)
        let b = makeFile("note.txt", in: makeTempDir("SecureZipB"), bytes: 7)
        let c = makeFile("NOTE.txt", in: makeTempDir("SecureZipC"), bytes: 9)
        let result = try SecureZipService.makeArchive(inputs: [a, b, c], destination: makeTempDir("SecureZipOut"), passphrase: "a-b-1")
        let dir = extract(result.url, passphrase: "a-b-1")
        #expect(regularFiles(in: dir) == ["note.txt", "note 2.txt", "NOTE 3.txt"])
        let sizes = ["note.txt", "note 2.txt", "NOTE 3.txt"].map {
            (try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent($0).path))?[.size] as? Int
        }
        #expect(sizes == [5, 7, 9])
    }

    @Test func anUnreadableFileFailsTheWholeArchiveAndLeavesNothingBehind() throws {
        let folder = makeTempDir("SecureZipIn").appendingPathComponent("projet", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        makeFile("ok.txt", in: folder, bytes: 10)
        let locked = makeFile("verrouille.txt", in: folder, bytes: 10)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: locked.path) }

        let out = makeTempDir("SecureZipOut")
        let work = makeTempDir("SecureZipWork")  // injected: this exact folder must end up empty, whatever runs in parallel
        #expect(throws: SecureZipError.writeFailed) {
            try SecureZipService.makeArchive(inputs: [folder], destination: out, passphrase: "a-b-1", workDirectory: work)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: work.path).isEmpty)
    }

    @Test func anUnreadableSubfolderFailsTheArchiveInsteadOfBeingLeftOutSilently() throws {
        let folder = makeTempDir("SecureZipIn").appendingPathComponent("projet", isDirectory: true)
        let sub = folder.appendingPathComponent("prive", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        makeFile("ok.txt", in: folder, bytes: 10)
        makeFile("cache.txt", in: sub, bytes: 10)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: sub.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sub.path) }

        let out = makeTempDir("SecureZipOut")
        let work = makeTempDir("SecureZipWork")
        #expect(throws: SecureZipError.writeFailed) {
            try SecureZipService.makeArchive(inputs: [folder], destination: out, passphrase: "a-b-1", workDirectory: work)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: work.path).isEmpty)
    }
}
