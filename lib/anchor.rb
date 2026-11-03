require 'set'

module GenerateReviewArtifact
  module Anchor
    module_function

    def right_lines(patch)
      lines = Set.new
      line = nil
      patch.to_s.each_line(chomp: true) do |row|
        if (hunk = row.match(/\A@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@/))
          line = hunk[1].to_i
        elsif line && !row.start_with?('-', '\\')
          lines << line
          line += 1
        end
      end
      lines
    end

    def relocate(text, line, line_text)
      return nil if text.nil? || line_text.nil?

      rows = text.lines(chomp: true)
      return line if rows[line - 1] == line_text

      hits = rows.each_index.select { rows[it] == line_text }
      hits.one? ? hits.first + 1 : nil
    end

    def line_at(text, line)
      return nil if text.nil? || line.nil? || line < 1

      text.lines(chomp: true)[line - 1]
    end
  end
end
