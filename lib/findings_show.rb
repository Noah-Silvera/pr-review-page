require 'json'
require 'optparse'
require_relative 'commands'

module GenerateReviewArtifact
  module FindingsShow
    Refused = Commands::Refused

    SHOW_USAGE = 'findings show <owner/repo/n> <finding-id> [--json]'.freeze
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
  end
end
