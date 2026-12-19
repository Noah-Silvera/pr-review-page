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

    def added_lines(patch)
      lines = Set.new
      line = nil
      patch.to_s.each_line(chomp: true) do |row|
        if (hunk = row.match(/\A@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@/))
          line = hunk[1].to_i
        elsif line && !row.start_with?('-', '\\')
          lines << line if row.start_with?('+')
          line += 1
        end
      end
      lines
    end

    def removed_lines(patch)
      lines = {}
      line = nil
      patch.to_s.each_line(chomp: true) do |row|
        if (hunk = row.match(/\A@@ -(\d+)(?:,\d+)? \+\d+(?:,\d+)? @@/))
          line = hunk[1].to_i
        elsif line && !row.start_with?('\\')
          lines[line] = row[1..] if row.start_with?('-')
          line += 1 unless row.start_with?('+')
        end
      end
      lines
    end

    def left_line(patch, right_line)
      left = right = nil
      delta = 0
      patch.to_s.each_line(chomp: true) do |row|
        if (hunk = row.match(/\A@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/))
          old_start = hunk[2] == '0' ? hunk[1].to_i + 1 : hunk[1].to_i
          new_start = hunk[4] == '0' ? hunk[3].to_i + 1 : hunk[3].to_i
          return right_line + old_start - new_start if left.nil? && right_line < new_start
          return right_line + (left - right) if left && right_line < new_start

          left = old_start
          right = new_start
        elsif left
          if row.start_with?('-')
            left += 1
          elsif row.start_with?('+')
            return nil if right == right_line

            right += 1
          elsif !row.start_with?('\\')
            return left if right == right_line

            left += 1
            right += 1
          end
        end
      end
      left ? right_line + (left - right) : right_line
    end

    def relocate(text, line, line_text)
      return nil if text.nil? || line_text.nil?

      rows = text.lines(chomp: true)
      return line if rows[line - 1] == line_text

      hits = rows.each_index.select { rows[it] == line_text }
      hits.one? ? hits.first + 1 : nil
    end

    def follow(from_text, to_text, line, text)
      return nil if from_text.nil? || to_text.nil? || line.nil? || text.nil?

      mapped = map_line(from_text, to_text, line)
      return mapped if line_at(to_text, mapped) == text

      rows = to_text.lines(chomp: true)
      hits = rows.each_index.select { rows[it] == text }
      hits.one? ? hits.first + 1 : nil
    end

    def head_to_commit(head_text, commit_text, line)
      wanted = line_at(head_text, line)
      return nil if wanted.nil?

      follow(head_text, commit_text, line, wanted) || map_line(head_text, commit_text, line)
    end

    def commit_line(head_text, commit_text, line, patch)
      return line if commit_text == head_text

      from_head = head_to_commit(head_text, commit_text, line)
      as_commit = line_at(commit_text, line) && line
      return from_head || as_commit if from_head.nil? || as_commit.nil? || from_head == as_commit

      added = added_lines(patch)
      added.include?(as_commit) && !added.include?(from_head) ? as_commit : from_head
    end

    def commit_for(commits, path, line)
      touching = commits.select { |commit| commit['files'].any? { it['path'] == path } }
      cursor = line
      touching.reverse_each do |commit|
        patch = commit['files'].find { it['path'] == path }['patch']
        return commit['sha'] if patch.nil? || added_lines(patch).include?(cursor)

        cursor = left_line(patch, cursor)
      end
      touching.last&.fetch('sha')
    end

    MAP_LIMIT = 4_000_000

    def map_line(old_text, new_text, line)
      return nil if old_text.nil? || new_text.nil? || line.nil? || line < 1

      old_rows = old_text.lines(chomp: true)
      new_rows = new_text.lines(chomp: true)
      return nil if new_rows.empty?

      head = 0
      head += 1 while head < old_rows.size && head < new_rows.size && old_rows[head] == new_rows[head]
      tail = 0
      tail += 1 while tail < old_rows.size - head && tail < new_rows.size - head && old_rows[-1 - tail] == new_rows[-1 - tail]
      index = line - 1
      return [index + 1, new_rows.size].min if index < head
      return new_rows.size - (old_rows.size - index) + 1 if index >= old_rows.size - tail

      old_middle = old_rows[head...(old_rows.size - tail)]
      new_middle = new_rows[head...(new_rows.size - tail)]
      return nil if old_middle.size * new_middle.size > MAP_LIMIT

      pairs = common_rows(old_middle, new_middle)
      offset = index - head
      exact = pairs.find { it[0] == offset }
      return head + exact[1] + 1 if exact

      before = pairs.select { it[0] < offset }.last
      after = pairs.find { it[0] > offset }
      low = before ? before[1] + 1 : 0
      high = after ? after[1] - 1 : new_middle.size - 1
      guess = low + (offset - (before ? before[0] + 1 : 0))
      guess = guess.clamp(low, [high, low].max)
      matched = pairs.to_set { it[1] }
      window = ([low - MOVE_WINDOW, 0].max..[high + MOVE_WINDOW, new_middle.size - 1].min).reject { matched.include?(it) }
      [head + (similar_row(old_middle[offset], new_middle, window, guess) || guess) + 1, new_rows.size].min
    end

    SIMILAR_ENOUGH = 0.5
    MOVE_WINDOW = 5

    def similar_row(row, rows, candidates, near)
      wanted = bigrams(row)
      return nil if wanted.empty?

      scored = candidates.filter_map do |index|
        found = bigrams(rows[index])
        next if found.empty?

        [2.0 * (wanted & found).size / (wanted.size + found.size), -(index - near).abs, index]
      end
      best = scored.max
      best && best[0] >= SIMILAR_ENOUGH ? best[2] : nil
    end

    def bigrams(row)
      text = row.to_s.strip
      (0...[text.size - 1, 0].max).map { text[it, 2] }.to_set
    end

    def common_rows(old_rows, new_rows)
      lengths = Array.new(old_rows.size + 1) { Array.new(new_rows.size + 1, 0) }
      (old_rows.size - 1).downto(0) do |i|
        (new_rows.size - 1).downto(0) do |j|
          lengths[i][j] = old_rows[i] == new_rows[j] ? lengths[i + 1][j + 1] + 1 : [lengths[i + 1][j], lengths[i][j + 1]].max
        end
      end
      pairs = []
      i = j = 0
      while i < old_rows.size && j < new_rows.size
        if old_rows[i] == new_rows[j]
          pairs << [i, j]
          i += 1
          j += 1
        elsif lengths[i + 1][j] >= lengths[i][j + 1]
          i += 1
        else
          j += 1
        end
      end
      pairs
    end

    def line_at(text, line)
      return nil if text.nil? || line.nil? || line < 1

      text.lines(chomp: true)[line - 1]
    end
  end
end
