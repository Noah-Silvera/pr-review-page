require 'json'
require 'optparse'
require_relative 'code_links'
require_relative 'commands'
require_relative 'findings_merge'
require_relative 'schema'

module GenerateReviewArtifact
  module FindingsLink
    Refused = Commands::Refused

    USAGE = 'findings link --findings <findings.json> --out <findings.json> --git-dir <dir> --head <sha> --base <sha> [--main <sha>] [--report <file>]'.freeze
    FIELDS = %w[discussion suggestion reproduction_steps].freeze

    module_function

    def run(arguments)
      options = {}
      rest = OptionParser.new do |o|
        %w[findings out git-dir head base main report].each { |name| o.on("--#{name} VALUE") { options[name] = it } }
      end.parse(arguments)
      raise Refused, USAGE unless %w[findings out git-dir head base].all? { options[it] } && rest.empty?

      doc = FindingsMerge.read(options['findings'])
      repo = doc.dig('pr', 'repo')
      raise Refused, "#{options['findings']} has no pr.repo" unless repo.is_a?(String) && !repo.empty?

      code_links = CodeLinks.new(git_dir: options['git-dir'], repo:, head: options['head'], base: options['base'], main: options['main'])
      result, report = link(doc, code_links)
      problems = Schema.problems(result)
      raise Refused, problems.join("\n") if problems.any?

      File.write(options['out'], JSON.pretty_generate(result))
      File.write(options['report'], JSON.pretty_generate(report)) if options['report']
      changed = report['links'].map { it['id'] }.uniq.size
      puts "#{report['links'].size} links in #{changed} findings written to #{options['out']} (#{report['unlinked'].size} left unlinked)"
    rescue OptionParser::ParseError, Errno::ENOENT => e
      raise Refused, "#{e.message}. #{USAGE}"
    end

    def link(doc, code_links)
      report = { 'links' => [], 'unlinked' => [] }
      findings = Array(doc['findings']).map do |finding|
        FIELDS.each_with_object(finding.dup) do |field, rewritten|
          next unless finding[field].is_a?(String)

          result = code_links.rewrite(finding[field], at: finding['commit'])
          rewritten[field] = result['text']
          %w[links unlinked].each { |kind| report[kind].concat(result[kind].map { it.merge('id' => finding['id'], 'field' => field) }) }
        end
      end
      [doc.merge('findings' => findings), report]
    end
  end
end
