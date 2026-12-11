module Rails
  module Observe
    # Makes a SQL statement safe to put in a trace: literal values become `?`, comments are dropped and
    # `IN (...)` lists collapse to one placeholder. Rails does not always send values separately from the text
    # (this app's statements arrive as `WHERE "order_id" = 590`), so without this every query's values, which
    # can be emails or tokens, would be copied into every trace.
    #
    # It also makes identical queries look identical, which is what lets repeated statements be counted.
    module SqlMask
      COMMENTS = %r{/\*.*?\*/|--[^\n]*}m
      STRING_LITERAL = /'(?:[^']|'')*'/
      # Digits not part of an identifier ("orders_2", "t1") or a quoted name.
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
