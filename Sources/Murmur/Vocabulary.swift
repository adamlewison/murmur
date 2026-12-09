// vocabulary.txt: the words Whisper should spell your way, one per line.

import Foundation

private let defaultVocabulary = """
# Words Murmur should spell your way, one per line. Lines starting with # are ignored.
Murmur
GitHub

"""

/// Creates vocabulary.txt with a few starter words if it doesn't exist yet.
func createVocabularyIfMissing() {
    guard !FileManager.default.fileExists(atPath: Paths.vocabulary.path) else { return }
    try? defaultVocabulary.write(to: Paths.vocabulary, atomically: true, encoding: .utf8)
}

/// vocabulary.txt's words, e.g. ["Murmur", "Kubernetes"]; comments and blank lines dropped.
func readVocabulary() -> [String] {
    ((try? String(contentsOf: Paths.vocabulary, encoding: .utf8)) ?? "")
        .split(separator: "\n")
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty && !$0.hasPrefix("#") }
}

/// Adds `word` (e.g. "Priya") on its own line, unless it's already there in any capitalisation.
/// Returns false when it was already there or blank.
@discardableResult
func addToVocabulary(_ word: String) -> Bool {
    let word = word.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !word.isEmpty, !readVocabulary().contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame })
    else { return false }
    var text = (try? String(contentsOf: Paths.vocabulary, encoding: .utf8)) ?? ""
    if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
    try? (text + word + "\n").write(to: Paths.vocabulary, atomically: true, encoding: .utf8)
    return true
}

/// Removes every line that is exactly `word` (any capitalisation), keeping comments and the rest.
func removeFromVocabulary(_ word: String) {
    let text = (try? String(contentsOf: Paths.vocabulary, encoding: .utf8)) ?? ""
    let kept = text.components(separatedBy: "\n").filter {
        $0.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(word) != .orderedSame
    }
    try? kept.joined(separator: "\n").write(to: Paths.vocabulary, atomically: true, encoding: .utf8)
}
