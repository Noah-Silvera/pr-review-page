require 'json'
require 'optparse'
require_relative 'commands'
require_relative 'evidence'
require_relative 'reproduction'
require_relative 'site'

module GenerateReviewArtifact
  module FindingsCheck
    Refused = Commands::Refused

    USAGE = 'findings check <owner/repo/n> [--json]'.freeze

    module_function

    def run(arguments, site:)
      json = false
      OptionParser.new { |o| o.on('--json') { json = true } }.parse!(arguments)
      raise Refused, USAGE unless arguments.size == 1

      report = report(site, arguments.first)
      rule, review_app, incomplete, steps = report.values_at('reproductions', 'review_app', 'incomplete', 'steps')
      if json
        puts JSON.generate(report)
      else
        puts 'reproduction rule: off (the repository\'s reproductions key was off when the page was built)' unless rule
        puts review_app && review_app['url'] ? "review app: #{review_app['url']}" : "review app: none (#{review_app ? review_app['reason'] : 'not looked up'})"
        (incomplete + steps).each { puts "#{it['id']}  #{it['file']}:#{it['line']}  #{it['subject']}  — #{it['reason']}" }
        puts "#{incomplete.size} incomplete"
        puts "#{steps.size} steps flagged"
      end
      incomplete.empty? && steps.none? { it['fixable'] } ? 0 : 1
    rescue OptionParser::ParseError => e
      raise Refused, "#{e.message}. #{USAGE}"
    end

    def report(site, key)
      reproduction_docs = site.docs(key, 'reproduction').to_h { [it['id'], it['data']] }
      repro = site.docs(key, 'repro').to_h { [it['id'], it['data']] }.merge(Reproduction.runner_records(reproduction_docs.values))
      reproductions = Evidence.by_finding(reproduction_docs)
      pr = site.doc(key, 'review', 'meta')&.dig('data', 'pr')
      review_app = pr&.dig('review_app')
      rule = Evidence.rule_on?(pr)
      findings = rule ? site.docs(key, 'findings') : []
      incomplete = findings.filter_map do |doc|
        finding = doc['data']
        next unless Evidence.missing?(finding, repro[doc['id']], reproductions[doc['id']])

        row(doc, Evidence.reason(repro[doc['id']]))
      end
      steps = findings.filter_map do |doc|
        problem = Evidence.steps_problem(doc['data'], repro[doc['id']], review_app)
        row(doc, problem['reason']).merge('fixable' => problem['fixable']) if problem
      end
      { 'reproductions' => rule, 'review_app' => review_app, 'incomplete' => incomplete, 'steps' => steps }
    end

    def row(doc, reason)
      finding = doc['data']
      { 'id' => doc['id'], 'file' => finding['file'], 'line' => finding['line'], 'subject' => finding['subject'], 'reason' => reason }
    end
  end
end
