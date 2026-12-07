require 'json'
require 'optparse'
require_relative 'checkout_command'
require_relative 'commands'
require_relative 'repro_config'
require_relative 'state'

module GenerateReviewArtifact
  module ReviewShow
    Refused = Commands::Refused
    Usage = ReproUsage

    USAGE = 'review show <owner/repo/n> [--json]'.freeze
    PR_FIELDS = %w[repo number title url base head_ref head_sha merge_base review_app].freeze
    FINDING_FIELDS = %w[id label tag decision subject file line commit behavior_claim reproduction_steps root_cause_basis].freeze

    module_function

    def run(arguments, site:)
      raise Usage, USAGE unless arguments.shift == 'show'

      json = false
      rest = OptionParser.new { |o| o.on('--json') { json = true } }.parse(arguments)
      raise Usage, USAGE unless rest.size == 1

      shown = show(site, rest.first)
      json ? puts(JSON.pretty_generate(shown)) : print(shown)
      0
    rescue OptionParser::ParseError => e
      raise Usage, "#{e.message}. #{USAGE}"
    end

    def show(site, key)
      meta = site.doc(key, 'review', 'meta') || raise(Refused, "no review/meta on #{key}; publish the page first")
      reproductions = site.docs(key, 'reproduction').map { it['data'] }.group_by { it['finding'] }
      findings = site.docs(key, 'findings').sort_by { it['id'] }.map do |doc|
        doc['data'].slice(*FINDING_FIELDS).merge('id' => doc['id'],
                                                 'reproductions' => Array(reproductions[doc['id']]).map { it.slice('name', 'title', 'verdict', 'head', 'fix') }.sort_by { it['name'].to_s })
      end
      { 'key' => key, 'pr' => meta.dig('data', 'pr').to_h.slice(*PR_FIELDS),
        'commits' => Array(meta.dig('data', 'commits')).map { it.slice('sha', 'title') },
        'findings' => findings, 'checkout' => CheckoutCommand.recorded(State.new(key)) }
    end

    def print(shown)
      pr = shown['pr']
      puts "#{shown['key']}  #{pr['title']}"
      puts "head #{pr['head_sha'].to_s[0, 10]} (#{pr['head_ref']})  base #{pr['base']} at #{pr['merge_base'].to_s[0, 10]}"
      puts "checkout: #{shown['checkout'] ? shown['checkout']['dir'] : 'none'}"
      shown['commits'].each { puts "  #{it['sha'].to_s[0, 10]} #{it['title']}" }
      shown['findings'].each do |finding|
        made = finding['reproductions'].map { "#{it['name']} #{it['verdict']}" }
        puts "#{finding['id']}  #{finding['file']}:#{finding['line']}  #{finding['subject']}#{"  [#{made.join(', ')}]" if made.any?}"
      end
    end
  end
end
