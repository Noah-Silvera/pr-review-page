require 'json'
require 'open3'
require 'optparse'
require_relative 'schema'

module GenerateReviewArtifact
  # Turns the findings a code review reports (a JSON array, or an object with a `findings`
  # array, of file, line, short_summary, summary, failure_scenario, category and verdict)
  # into a findings.json that `build` accepts.
  class FromCodeReview
    class Refused < StandardError; end

    USAGE = 'findings from-code-review --input <report.json> --repo <owner/name> --pr <number> --out <findings.json> [--tag blocking|non-blocking|if-minor|deferred|pre-existing]'.freeze
    CORRECTNESS = %w[correctness bug security].freeze

    attr_reader :without_verdict

    def self.blame(head, file, line)
      out, _err, status = Open3.capture3('git', 'blame', '--porcelain', '-L', "#{line},#{line}", head, '--', file)
      return out[/\A\h{40}/] if status.success?

      out, _err, status = Open3.capture3('jj', '--ignore-working-copy', 'file', 'annotate', '-r', head,
                                         '-T', 'commit.commit_id() ++ " " ++ line_number ++ "\n"', file)
      status.success? ? out[/^(\h{40}) #{line}$/, 1] : nil
    rescue Errno::ENOENT
      nil
    end

    def initialize(github, report, repo:, number:, tag: 'non-blocking', blamer: self.class.method(:blame))
      @github = github
      @report = report
      @repo = repo
      @number = number
      @tag = tag
      @blamer = blamer
    end

    def run
      head = @github.rest("pulls/#{@number}").dig('head', 'sha')
      @shas = @github.rest_all("pulls/#{@number}/commits").map { it['sha'] }
      raise Refused, "PR #{@number} has no commits" if @shas.empty?

      @head = head
      items = if @report.is_a?(Array) then @report
              elsif @report.is_a?(Hash) && @report['findings'].is_a?(Array) then @report['findings']
              else raise Refused, 'The report must be a JSON array of findings, or an object with a "findings" array.'
              end
      @without_verdict = items.count { it.is_a?(Hash) && it['verdict'].to_s.strip.empty? }
      findings = items.each_with_index.map { |item, index| finding(item, index + 1) }
      doc = { 'pr' => { 'repo' => @repo, 'number' => @number },
              'commits' => [],
              'findings' => findings, 'dropped' => [] }
      problems = Schema.problems(doc, draft: true)
      raise Refused, problems.join("\n") if problems.any?

      doc
    end

    private

    def finding(item, number)
      explanation = [item['summary'], item['failure_scenario'] && "**Failure scenario:** #{item['failure_scenario']}"].compact.join("\n\n")
      behavior = CORRECTNESS.include?(item['category'].to_s) || item['category'].nil?
      { 'id' => "f#{number}", 'commit' => commit_for(item['file'], item['line']),
        'label' => behavior ? 'issue' : 'suggestion',
        'tag' => @tag, 'confidence' => item['verdict'] == 'CONFIRMED' ? 'verified' : 'plausible',
        'file' => item['file'], 'line' => item['line'], 'subject' => item['short_summary'] || item['summary'].to_s[/\A[^.\n]*/],
        'explanation' => explanation, 'behavior_claim' => behavior }
    end

    def commit_for(file, line)
      sha = file && line ? @blamer.call(@head, file, line) : nil
      return sha if sha && @shas.include?(sha)

      @shas.reverse.find { |candidate| Array(@github.rest("commits/#{candidate}")['files']).any? { it['filename'] == file } } || @shas.last
    end

    public

    def self.run(arguments, github_for:)
      options = { tag: 'non-blocking' }
      OptionParser.new do |o|
        o.on('--input FILE') { options[:input] = it }
        o.on('--repo REPO') { options[:repo] = it }
        o.on('--pr N', Integer) { options[:pr] = it }
        o.on('--out FILE') { options[:out] = it }
        o.on('--tag TAG', Schema::TAGS) { options[:tag] = it }
      end.parse!(arguments)
      raise Refused, USAGE unless options.values_at(:input, :repo, :pr, :out).all?

      report = JSON.parse(File.read(options[:input]))
      converter = new(github_for.call(options[:repo]), report, repo: options[:repo], number: options[:pr], tag: options[:tag])
      doc = converter.run
      File.write(options[:out], JSON.pretty_generate(doc))
      puts "#{doc['findings'].size} findings written to #{options[:out]}"
      return if converter.without_verdict.zero?

      warn "warning: #{converter.without_verdict} of #{doc['findings'].size} findings had no verdict and are marked plausible; " \
           'check each against the code and set confidence to verified where it holds'
    rescue OptionParser::ParseError => e
      raise Refused, "#{e.message}. #{USAGE}"
    end
  end
end
