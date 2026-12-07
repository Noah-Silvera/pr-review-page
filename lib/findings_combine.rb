require 'json'
require 'optparse'
require_relative 'commands'
require_relative 'findings_merge'
require_relative 'reproduction'
require_relative 'schema'

module GenerateReviewArtifact
  module FindingsCombine
    Refused = Commands::Refused

    USAGE = 'findings combine --findings <merged.json> --decisions <decisions.json> --out <findings.json>'.freeze
    SEVERITY = %w[issue suggestion question nitpick thought chore commit praise].freeze
    CONFIDENCE_ORDER = %w[reproduced verified plausible not_reproduced].freeze

    module_function

    def run(arguments)
      findings_file = decisions_file = out = nil
      rest = OptionParser.new do |o|
        o.on('--findings FILE') { findings_file = it }
        o.on('--decisions FILE') { decisions_file = it }
        o.on('--out FILE') { out = it }
      end.parse(arguments)
      raise Refused, USAGE unless findings_file && decisions_file && out && rest.empty?

      doc = FindingsMerge.read(findings_file)
      decisions = JSON.parse(File.read(decisions_file))
      raise Refused, "#{decisions_file} is not a JSON array" unless decisions.is_a?(Array) && decisions.all?(Hash)

      result = combine(doc, decisions)
      problems = Schema.problems(result)
      raise Refused, problems.join("\n") if problems.any?

      File.write(out, JSON.pretty_generate(result))
      puts "#{result['findings'].size} findings written to #{out} (#{decisions.size} combined)"
    rescue OptionParser::ParseError, Errno::ENOENT, JSON::ParserError => e
      raise Refused, "#{e.message}. #{USAGE}"
    end

    def combine(doc, decisions)
      findings = Array(doc['findings'])
      by_id = findings.to_h { [it['id'], it] }
      seen = []
      decisions = decisions.map { Schema.explained(it) }
      decisions.each do |decision|
        ids = decision['ids']
        raise Refused, "a decision needs at least two ids: #{decision.inspect}" unless ids.is_a?(Array) && ids.uniq.size >= 2
        raise Refused, "a decision needs a subject: #{ids.inspect}" if decision['subject'].to_s.strip.empty?
        raise Refused, "a decision needs an impact: #{ids.inspect}" if decision['impact'].to_s.strip.empty?

        unknown = ids.reject { by_id.key?(it) }
        raise Refused, "unknown finding id #{unknown.first}" if unknown.any?

        repeated = ids.find { seen.include?(it) }
        raise Refused, "#{repeated} appears in two decisions" if repeated

        seen.concat(ids)
      end
      replaced = decisions.to_h { |decision| [decision['ids'].first, fold(decision, decision['ids'].map { by_id[it] })] }
      absorbed = decisions.flat_map { it['ids'].drop(1) }
      kept = findings.reject { absorbed.include?(it['id']) }.map { replaced.fetch(it['id'], it) }
      doc.merge('findings' => kept.each_with_index.map { |finding, index| finding.merge('id' => "f#{index + 1}") })
    end

    def fold(decision, members)
      base = members.first
      merged_from = Array(base['merged_from']) + members.drop(1).map do
        { 'found_by' => Array(it['found_by']), 'subject' => it['subject'], 'explanation' => it['explanation'], 'impact' => it['impact'] }.merge(it.slice('behavior_claim', 'reproduction_steps'))
      end
      steps = [decision, *members].map { it['reproduction_steps'] }.find { !it.to_s.strip.empty? }
      reproductions = Reproduction.concat(members.map { it['reproductions'] })
      base.merge(
        'label' => members.map { it['label'] }.min_by { SEVERITY.index(it) || SEVERITY.size },
        'tag' => members.any? { it['tag'] == 'blocking' } ? 'blocking' : base['tag'],
        'confidence' => members.map { it['confidence'] }.min_by { CONFIDENCE_ORDER.index(it) || CONFIDENCE_ORDER.size },
        'found_by' => members.flat_map { Array(it['found_by']) }.uniq,
        'subject' => decision['subject'], 'explanation' => decision['explanation'].to_s, 'impact' => decision['impact'], 'merged_from' => merged_from,
        'behavior_claim' => decision.fetch('behavior_claim') { members.any? { it['behavior_claim'] == true } }
      ).merge(steps ? { 'reproduction_steps' => steps } : {}).merge(reproductions.empty? ? {} : { 'reproductions' => reproductions })
    end
  end
end
