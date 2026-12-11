module RailsObserve
  module Toolkit
    # Cleans free text from telemetry (exception messages, commit subjects) before it goes into a finding, and
    # so before it can reach a model. It is a safety net of patterns, not a guarantee: it catches the common
    # shapes of credentials and personal data, and says nothing about the rest. It runs inside the analyzers; the
    # configurable redaction policy (ADR 0017) is applied on top of it at every output.
    module Scrub
      MAX_LENGTH = 300

      URL_CREDENTIALS = %r{(\w+://)[^/\s:@]+:[^/\s@]+@}
      BEARER = %r{\bBearer\s+[\w\-.~+/]+=*}i
      SECRET_PAIR = /\b(password|passwd|secret|token|api[_-]?key|access[_-]?key|authorization)(["']?\s*[=:]\s*["']?)[^\s"',;&)]+/i
      EMAIL = /[\w.+-]+@[\w-]+(?:\.[\w-]+)+/
      CARD_NUMBER = /\b(?:\d[ -]?){13,19}\b/
      SQL_KEYWORD = /\b(?:SELECT|INSERT|UPDATE|DELETE)\b/
      STRING_LITERAL = /'(?:[^']|'')*'/

      def self.text(value, max_length: MAX_LENGTH)
        cleaned = value.to_s.dup.force_encoding(Encoding::UTF_8).scrub
        cleaned = cleaned.gsub(URL_CREDENTIALS, '\1[redacted]@')
          .gsub(BEARER, "Bearer [redacted]")
          .gsub(SECRET_PAIR, '\1\2[redacted]')
          .gsub(EMAIL, "[email]")
          .gsub(CARD_NUMBER, "[number]")
        cleaned = cleaned.gsub(STRING_LITERAL, "?") if cleaned.match?(SQL_KEYWORD) # SQL in a message carries its values
        cleaned.length > max_length ? "#{cleaned[0, max_length]}..." : cleaned
      end
    end
  end
end
