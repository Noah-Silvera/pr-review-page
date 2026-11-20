require 'json'
require 'optparse'
require_relative 'anchor'
require_relative 'commands'
require_relative 'findings_reanchor'
require_relative 'site'

module GenerateReviewArtifact
  module FindingsEdit
    Refused = Commands::Refused

    FIELDS = %w[impact reproduction_steps].freeze
    USAGE = 'findings edit <owner/repo/n> <finding-id> [--impact-file <file>] [--steps-file <file>] [--behavior-claim yes|no] [--line <head line>]'.freeze

    module_function

    def run(arguments, site:)
      files = {}
      claim = nil
      line = nil
      OptionParser.new do |o|
        o.on('--impact-file FILE') { files['impact'] = it }
        o.on('--steps-file FILE') { files['reproduction_steps'] = it }
        o.on('--behavior-claim VALUE', %w[yes no]) { claim = it == 'yes' }
        o.on('--line N', Integer) { line = it }
      end.parse!(arguments)
      raise Refused, USAGE unless arguments.size == 2
      raise Refused, "nothing to change. #{USAGE}" if files.empty? && claim.nil? && line.nil?

      key, id = arguments
      changes = files.sort_by { |field, _| FIELDS.index(field) }.to_h { |field, path| [field, read(path)] }
      changes['behavior_claim'] = claim unless claim.nil?
      write(site, key, id, changes, line)
      puts "#{id}: updated #{[*changes.keys, *('line' if line)].join(', ')}"
    rescue OptionParser::ParseError => e
      raise Refused, "#{e.message}. #{USAGE}"
    end

    def read(path)
      text = File.exist?(path) ? File.read(path).strip : raise(Refused, "no such file: #{path}")
      raise Refused, "#{path} is empty" if text.empty?

      text
    end

    def write(site, key, id, changes, line)
      Commands::MAX_TRIES.times do
        doc = site.doc(key, 'findings', id) || raise(Refused, "no such finding #{id} on #{key}")
        refuse(site, key, id, doc['data'])
        data = line ? changes.merge(anchor(site, key, id, doc['data'], line)) : changes
        begin
          return site.write(key, [{ 'op' => 'update', 'collection' => 'findings', 'id' => id, 'data' => data, 'if_version' => doc['version'] }])
        rescue Site::Error => e
          raise unless e.code == 'version_conflict'
        end
      end
      raise Refused, "findings/#{id} kept changing (#{Commands::MAX_TRIES} tries); run it again"
    end

    def anchor(site, key, id, finding, number)
      page = JSON.parse(site.file(key, 'review-data.json') || raise(Refused, "no review-data.json on #{key}; publish the page first"))
      entry = page['head']['files'].find { it['path'] == finding['file'] }
      head = entry && page['blobs'][entry['blob']]
      raise Refused, "#{id}: #{finding['file']} is not in the PR head" if head.nil?
      raise Refused, "#{id}: #{number} is not a line of #{finding['file']} at the PR head" if Anchor.line_at(head, number).nil?

      text = FindingsReanchor.known_text(page, finding['commit'], finding['file'])
      line = text && Anchor.head_to_commit(head, text, number)
      commit = line ? finding['commit'] : page['head']['sha']
      { 'commit' => commit, 'line' => line || number, 'line_text' => Anchor.line_at(line ? text : head, line || number), 'line_basis' => 'commit', 'line_set' => true }
    end

    def refuse(site, key, id, finding)
      raise Refused, "#{id} is a GitHub comment; its fields are not edited here" if finding['source'] == 'github'
      raise Refused, "#{id} is finalized" if finding['finalized']
      raise Refused, "#{id} is already posted on GitHub" if site.doc(key, 'gh', id)&.dig('data', 'state') == 'posted'
    end
  end
end
