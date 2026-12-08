require 'optparse'
require_relative 'commands'
require_relative 'repro_config'
require_relative 'site'
require_relative 'state'

module GenerateReviewArtifact
  module PagesCommand
    USAGE = 'pages refresh [--dry-run]'.freeze

    module_function

    def run(arguments, site:)
      dry_run = parse(arguments)
      totals = { refreshed: 0, current: 0, none: 0, refused: 0 }
      State.all.map(&:key).each { page(site, it, dry_run, totals) }
      done = "#{totals[:refreshed]} #{totals[:refreshed] == 1 ? 'page' : 'pages'} #{dry_run ? 'to refresh' : 'refreshed'}"
      refused = totals[:refused].zero? ? '' : ", #{totals[:refused]} refused"
      puts "#{done}, #{totals[:current]} current, #{totals[:none]} without a page#{refused}"
      totals[:refused].zero? ? 0 : 1
    end

    def parse(arguments)
      verb, *rest = arguments
      dry_run = false
      rest = OptionParser.new { |o| o.on('--dry-run') { dry_run = true } }.parse(rest)
      raise ReproUsage, USAGE unless verb == 'refresh' && rest.empty?

      dry_run
    rescue OptionParser::ParseError => e
      raise ReproUsage, "#{e.message}. #{USAGE}"
    end

    def page(site, key, dry_run, totals)
      unless site.page?(key)
        puts "#{key}: no page"
        return totals[:none] += 1
      end
      return totals[:current] += 1 if Commands.page_current?(site, key)

      if dry_run
        puts "#{key}: stale"
      else
        Commands.publish_page(site, key)
        puts "#{key}: refreshed"
      end
      totals[:refreshed] += 1
    rescue Commands::Refused => e
      totals[:refused] += 1
      puts "#{key}: refused: #{e.message}"
    end
  end
end
