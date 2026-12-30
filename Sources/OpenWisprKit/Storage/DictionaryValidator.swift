import Foundation

/// Validation rules for Personal Dictionary entries (REQ-015 / VIEW-05):
/// single-line, `<= 60` characters, control characters rejected, `replacement` required.
public enum DictionaryValidationError: Error, Equatable, Sendable, LocalizedError {
    case emptyReplacement
    case tooLong(field: Field)
    case multiLine(field: Field)
    case controlCharacter(field: Field)

    public enum Field: String, Sendable {
        case misspelling
        case replacement
    }

    public var errorDescription: String? {
        switch self {
        case .emptyReplacement:
            return "Enter the exact term to replace it with."
        case .tooLong:
            return "Terms must be single-line and ≤ 60 characters."
        case .multiLine:
            return "Terms must be single-line and ≤ 60 characters."
        case .controlCharacter:
            return "Terms cannot contain control characters."
        }
    }
}

public enum DictionaryValidator {
    public static let maxLength = 60

    public struct ValidatedEntry: Equatable, Sendable {
        public let misspelling: String
        public let replacement: String

        public init(misspelling: String, replacement: String) {
            self.misspelling = misspelling
            self.replacement = replacement
        }
    }

    public static func validate(misspelling: String, replacement: String) throws -> ValidatedEntry {
        let miss = misspelling.trimmingCharacters(in: .whitespacesAndNewlines)
        let rep = replacement.trimmingCharacters(in: .whitespacesAndNewlines)

        try check(field: .misspelling, value: miss, allowEmpty: true)
        try check(field: .replacement, value: rep, allowEmpty: false)

        return ValidatedEntry(misspelling: miss, replacement: rep)
    }

    private static func check(field: DictionaryValidationError.Field, value: String, allowEmpty: Bool) throws {
        if value.isEmpty {
            if allowEmpty { return }
            throw DictionaryValidationError.emptyReplacement
        }
        if value.contains("\n") || value.contains("\r") {
            throw DictionaryValidationError.multiLine(field: field)
        }
        if value.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            throw DictionaryValidationError.controlCharacter(field: field)
        }
        // As SQLite counts, which checks the same limit.
        if value.unicodeScalars.count > maxLength {
            throw DictionaryValidationError.tooLong(field: field)
        }
    }
}
