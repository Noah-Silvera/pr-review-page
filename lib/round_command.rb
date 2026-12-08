require 'json'
require 'optparse'
require_relative 'findings_link'
require_relative 'github'
require_relative 'repro_config'
require_relative 'round'
require_relative 'round_specs'
require_relative 'round_status'

module GenerateReviewArtifact
  module RoundCommand
    VERBS = %w[record status specs findings].freeze
    RECORD = { '--round' => :round, '--specs' => :specs, '--static-reason' => :static_reason, '--head' => :head, '--assess' => :assess,
               '--findings' => :findings, '--session' => :session }.freeze
    SPECS = { '--since' => :since, '--head' => :head }.freeze
    FINDING_FIELDS = %w[subject label tag file line decision round].freeze

    module_function

    def run(arguments, site:, github_for: ->(repo) { GitHub.new(repo) })
      verb, *rest = arguments
      raise ReproUsage, "round takes one of #{VERBS.join(' ')}" unless VERBS.include?(verb)

      send("do_#{verb}", rest, site, github_for)
    end

    def do_record(rest, site, github_for)
      options, (ref,) = parse(rest, RECORD, arity: 1, flags: %w[--replace])
      raise ReproUsage, 'round record needs --round, --specs, --head and --assess' unless options.values_at(:round, :specs, :head, :assess).none?(&:nil?)
      raise ReproUsage, "--specs takes #{Round::MODES.join(' or ')}" unless Round::MODES.include?(options[:specs])
      raise ReproUsage, '--round takes a positive whole number' unless options[:round].match?(/\A[1-9]\d*\z/)

      review = state(ref)
      Round.record(site, review, linker: FindingsLink.linker(review.key, github_for:), number: options[:round].to_i, specs: options[:specs], static_reason: options[:static_reason], head: options[:head],
                                     assess: read_json(options[:assess]), findings: options[:findings] && FindingsMerge.read(options[:findings]),
                                     session: options[:session] || ENV['REVIEW_PAGE_SESSION_ID'], replace: options[:replace] || false)
      0
    end

    def do_status(rest, site, github_for)
      options, (ref,) = parse(rest, {}, arity: 1, flags: %w[--json --static])
      review = state(ref)
      result = RoundStatus.new(state: review, github: github_for.call(Round.repo_of(review)), site:, static: options[:static]).call
      puts options[:json] ? JSON.generate(result) : "#{result['due'] ? 'due' : 'not due'}: #{result['reason']}"
      result['due'] ? 0 : 1
    end

    def do_specs(rest, _site, _github_for)
      options, (ref,) = parse(rest, SPECS, arity: 1, flags: %w[--json], repeated: '--spec-path')
      rows = RoundSpecs.new(state: state(ref), paths: Array(options[:spec_path]), since: options[:since], head: options[:head]).call
      puts options[:json] ? JSON.generate(rows) : rows.flat_map { |row|
        why = { 'since' => row['old_reason'], 'head' => row['new_reason'] }.compact.map { |side, reason| "#{side}: #{reason}" }
        ["#{row['path']}: #{row['old']} → #{row['new']} (#{row['result']})", *("  #{why.join('; ')}" if why.any?)]
      }
      rows.any? { it['result'] == 'error' } ? 3 : 0
    end

    def do_findings(rest, site, _github_for)
      options, (ref,) = parse(rest, {}, arity: 1, flags: %w[--json])
      key = state(ref).key
      links = site.docs(key, 'gh').to_h { [it['id'], it['data']] }
      rows = site.docs(key, 'findings').map do |doc|
        { 'id' => doc['id'] }.merge(FINDING_FIELDS.to_h { [it, doc.dig('data', it)] })
                             .merge('github' => links.dig(doc['id'], 'state') || 'none', 'thread' => links.dig(doc['id'], 'thread_id'))
      end
      puts options[:json] ? JSON.generate(rows) : rows.map { "#{it['id']} (github #{it['github']}): #{it['subject']}" }
      0
    end

    def state(ref) = State.new(State.parse_ref(ref))

    def read_json(file)
      JSON.parse(File.read(file))
    rescue Errno::ENOENT, JSON::ParserError => e
      raise ReproUsage, e.message
    end

    def parse(arguments, valued, arity:, repeated: nil, flags: [])
      options = {}
      parser = OptionParser.new do |o|
        valued.each { |flag, name| o.on("#{flag} VALUE") { options[name] = it } }
        o.on("#{repeated} VALUE") { (options[:spec_path] ||= []) << it } if repeated
        flags.each { |flag| o.on(flag) { options[flag.delete_prefix('--').to_sym] = true } }
      end
      rest = parser.parse(arguments)
      raise ReproUsage, "expected #{arity} argument(s), got #{rest.size}: #{rest.join(' ')}" unless rest.size == arity

      [options, rest]
    rescue OptionParser::ParseError => e
      raise ReproUsage, e.message
    end
  end
end
