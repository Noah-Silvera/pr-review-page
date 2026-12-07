require 'json'
require 'optparse'
require 'time'
require_relative 'commands'
require_relative 'fix_command'
require_relative 'local_terms'
require_relative 'repro_config'
require_relative 'reproduction'
require_relative 'site'

module GenerateReviewArtifact
  module ReproductionCommand
    Refused = Commands::Refused
    Usage = ReproUsage

    USAGE = 'reproduction put <owner/repo/n> <finding id> --file <reproduction.json> | ' \
            'reproduction fix <owner/repo/n> <finding id> --head <sha> --result fixed|partly|not_fixed|cant_tell [--name <name>] [--note <text>]'.freeze
    FIX_RESULTS = %w[fixed partly not_fixed cant_tell].freeze

    module_function

    def run(arguments, site:, terms: LocalTerms.load, clock: -> { Time.now.utc.iso8601 })
      case arguments.shift
      when 'put' then put(arguments, site:, terms:, clock:)
      when 'fix' then fix(arguments, site:, clock:)
      else raise Usage, USAGE
      end
      0
    rescue OptionParser::ParseError => e
      raise Usage, "#{e.message}. #{USAGE}"
    end

    def put(arguments, site:, terms:, clock:)
      file = nil
      key, id, *rest = OptionParser.new { |o| o.on('--file FILE') { file = it } }.parse(arguments)
      raise Usage, USAGE unless key && id && file && rest.empty?

      entry = read(file)
      problems = Reproduction.entry_problems(entry, file)
      raise Refused, problems.join("\n") if problems.any?

      page = review_data(site, key)
      leaks = LocalTerms.problems(Reproduction.leak_entries(id, [entry]), terms, -> { own_text(page) })
      raise Refused, leaks.join("\n") if leaks.any?

      entry = Reproduction.absolute([entry], File.dirname(File.expand_path(file))).first
      docs = begin
        Reproduction.docs(id, entry, at: clock.call)
      rescue Reproduction::Invalid => e
        raise Refused, e.message
      end
      write(site, key) do
        finding!(site, key, id)
        record_id = Reproduction.doc_id(id, entry['name'])
        previous = site.doc(key, 'reproduction', record_id)
        stale = previous ? Array(previous.dig('data', 'runs')).flat_map { Array(it['screenshots']) } - docs.keys.map { it.split('/', 2).last } : []
        docs.map { |path, data| set_op(site, key, path, data) } + stale.filter_map { delete_op(site, key, "walk/#{it}") }
      end
      puts "#{id}: reproduction #{entry['name']} #{entry['verdict']} (#{docs.size - 1} screenshots)"
    end

    def fix(arguments, site:, clock:)
      options = {}
      key, id, *rest = OptionParser.new do |o|
        o.on('--head SHA') { options[:head] = it }
        o.on('--result RESULT') { options[:result] = it }
        o.on('--name NAME') { options[:name] = it }
        o.on('--note TEXT') { options[:note] = it }
      end.parse(arguments)
      raise Usage, USAGE unless key && id && options[:head] && options[:result] && rest.empty?
      raise Usage, "--result #{options[:result]} not in #{FIX_RESULTS.join('|')}" unless FIX_RESULTS.include?(options[:result])

      head = FixCommand.resolve(site, key, options[:head])
      name = nil
      write(site, key) do
        finding!(site, key, id)
        doc = pick(site, key, id, options[:name])
        name = doc.dig('data', 'name')
        result = { 'result' => options[:result], 'at' => clock.call, 'note' => options[:note] }.compact
        data = doc['data'].merge('fix' => (doc.dig('data', 'fix') || {}).merge(head => result))
        [{ 'op' => 'set', 'collection' => 'reproduction', 'id' => doc['id'], 'data' => data, 'if_version' => doc['version'] }]
      end
      puts "#{id}: reproduction #{name} #{options[:result]} at #{head[0, 10]}"
    end

    def pick(site, key, id, name)
      docs = site.docs(key, 'reproduction').select { it.dig('data', 'finding') == id }
      return docs.find { it.dig('data', 'name') == name } || raise(Refused, "#{id} has no reproduction named #{name}") if name
      raise Refused, "#{id} has no reproduction on #{key}; add one with reproduction put" if docs.empty?
      raise Refused, "#{id} has #{docs.size} reproductions; name one with --name #{docs.map { it.dig('data', 'name') }.sort.join('|')}" if docs.size > 1

      docs.first
    end

    def write(site, key)
      Commands::MAX_TRIES.times do
        site.write(key, yield)
        return
      rescue Site::Error => e
        raise unless e.code == 'version_conflict'
      end
      raise Refused, "the reproduction kept changing (#{Commands::MAX_TRIES} tries); run it again"
    end

    def set_op(site, key, path, data)
      collection, id = path.split('/', 2)
      existing = site.doc(key, collection, id)
      { 'op' => 'set', 'collection' => collection, 'id' => id, 'data' => data }.merge(existing ? { 'if_version' => existing['version'] } : {})
    end

    def delete_op(site, key, path)
      collection, id = path.split('/', 2)
      existing = site.doc(key, collection, id)
      existing && { 'op' => 'delete', 'collection' => collection, 'id' => id, 'if_version' => existing['version'] }
    end

    def finding!(site, key, id) = site.doc(key, 'findings', id) || raise(Refused, "no such finding #{id} on #{key}")

    def review_data(site, key) = JSON.parse(site.file(key, 'review-data.json') || raise(Refused, "no review-data.json on #{key}; publish the page first"))

    def own_text(page) = [page.dig('pr', 'title'), *Array(page['commits']).map { it['message'] }, *(page['blobs'] || {}).values].join("\n")

    def read(file)
      entry = JSON.parse(File.read(file))
      raise Refused, "#{file} is not a reproduction object" unless entry.is_a?(Hash)

      entry
    rescue Errno::ENOENT, JSON::ParserError => e
      raise Refused, "#{file}: #{e.message}"
    end
  end
end
