require 'json'
require 'optparse'
require_relative 'commands'
require_relative 'evidence'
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

      key = arguments.first
      repro = site.docs(key, 'repro').to_h { [it['id'], it['data']] }
      incomplete = site.docs(key, 'findings').filter_map do |doc|
        finding = doc['data']
        next unless Evidence.missing?(finding, repro[doc['id']])

        { 'id' => doc['id'], 'file' => finding['file'], 'line' => finding['line'], 'subject' => finding['subject'], 'reason' => Evidence.reason(repro[doc['id']]) }
      end
      if json
        puts JSON.generate('incomplete' => incomplete)
      else
        incomplete.each { puts "#{it['id']}  #{it['file']}:#{it['line']}  #{it['subject']}  — #{it['reason']}" }
        puts "#{incomplete.size} incomplete"
      end
      incomplete.empty? ? 0 : 1
    rescue OptionParser::ParseError => e
      raise Refused, "#{e.message}. #{USAGE}"
    end
  end
end
