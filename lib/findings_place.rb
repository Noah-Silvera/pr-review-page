require 'json'
require 'optparse'
require_relative 'placement'
require_relative 'site'

module GenerateReviewArtifact
  module FindingsPlace
    USAGE = 'findings place --key <owner/repo/n> [--dry-run]'.freeze

    module_function

    def run(arguments, site:)
      key = nil
      dry_run = false
      OptionParser.new do |o|
        o.on('--key KEY') { key = it }
        o.on('--dry-run') { dry_run = true }
      end.parse!(arguments)
      raise Commands::Refused, USAGE unless key

      apply(site, key, dry_run:)
    rescue OptionParser::ParseError => e
      raise Commands::Refused, "#{e.message}. #{USAGE}"
    end

    def apply(site, key, dry_run: false, quiet_empty: false)
      data = JSON.parse(site.file(key, 'review-data.json') || raise(Commands::Refused, "no review-data.json on #{key}; build and publish the page first"))
      counts = lines = nil
      Commands::MAX_TRIES.times do
        docs = site.docs(key)
        placed, lines = Placement.compute(data, docs)
        stored = docs.select { it['collection'] == 'place' }.to_h { ["place/#{it['id']}", it] }
        ops, counts = changes(placed, stored)
        begin
          site.write(key, ops) if ops.any? && !dry_run
          break
        rescue Site::Error => e
          raise unless e.code == 'version_conflict'

          counts = nil
        end
      end
      raise Commands::Refused, "the page kept changing under the placement (#{Commands::MAX_TRIES} tries); run it again" unless counts

      lines.each { puts it }
      puts summary(counts, dry_run) unless quiet_empty && counts.values.all?(&:zero?)
    end

    def changes(placed, stored)
      counts = Hash.new(0)
      ops = placed.filter_map do |path, doc|
        if stored[path]&.dig('data') == doc
          counts[:unchanged] += 1
          next
        end
        counts[doc['outdated'] ? :outdated : :placed] += 1
        collection, id = path.split('/', 2)
        { 'op' => 'set', 'collection' => collection, 'id' => id, 'data' => doc }.tap { |op| op['if_version'] = stored[path]['version'] if stored[path] }
      end
      (stored.keys - placed.keys).each do |path|
        counts[:removed] += 1
        ops << { 'op' => 'delete', 'collection' => 'place', 'id' => stored[path]['id'], 'if_version' => stored[path]['version'] }
      end
      [ops, counts]
    end

    def summary(counts, dry_run)
      text = "placed #{counts[:placed]}, outdated #{counts[:outdated]}, unchanged #{counts[:unchanged]}"
      text += ", removed #{counts[:removed]}" if counts[:removed].positive?
      "#{'dry run: ' if dry_run}#{text}"
    end
  end
end
