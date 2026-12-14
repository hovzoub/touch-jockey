import Foundation

/// Fixes shouting in song titles and artist names from uploaders: "ELEANOR RIGBY (MARC STOUT
/// REMIX)" becomes "Eleanor Rigby (Marc Stout Remix)". Only text that is mostly capitals is
/// changed, so deliberate styling ("deadmau5", "iPhone", "CamelCase") stays, and so do known
/// abbreviations (DJ, MC, VIP, ACDC…) and Roman numerals.
public enum NameCase {
    /// Words kept in capitals.
    public static let keepUpper: Set<String> = [
        "DJ", "DJS", "MC", "VIP", "EDM", "UK", "US", "USA", "NYC", "LA", "ID", "TV", "OK", "BBC", "RNB", "R&B",
        "ACDC", "AC/DC", "ABBA", "MGMT", "LCD", "XX", "UFO", "EP", "LP", "BPM", "DNB", "D&B", "UKG", "MK", "KSHMR",
        "II", "III", "IV", "VI", "VII", "VIII", "IX", "XI", "XII",
    ]
    /// Words in lower case inside a title, unless they start it or a bracket.
    static let small: Set<String> = ["a", "an", "the", "and", "or", "of", "in", "on", "to", "for", "at", "by", "with",
                                     "vs", "vs.", "x", "feat", "feat.", "ft", "ft.", "de", "la", "le", "el"]

    /// The text in title case when at least 70% of its letters (and at least four) are capitals;
    /// otherwise as it is.
    public static func normalize(_ text: String) -> String {
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        let upper = letters.filter { CharacterSet.uppercaseLetters.contains($0) }
        guard letters.count >= 4, Double(upper.count) >= 0.7 * Double(letters.count) else { return text }
        return titleCase(text)
    }

    static func titleCase(_ text: String) -> String {
        var out = ""
        var word = ""
        var startOfPhrase = true
        func flush() {
            guard !word.isEmpty else { return }
            out += caseWord(word, first: startOfPhrase)
            startOfPhrase = false
            word = ""
        }
        for ch in text {
            if ch == " " {
                flush(); out.append(ch)
            } else if "([{-–—:/|".contains(ch) && word.isEmpty {
                out.append(ch)
                if ch != "/" { startOfPhrase = true }
            } else {
                word.append(ch)
            }
        }
        flush()
        return out
    }

    private static func caseWord(_ w: String, first: Bool) -> String {
        // Keep surrounding punctuation ("(REMIX)", "ROCK'N'ROLL", "\"DRIVE\"") where it is.
        let core = w.trimmingCharacters(in: .punctuationCharacters)
        if keepUpper.contains(core.uppercased()) || keepUpper.contains(w.uppercased()) { return w.uppercased() }
        let lower = w.lowercased()
        if !first, small.contains(lower) || small.contains(core.lowercased()) { return lower }
        // Capitalise the first letter, and each part after a hyphen or a dot between letters ("Jay-Z", "St.Germain").
        var result = ""
        var capNext = true
        for ch in lower {
            if capNext, ch.isLetter { result += ch.uppercased(); capNext = false }
            else {
                result.append(ch)
                if ch == "-" || ch == "." { capNext = true }
                else if ch.isLetter || ch.isNumber { capNext = false }
            }
        }
        return result
    }
}
