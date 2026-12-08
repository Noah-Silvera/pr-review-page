require 'json'
require 'optparse'
require_relative 'commands'
require_relative 'fix_plan'

module GenerateReviewArtifact
  module FindingsShow
    Refused = Commands::Refused

    SHOW_USAGE = 'findings show <owner/repo/n> <finding-id> [--json]'.freeze
    LIST_USAGE = 'findings list <owner/repo/n> [--json]'.freeze
    FIELDS = %w[subject label tag decision file line commit explanation suggestion impact reproduction_steps root_cause].freeze
    TEXTS = { 'explanation' => 'Explanation', 'suggestion' => 'Suggestion', 'impact' => 'Impact', 'reproduction_steps' => 'Reproduction steps', 'root_cause' => 'Root cause' }.freeze

    module_function

    def show(arguments, site:)
      json = false
      rest = OptionParser.new { |o| o.on('--json') { json = true } }.parse(arguments)
      raise Refused, SHOW_USAGE unless rest.size == 2

      key, id = rest
      finding = site.doc(key, 'findings', id) || raise(Refused, "no such finding #{id} on #{key}")
      shown = { 'id' => id }.merge(finding['data'].slice(*FIELDS))
      return puts(JSON.pretty_generate(shown)) if json

      puts "#{id}  #{shown['file']}:#{shown['line']}  #{shown.values_at('label', 'tag', 'decision').compact.join(', ')}", shown['subject']
      TEXTS.each { |field, title| puts '', "#{title}:", shown[field] unless shown[field].to_s.strip.empty? }
    rescue OptionParser::ParseError => e
      raise Refused, "#{e.message}. #{SHOW_USAGE}"
    end

    def list(arguments, site:)
      json = false
      rest = OptionParser.new { |o| o.on('--json') { json = true } }.parse(arguments)
      raise Refused, LIST_USAGE unless rest.size == 1

      checks = site.docs(rest.first, 'check').to_h { [it['id'], it['data'].slice('verdict', 'head', 'at')] }
      rows = site.docs(rest.first, 'findings').sort_by { FixPlan.order(it['id']) }.map do |doc|
        { 'id' => doc['id'] }.merge(doc['data'].slice('tag', 'decision', 'file', 'line', 'subject'), 'check' => checks[doc['id']])
      end
      return puts(JSON.pretty_generate(rows)) if json

      rows.each do |row|
        check = row['check'] ? "#{row['check']['verdict']} at #{row['check']['head'].to_s[0, 10]}" : 'not checked'
        puts [row['id'], row['tag'], row['decision'], check, "#{row['file']}:#{row['line']}", row['subject']].join('  ')
      end
    rescue OptionParser::ParseError => e
      raise Refused, "#{e.message}. #{LIST_USAGE}"
    end
  end
end
