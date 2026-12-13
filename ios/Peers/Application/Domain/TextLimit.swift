extension String {
    var trimmedInput: String {
        let scalars = unicodeScalars
        guard let first = scalars.firstIndex(where: { !$0.properties.isWhitespace }),
              let last = scalars.lastIndex(where: { !$0.properties.isWhitespace }) else { return "" }
        return String(scalars[first...last])
    }
}

enum TextLimit: Int {
    case username = 30, name = 50, bio = 150, description = 1000, comment = 500

    func accepts(_ input: String) -> Bool {
        acceptsSigned(input.trimmedInput)
    }

    // Count signed fields exactly as supplied, including any padding.
    func acceptsSigned(_ value: String) -> Bool {
        guard value.unicodeScalars.count <= rawValue else { return false }
        switch self {
        case .username, .name, .comment: return !value.trimmedInput.isEmpty
        case .bio, .description: return true
        }
    }
}
