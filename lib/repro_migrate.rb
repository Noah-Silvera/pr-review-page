require 'json'
require 'optparse'
require_relative 'commands'
require_relative 'repro_config'
require_relative 'reproduction'
require_relative 'site'
require_relative 'state'

module GenerateReviewArtifact
  module ReproMigrate
    USAGE = 'repro migrate --key <owner/repo/n> | --all [--apply]'.freeze
    VERDICTS = %w[reproduced not_reproduced could_not_check not_attempted].freeze

    class PageRefused < StandardError; end

    module_function

    def run(arguments, site:)
      key, all, apply = parse(arguments)
      keys = all ? State.all.map(&:key) : [key]
      totals = { pages: 0, refused: 0, verdicts: Hash.new(0), fixed: 0 }
      keys.each { page(site, it, apply, totals) }
      verdicts = VERDICTS.filter_map { "#{totals[:verdicts][it]} #{it}" if totals[:verdicts][it].positive? }
      records = totals[:verdicts].values.sum
      puts "#{totals[:pages]} #{totals[:pages] == 1 ? 'page' : 'pages'} #{apply ? 'migrated' : 'to migrate'}, #{totals[:refused]} refused, " \
           "#{records} #{records == 1 ? 'record' : 'records'}#{verdicts.empty? ? '' : ": #{verdicts.join(', ')}"}; #{totals[:fixed]} with fix results"
      totals[:refused].zero? ? 0 : 1
    end

    def parse(arguments)
      key = nil
      all = apply = false
      rest = OptionParser.new do |o|
        o.on('--key KEY') { key = it }
        o.on('--all') { all = true }
        o.on('--apply') { apply = true }
      end.parse(arguments)
      raise ReproUsage, USAGE unless rest.empty? && (key.nil? ^ !all)

      [key, all, apply]
    rescue OptionParser::ParseError => e
      raise ReproUsage, "#{e.message}. #{USAGE}"
    end

    def page(site, key, apply, totals)
      return puts("#{key}: no page") unless site.page?(key)

      old = site.docs(key, 'repro')
      return puts("#{key}: nothing to migrate") if old.empty?

      puts "#{key}: #{old.size} repro #{old.size == 1 ? 'doc' : 'docs'}"
      plan = plan(site, key, old)
      plan[:lines].each { puts "  #{it}" }
      count = "write #{plan[:written].size} reproduction #{plan[:written].size == 1 ? 'doc' : 'docs'} and delete #{old.size} repro #{old.size == 1 ? 'doc' : 'docs'}"
      if apply
        Commands.publish_page(site, key)
        write(site, key, plan, old)
        puts "  migrated: re-rendered the page, #{count.sub('write', 'wrote').sub('delete', 'deleted')}"
      else
        puts "  dry run: would re-render the page, #{count}"
      end
      totals[:pages] += 1
      plan[:written].each_value { totals[:verdicts][it['verdict']] += 1 }
      totals[:fixed] += plan[:written].count { |_, data| data['fix'] }
    rescue PageRefused, Commands::Refused => e
      totals[:refused] += 1
      puts "#{key}: refused: #{e.message}"
    end

    def plan(site, key, old)
      repo = key.split('/').first(2).join('/')
      dir = State.new(key).dir
      lines = []
      written = old.to_h do |doc|
        record = doc['data']
        finding = record['finding'] || doc['id']
        raise PageRefused, "repro/#{doc['id']} names finding #{finding}; fix or delete the doc first" unless finding == doc['id']

        id = Reproduction.doc_id(finding, Reproduction::RUNNER)
        fix_file = File.join(dir, 'repro', doc['id'], 'fix.json')
        fix = File.file?(fix_file) ? JSON.parse(File.read(fix_file)) : nil
        current = site.doc(key, 'reproduction', id)&.dig('data')
        data = Reproduction.runner_doc(finding, record, repo:, fix:, kept: current, at: record['at'] || Time.now.utc.iso8601)
        problems = Reproduction.entry_problems(data, "repro/#{doc['id']}")
        raise PageRefused, problems.join('; ') if problems.any?

        if current && Reproduction.runner_record(current).except('at') != Reproduction.runner_record(data).except('at')
          raise PageRefused, "reproduction/#{id} already exists and differs from repro/#{doc['id']}; compare them and delete the one that is wrong"
        end

        lines << "reproduction/#{id}: #{current ? 'already there' : detail(data, fix, dir, doc['id'])}"
        [id, data]
      end
      { lines:, written: }
    end

    def detail(data, fix, dir, id)
      return "#{data['verdict']}, no runner folder on this machine, so no fix results" unless File.exist?(File.join(dir, 'repro', id)) || File.file?(File.join(dir, 'repro', "#{id}.json"))

      count = Reproduction.from_runner({}, fix:)['fix']&.size.to_i
      count.zero? ? data['verdict'] : "#{data['verdict']}, #{count} fix #{count == 1 ? 'result' : 'results'} from this machine"
    end

    def write(site, key, plan, old)
      ops = plan[:written].map do |id, data|
        { 'op' => 'set', 'collection' => 'reproduction', 'id' => id, 'data' => data, 'if_version' => site.doc(key, 'reproduction', id)&.fetch('version') || 0 }
      end
      ops += old.map { { 'op' => 'delete', 'collection' => 'repro', 'id' => it['id'], 'if_version' => it['version'] } }
      site.write(key, ops)
    rescue Site::Error => e
      raise unless e.code == 'version_conflict'

      raise PageRefused, 'the page changed while migrating; no doc was written, run it again'
    end
  end
end
