package nl.kasperwolsink.peers.application.domain

// Unicode White_Space, matching Swift Unicode.Scalar.Properties.isWhitespace.
fun String.trimInput() = trim {
    it in '\u0009'..'\u000D' || it == ' ' || it == '\u0085' || it == '\u00A0' ||
        it == '\u1680' || it in '\u2000'..'\u200A' || it == '\u2028' || it == '\u2029' ||
        it == '\u202F' || it == '\u205F' || it == '\u3000'
}

enum class TextLimit(val maximum: Int, private val required: Boolean = false) {
    USERNAME(30, true), NAME(50, true), BIO(150), DESCRIPTION(1000), COMMENT(500, true);

    fun count(input: String) = input.trimInput().let { it.codePointCount(0, it.length) }

    fun accepts(input: String) = acceptsSigned(input.trimInput())

    // Count signed fields exactly as supplied, including any padding.
    fun acceptsSigned(value: String): Boolean {
        if (value.length > maximum * 2 || value.codePointCount(0, value.length) > maximum) return false
        if (required && value.trimInput().isEmpty()) return false
        // Reject unpaired UTF-16 surrogates before encoding or signing.
        var index = 0
        while (index < value.length) {
            val scalar = value.codePointAt(index)
            if (scalar in 0xD800..0xDFFF) return false
            index += Character.charCount(scalar)
        }
        return true
    }
}
