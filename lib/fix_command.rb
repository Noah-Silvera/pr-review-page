require 'json'
require 'optparse'
require 'time'
require_relative 'commands'
require_relative 'findings_edit'
require_relative 'repro_config'
require_relative 'site'

module GenerateReviewArtifact
  module FixCommand
    Refused = Commands::Refused

    VERBS = %w[walk].freeze
    RESULTS = %w[seen not_seen].freeze
    WALK_USAGE = 'fix walk <owner/repo/n> <finding-id> --head <sha> --result seen|not_seen --screenshot <image>...'.freeze

    module_function

    def run(arguments, site:)
      verb, *rest = arguments
      raise ReproUsage, "fix takes one of #{VERBS.join(' ')}" unless VERBS.include?(verb)

      send("do_#{verb}", rest, site)
    end

    def do_walk(rest, site)
      head = result = nil
      shots = []
      OptionParser.new do |o|
        o.on('--head SHA') { head = it }
        o.on('--result VALUE', RESULTS) { result = it }
        o.on('--screenshot FILE') { shots << it }
      end.parse!(rest)
      raise ReproUsage, WALK_USAGE unless rest.size == 2 && head && result && shots.any?

      key, id = rest
      images = shots.map { FindingsEdit.image(it) }
      line = write(site, key, id, head, result, images)
      puts line
      0
    rescue OptionParser::ParseError => e
      raise ReproUsage, "#{e.message}. #{WALK_USAGE}"
    end

    def write(site, key, id, given, result, images)
      Commands::MAX_TRIES.times do
        doc = site.doc(key, 'findings', id) || raise(Refused, "no such finding #{id} on #{key}")
        check(doc['data'], id)
        head = resolve(site, key, given)
        previous = site.doc(key, 'fixwalk', id)
        names = images.each_index.map { "#{id}_#{head[0, 12]}-#{it + 1}" }
        begin
          site.write(key, ops(site, key, id, doc['data'], head, result, images, names, previous))
          return "#{id}: fix walk at #{head[0, 10]}: #{result == 'seen' ? 'not_fixed' : 'fixed'} (#{images.size} screenshots)"
        rescue Site::Error => e
          raise unless e.code == 'version_conflict'
        end
      end
      raise Refused, "fixwalk/#{id} kept changing (#{Commands::MAX_TRIES} tries); run it again"
    end

    def ops(site, key, id, finding, head, result, images, names, previous)
      was = finding.dig('steps_walk', 'head') if finding.dig('steps_walk', 'result') == 'seen'
      record = { 'finding' => id, 'head' => head, 'result' => result, 'status' => result == 'seen' ? 'not_fixed' : 'fixed', 'was' => was,
                 'at' => Time.now.utc.iso8601, 'screenshots' => names.map { "walk/#{it}" } }
      sets = images.each_with_index.map do |url, i|
        { 'op' => 'set', 'collection' => 'walk', 'id' => names[i], 'data' => { 'finding' => id, 'n' => i + 1, 'head' => head, 'data_url' => url } }
      end
      stale = Array(previous&.dig('data', 'screenshots')).map { it.split('/', 2).last } - names
      deletes = stale.select { site.doc(key, 'walk', it) }.map { { 'op' => 'delete', 'collection' => 'walk', 'id' => it } }
      fixwalk = { 'op' => 'set', 'collection' => 'fixwalk', 'id' => id, 'data' => record }
      fixwalk['if_version'] = previous['version'] if previous
      [*sets, fixwalk, *deletes]
    end

    def check(finding, id)
      raise Refused, "#{id} is a GitHub comment; comments get round verdicts, not fix walks" if finding['source'] == 'github'
      raise Refused, "#{id} is dropped" if finding['decision'] == 'dropped'
      raise Refused, "#{id} has no reproduction steps to walk" if finding['reproduction_steps'].to_s.strip.empty?
    end

    def resolve(site, key, given)
      page = JSON.parse(site.file(key, 'review-data.json') || raise(Refused, "no review-data.json on #{key}; publish the page first"))
      shas = [*Array(page['commits']).map { it['sha'] }, page.dig('head', 'sha')].compact.uniq
      matches = shas.select { it == given || (given.size >= 7 && it.start_with?(given)) }
      raise Refused, "#{given} is not one of the PR's commits (give at least 7 characters of one)" if matches.empty?
      raise Refused, "#{given} matches more than one of the PR's commits" if matches.size > 1

      matches.first
    end
  end
end
