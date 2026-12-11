module RailsObserve
  module Toolkit
    module Analyzers
      # Reduces a SQL statement to its shape: literals become `?`, comments go, `IN (...)` lists collapse.
      # Two executions of one query with different values then have the same fingerprint, which is what lets
      # a query repeated in a loop be counted. It also keeps literal values out of findings.
      #
      # The in-app gem already masks statements at the source, but traces recorded before that, and traces
      # from other instrumentations, may still contain values, so the toolkit does not rely on it. The rules
      # match the gem's `Rails::Observe::SqlMask`; the two gems share no code on purpose.
      module SqlFingerprint
        COMMENTS = %r{/\*.*?\*/|--[^\n]*}m
        STRING_LITERAL = /'(?:[^']|'')*'/
        NUMBER_LITERAL = /(?<![\w"$.])-?\d+(?:\.\d+)?(?![\w"])/
        IN_LIST = /\bIN\s*\(\s*\?(?:\s*,\s*\?)*\s*\)/i

        def self.call(sql)
          sql.to_s
            .gsub(COMMENTS, " ")
            .gsub(STRING_LITERAL, "?")
            .gsub(NUMBER_LITERAL, "?")
            .gsub(IN_LIST, "IN (?)")
            .squeeze(" ")
            .strip
        end
      end
    end
  end
end
