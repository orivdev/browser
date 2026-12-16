import Foundation

/// Strong passwords in the familiar three-group shape, such as `kodbyp-3exhuc-Fazhoq`:
/// 20 characters, typeable on a phone, with one uppercase letter and one digit so common site
/// rules accept them. About 70 bits of entropy.
public enum PasswordGenerator {
    static let consonants = Array("bcdfghjkmnpqrstvwxz")
    static let vowels = Array("aeiouy")
    static let digits = Array("23456789")

    public static func strongPassword() -> String {
        var generator = SystemRandomNumberGenerator()
        return strongPassword(using: &generator)
    }

    public static func strongPassword(using generator: inout some RandomNumberGenerator) -> String {
        // Syllables of consonant-vowel-consonant keep each group pronounceable.
        var characters: [Character] = (0..<18).map { index in
            let pool = index % 3 == 1 ? vowels : consonants
            return pool.randomElement(using: &generator)!
        }
        let digitIndex = Int.random(in: 0..<characters.count, using: &generator)
        characters[digitIndex] = digits.randomElement(using: &generator)!
        let letterIndices = characters.indices.filter { $0 != digitIndex }
        let upperIndex = letterIndices.randomElement(using: &generator)!
        characters[upperIndex] = Character(characters[upperIndex].uppercased())
        let groups = stride(from: 0, to: 18, by: 6).map { String(characters[$0..<$0 + 6]) }
        return groups.joined(separator: "-")
    }
}
