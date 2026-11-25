require 'json'

module GenerateReviewArtifact
  class RunFile
    HEADINGS = { 'passed' => '🟢 Passed', 'failed' => '🔴 Failed', 'error' => '⚪ Error' }.freeze
    OUTCOMES = { 'passed' => 'pass', 'failed' => 'fail', 'error' => 'error' }.freeze
    NAMES = { 'subject' => 'affected commit', 'parent' => 'parent of affected commit', 'base' => 'base', 'head' => 'tip of PR',
              'unchanged' => 'affected commit, as it is', 'sensitive' => 'affected commit, code removed and mechanism broken' }.freeze
    REMOVAL_NAMES = NAMES.merge('subject' => 'affected commit, code removed', 'head' => 'tip of PR, code removed').freeze

    def self.name(label, removal: false) = (removal ? REMOVAL_NAMES : NAMES).fetch(label, label)
    KEPT_FRAME = %r{\A(?:\./|/app/)?((?:app|spec)/.*)\z}

    def self.site_record(record, repo_url: nil)
      return record unless record['runs'].is_a?(Hash) && record['subject']

      files = record['runs'].reject { |label, run| label == 'x' || run.nil? }.to_h { |label, _| [label, new(record, label, repo_url:).to_s] }
      record.merge('run_files' => files, 'spec_digest' => ReproStore.spec_digest(record))
    end

    def initialize(record, label, repo_url: nil)
      @record = record
      @label = label
      @run = record.fetch('runs').fetch(label)
      @spec_path = record.fetch('spec_paths').first
      @repo_url = repo_url
      @rspec = @run['json'] && File.exist?(@run['json']) ? JSON.parse(File.read(@run['json'])) : nil
    end

    def to_s
      parts = ["# #{HEADINGS.fetch(@run['status'], HEADINGS['error'])} · #{self.class.name(@label, removal: removal?)}", table]
      parts.concat(removal_sections)
      if @rspec
        parts.concat(failed_examples.each_with_index.map { |example, index| failure_section(example, index + 1) })
        parts << passed_section unless passed_examples.empty?
        parts << summary if display_command
      end
      "#{parts.join("\n\n")}\n"
    end

    private

    def removal? = @record['mode_kind'] == 'removal'

    def removal_sections
      return [] unless removal?

      case @label
      when 'subject' then patch_section('What was removed', @record.dig('removal', 'patch'))
      when 'unchanged' then as_it_is_section
      when 'sensitive' then sensitive_sections
      else []
      end
    end

    def patch_section(heading, patch)
      patch.to_s.strip.empty? ? [] : ["## #{heading}\n\n```diff\n#{patch.to_s.chomp}\n```"]
    end

    def as_it_is_section
      return [] unless display_command

      paths = Array(@record.dig('removal', 'paths')).join(' ')
      ["## Run it with the code in place\n\nOn the published branch the affected commit is two commits back. Put the removed code back and run the spec:\n\n" \
       "```console\n$ git checkout HEAD~2 -- #{paths}\n$ #{display_command}\n```"]
    end

    def sensitive_sections
      breaks = @record['breaks']
      return [] unless breaks

      intro = "## What was also removed\n\n#{breaks['title']}\n\nThis removal is not on the branch. Save the patch below, apply it on top of the branch's tip with `git apply` and run the spec."
      patch = breaks['patch'].to_s.strip.empty? ? '' : "\n\n```diff\n#{breaks['patch'].chomp}\n```"
      ["#{intro}#{patch}"]
    end

    def table
      rows = [['Ran at', commit_cell], ['Spec', "[`#{File.basename(@spec_path)}`](../#{@spec_path})"]]
      rows << ['Result', "#{@rspec['summary_line']} · #{duration} s"] if @rspec
      rows << ['Expected', expected_cell]
      rows << ['Reason', @run['reason'].to_s.gsub('|', '\|')] if @run['reason']
      (["| | |", '|---|---|'] + rows.map { |name, value| "| #{name} | #{value} |" }).join("\n")
    end

    def commit_cell
      short = "`#{@run['commit'].to_s[0, 10]}`"
      @repo_url ? "[#{short}](#{@repo_url}/commit/#{@run['commit']})" : short
    end

    def expected_cell
      expected = @record.fetch('expect', {})[@label]
      return 'not judged' if expected.nil?
      return 'any' if expected == 'any'

      "#{expected} · #{OUTCOMES[@run['status']] == expected ? 'matched' : 'did not match'}"
    end

    def failed_examples
      @rspec.fetch('examples', []).reject { it['status'] == 'passed' }
    end

    def passed_examples
      @rspec.fetch('examples', []).select { it['status'] == 'passed' }
    end

    def failure_section(example, number)
      exception = example.fetch('exception', {})
      frames = exception.fetch('backtrace', []).filter_map { it[KEPT_FRAME, 1] }
      lines = ["## #{number}) #{example['full_description']}"]
      lines << failing_line(frames)
      lines << "```diff\n#{message_lines(exception).map { "- #{it}" }.join("\n")}\n```"
      lines << "<details><summary>Backtrace</summary>\n\n```\n#{frames.join("\n")}\n```\n\n</details>" unless frames.empty?
      lines.compact.join("\n\n")
    end

    def failing_line(frames)
      line = frames.filter_map { it[/\A#{Regexp.escape(@spec_path)}:(\d+)/, 1] }.first&.to_i
      source = line && @record['spec_text'].to_s.lines[line - 1]
      return nil unless source

      "Failed at [`#{File.basename(@spec_path)}:#{line}`](../#{@spec_path}#L#{line}):\n\n```ruby\n#{source.strip}\n```"
    end

    def message_lines(exception)
      message = exception['message'].to_s.strip
      message = "#{exception['class']}: #{message}" unless @run['status'] == 'failed'
      message.lines.map(&:rstrip)
    end

    def passed_section
      "## Passed\n\n```diff\n#{passed_examples.map { "+ #{it['full_description']}" }.join("\n")}\n```"
    end

    def summary
      "```console\n$ #{display_command}\n#{@rspec['summary_line']}\nFinished in #{duration} seconds\n```"
    end

    def display_command = @record['display_command'].to_s.strip.empty? ? nil : @record['display_command']

    def duration
      format('%.1f', @rspec.dig('summary', 'duration').to_f)
    end
  end
end
