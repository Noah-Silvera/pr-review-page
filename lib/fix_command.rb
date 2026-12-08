require 'json'
require 'optparse'
require 'time'
require_relative 'commands'
require_relative 'findings_edit'
require_relative 'findings_link'
require_relative 'fix_plan'
require_relative 'github'
require_relative 'lifecycle'
require_relative 'proof'
require_relative 'repro_config'
require_relative 'repro_store'
require_relative 'site'
require_relative 'state'

module GenerateReviewArtifact
  module FixCommand
    Refused = Commands::Refused

    VERBS = %w[walk record plan].freeze
    RESULTS = %w[seen not_seen].freeze
    READINGS = %w[looks_fixed looks_not_fixed cant_tell checked_in_diff].freeze
    WALK_USAGE = 'fix walk <owner/repo/n> <finding-id> --head <sha> --result seen|not_seen --screenshot <image>...'.freeze
    RECORD_USAGE = 'fix record <owner/repo/n> <finding-id> --head <sha> --reading looks_fixed|looks_not_fixed|cant_tell|checked_in_diff --reading-file <file>'.freeze

    PLAN_USAGE = 'fix plan <owner/repo/n> [--head <sha>] [--json]'.freeze

    module_function

    def run(arguments, site:, github_for: ->(repo) { GitHub.new(repo) }, linker: nil)
      verb, *rest = arguments
      raise ReproUsage, "fix takes one of #{VERBS.join(' ')}" unless VERBS.include?(verb)

      case verb
      when 'record' then do_record(rest, site, github_for, linker)
      when 'plan' then do_plan(rest, site)
      else do_walk(rest, site)
      end
    end

    def do_plan(rest, site)
      head = nil
      json = false
      OptionParser.new do |o|
        o.on('--head SHA') { head = it }
        o.on('--json') { json = true }
      end.parse!(rest)
      raise ReproUsage, PLAN_USAGE unless rest.size == 1

      key = rest.first
      plan = FixPlan.plan(site, key, resolve(site, key, head))
      json ? puts(FixPlan.json(plan)) : FixPlan.print(plan)
      0
    rescue OptionParser::ParseError => e
      raise ReproUsage, "#{e.message}. #{PLAN_USAGE}"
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
        check_done(site, key, id, doc['data'])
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
      walked = site.doc(key, 'reproduction', Reproduction.doc_id(id, Reproduction::WALK))&.dig('data')
      was = walked ? (walked['head'] if walked['verdict'] == 'reproduced') : (finding.dig('steps_walk', 'head') if finding.dig('steps_walk', 'result') == 'seen')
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

    def do_record(rest, site, github_for, linker)
      head = reading = file = nil
      OptionParser.new do |o|
        o.on('--head SHA') { head = it }
        o.on('--reading VALUE', READINGS) { reading = it }
        o.on('--reading-file FILE') { file = it }
      end.parse!(rest)
      raise ReproUsage, RECORD_USAGE unless rest.size == 2 && head && reading && file

      key, id = rest
      text = File.file?(file) ? File.read(file).strip : ''
      raise Refused, "#{file} is empty or missing; the reading needs its text" if text.empty?

      puts record(site, key, id, head, reading, text, linker || FindingsLink.linker(key, github_for:))
      0
    rescue OptionParser::ParseError => e
      raise ReproUsage, "#{e.message}. #{RECORD_USAGE}"
    end

    def record(site, key, id, given, reading, text, linker)
      Commands::MAX_TRIES.times do
        doc = site.doc(key, 'findings', id) || raise(Refused, "no such finding #{id} on #{key}")
        finding = doc['data']
        check_finding(finding, id)
        check_reading(finding, id, reading)
        check_done(site, key, id, finding)

        head = resolve(site, key, given)
        previous = site.doc(key, 'check', id)
        spec = spec_rung(site, key, id, head)
        walk = walk_rung(site, key, id, head)
        outcome = Proof.combine(spec: spec['status'], walk: walk['status'], reading:, behavior_claim: behaviour?(finding, reading))
        rungs = { 'spec' => spec, 'walk' => walk.merge('status' => outcome['walk']), 'reading' => { 'status' => reading, 'text' => linker.call(text, at: head, file: finding['file']) } }
        data = { 'finding' => id, 'head' => head, 'at' => Time.now.utc.iso8601, 'verdict' => outcome['verdict'], 'decided_by' => outcome['decided_by'], 'rungs' => rungs }
        op = { 'op' => 'set', 'collection' => 'check', 'id' => id, 'data' => data }
        op['if_version'] = previous['version'] if previous
        begin
          site.write(key, [op])
          return "#{id}: #{outcome['verdict']} at #{head[0, 10]} (decided by #{outcome['decided_by'].empty? ? 'nothing' : outcome['decided_by'].join(' + ')})"
        rescue Site::Error => e
          raise unless e.code == 'version_conflict'
        end
      end
      raise Refused, "check/#{id} kept changing (#{Commands::MAX_TRIES} tries); run it again"
    end

    def spec_rung(site, key, id, head)
      fix = ReproStore.load_fix(State.new(key), id)
      check = fix&.dig('checks', head)
      return reproduction_rung(site, key, id, head) unless check

      { 'status' => check['result'], 'was' => fix.dig('was', 'sha'), 'examples' => check['examples'], 'reason' => check['reason'] }.compact
    end

    def reproduction_rung(site, key, id, head)
      list = site.docs(key, 'reproduction').map { it['data'] }.select { it['finding'] == id && it.dig('fix', head) }
      status = Reproduction.fix_result(list, head)
      return { 'status' => 'none' } unless status

      { 'status' => status, 'reproductions' => list.to_h { [it['name'], it.dig('fix', head, 'result')] } }
    end

    def walk_rung(site, key, id, head)
      walk = site.doc(key, 'fixwalk', id)&.fetch('data')
      return { 'status' => 'none' } unless walk && walk['head'] == head

      { 'status' => walk['status'], 'was' => walk['was'], 'screenshots' => walk['screenshots'] }
    end

    def check_reading(finding, id, reading)
      raise Refused, "#{id} claims behaviour; give --reading looks_fixed, looks_not_fixed or cant_tell" if finding['behavior_claim'] == true && reading == 'checked_in_diff'
      raise Refused, "#{id} makes no behaviour claim; give --reading checked_in_diff, or looks_not_fixed with the reason in the reading file" if finding['behavior_claim'] == false && !%w[checked_in_diff looks_not_fixed].include?(reading)
    end

    def behaviour?(finding, reading) = finding['behavior_claim'].nil? ? reading != 'checked_in_diff' : finding['behavior_claim']

    def check(finding, id)
      check_finding(finding, id)
      raise Refused, "#{id} has no reproduction steps to walk" if finding['reproduction_steps'].to_s.strip.empty?
    end

    def check_done(site, key, id, finding)
      gh = site.doc(key, 'gh', id)&.dig('data') || {}
      viewer = site.doc(key, 'github', 'snapshot')&.dig('data', 'viewer')
      raise Refused, "#{id} is done on the page; Reopen it there first" if Lifecycle.done?(finding:, gh:, viewer:)
    end

    def check_finding(finding, id)
      raise Refused, "#{id} is a GitHub comment; comments get round verdicts, not fix walks" if finding['source'] == 'github'
      raise Refused, "#{id} is dropped" if finding['decision'] == 'dropped'
    end

    def resolve(site, key, given)
      page = JSON.parse(site.file(key, 'review-data.json') || raise(Refused, "no review-data.json on #{key}; publish the page first"))
      given ||= page.dig('head', 'sha') || raise(Refused, "no head in review-data.json on #{key}")
      shas = [*Array(page['commits']).map { it['sha'] }, page.dig('head', 'sha')].compact.uniq
      matches = shas.select { it == given || (given.size >= 7 && it.start_with?(given)) }
      raise Refused, "#{given} is not one of the PR's commits (give at least 7 characters of one)" if matches.empty? && given.size < 7
      if matches.empty?
        raise Refused, "#{given} is not one of the PR's commits on the page, which was built at #{page.dig('head', 'sha').to_s[0, 10]}. If the PR moved since, " \
                       'a rebase-only push included, rebuild the page at its head first: review-page build --findings <the findings.json the page was built from> ' \
                       "--previous #{State.new(key).dir}/build/review-data.json, then review-page publish --key #{key} --replace --no-sync"
      end
      raise Refused, "#{given} matches more than one of the PR's commits" if matches.size > 1

      matches.first
    end
  end
end
