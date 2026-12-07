require 'json'
require 'optparse'
require 'time'
require_relative 'anchor'
require_relative 'commands'
require_relative 'rewritten'
require_relative 'schema'
require_relative 'site'

module GenerateReviewArtifact
  module FindingsEdit
    Refused = Commands::Refused

    FIELDS = %w[explanation impact reproduction_steps root_cause].freeze
    WALKS = %w[seen not_seen].freeze
    IMAGE_TYPES = { '.jpg' => 'jpeg', '.jpeg' => 'jpeg', '.webp' => 'webp', '.png' => 'png' }.freeze
    MAX_IMAGE = 800 * 1024
    USAGE = 'findings edit <owner/repo/n> <finding-id> [--explanation-file <file>] [--impact-file <file>] [--steps-file <file>] [--root-cause-file <file>] [--root-cause-basis proven|traced|hypothesis] [--behavior-claim yes|no] [--line <head line>] [--walked seen|not_seen --head <sha> --screenshot <image>...]'.freeze

    module_function

    def run(arguments, site:)
      files = {}
      claim = nil
      line = nil
      basis = nil
      walked = nil
      head = nil
      shots = []
      OptionParser.new do |o|
        o.on('--explanation-file FILE') { files['explanation'] = it }
        o.on('--impact-file FILE') { files['impact'] = it }
        o.on('--steps-file FILE') { files['reproduction_steps'] = it }
        o.on('--root-cause-file FILE') { files['root_cause'] = it }
        o.on('--root-cause-basis VALUE', Schema::ROOT_CAUSE_BASES) { basis = it }
        o.on('--behavior-claim VALUE', %w[yes no]) { claim = it == 'yes' }
        o.on('--line N', Integer) { line = it }
        o.on('--walked VALUE', WALKS) { walked = it }
        o.on('--head SHA') { head = it }
        o.on('--screenshot FILE') { shots << it }
      end.parse!(arguments)
      raise Refused, USAGE unless arguments.size == 2
      raise Refused, "--head and --screenshot need --walked seen|not_seen. #{USAGE}" if walked.nil? && (head || shots.any?)
      raise Refused, "nothing to change. #{USAGE}" if files.empty? && claim.nil? && line.nil? && basis.nil? && walked.nil?

      key, id = arguments
      walk = walked && walk_of(walked, head, shots)
      changes = files.sort_by { |field, _| FIELDS.index(field) }.to_h { |field, path| [field, read(path)] }
      changes['behavior_claim'] = claim unless claim.nil?
      changes['root_cause_basis'] = basis if basis
      write(site, key, id, changes, line, walk)
      puts "#{id}: updated #{[*changes.keys, *('steps_walk' if walk), *('line' if line)].join(', ')}"
    rescue OptionParser::ParseError => e
      raise Refused, "#{e.message}. #{USAGE}"
    end

    def read(path)
      text = File.exist?(path) ? File.read(path).strip : raise(Refused, "no such file: #{path}")
      raise Refused, "#{path} is empty" if text.empty?

      text
    end

    def walk_of(walked, head, shots)
      raise Refused, "--walked needs --head <sha>. #{USAGE}" unless head
      raise Refused, "--walked needs at least one --screenshot <image>. #{USAGE}" if shots.empty?

      { 'result' => walked, 'head' => head, 'images' => shots.map { image(it) } }
    end

    def image(path)
      type = IMAGE_TYPES[File.extname(path).downcase] || raise(Refused, "#{path}: a screenshot is a #{IMAGE_TYPES.keys.join(', ')} file")
      raise Refused, "no such file: #{path}" unless File.file?(path)
      raise Refused, "#{path} is #{File.size(path) / 1024} KB, over the #{MAX_IMAGE / 1024} KB limit; take the screenshot as JPEG" if File.size(path) > MAX_IMAGE

      "data:image/#{type};base64,#{[File.binread(path)].pack('m0')}"
    end

    def write(site, key, id, changes, line, walk)
      Commands::MAX_TRIES.times do
        doc = site.doc(key, 'findings', id) || raise(Refused, "no such finding #{id} on #{key}")
        refuse(site, key, id, doc['data'])
        root_cause(site, key, id, doc['data'], changes, walk)
        data = line ? changes.merge(anchor(site, key, id, doc['data'], line)) : changes
        data, extra = walk ? record_walk(site, key, id, doc['data'], data, walk) : [data, []]
        begin
          return site.write(key, [{ 'op' => 'update', 'collection' => 'findings', 'id' => id, 'data' => data, 'if_version' => doc['version'] }, *extra])
        rescue Site::Error => e
          raise unless e.code == 'version_conflict'
        end
      end
      raise Refused, "findings/#{id} kept changing (#{Commands::MAX_TRIES} tries); run it again"
    end

    def root_cause(site, key, id, finding, changes, walk)
      basis = changes['root_cause_basis']
      raise Refused, "#{id}: --root-cause-file needs --root-cause-basis proven|traced|hypothesis (the finding has none yet)" if changes.key?('root_cause') && basis.nil? && finding['root_cause_basis'].nil?
      raise Refused, "#{id} has no root cause to set a basis for; give --root-cause-file" if basis && changes.fetch('root_cause', finding['root_cause']).to_s.strip.empty?
      return unless basis == 'proven'

      seen = (walk ? walk['result'] : finding.dig('steps_walk', 'result')) == 'seen'
      return if seen || site.doc(key, 'repro', id)&.dig('data', 'verdict') == 'reproduced'
      return if site.docs(key, 'reproduction').any? { it.dig('data', 'finding') == id && it.dig('data', 'verdict') == 'reproduced' }

      raise Refused, "#{id}: proven needs a repro/#{id} doc or a reproduction with verdict reproduced, or a steps_walk result seen (walk the steps and record it with --walked seen); none exists"
    end

    def record_walk(site, key, id, finding, data, walk)
      steps = data.fetch('reproduction_steps') { finding['reproduction_steps'] }
      raise Refused, "#{id} has no reproduction steps to walk; give --steps-file" if steps.to_s.strip.empty?

      head = walk_head(site, key, id, finding, walk['head'])
      paths = walk['images'].each_index.map { "walk/#{id}-#{it + 1}" }
      stale = (Array(finding.dig('steps_walk', 'screenshots')) - paths).select { |path| site.doc(key, 'walk', path.split('/', 2).last) }
      sets = walk['images'].each_with_index.map do |url, i|
        { 'op' => 'set', 'collection' => 'walk', 'id' => "#{id}-#{i + 1}", 'data' => { 'finding' => id, 'n' => i + 1, 'data_url' => url } }
      end
      deletes = stale.map { { 'op' => 'delete', 'collection' => 'walk', 'id' => it.split('/', 2).last } }
      [data.merge('steps_walk' => { 'result' => walk['result'], 'head' => head, 'at' => Time.now.utc.iso8601, 'screenshots' => paths }), sets + deletes]
    end

    def walk_head(site, key, id, finding, given)
      page = JSON.parse(site.file(key, 'review-data.json') || raise(Refused, "no review-data.json on #{key}; publish the page first"))
      shas = Array(page['commits']).map { it['sha'] }
      from = shas.index(finding['commit']) || raise(Refused, "#{id}: its commit #{finding['commit'].to_s[0, 10]} is not one of the PR's commits on the page")
      matches = shas.select { it == given || (given.size >= 7 && it.start_with?(given)) }
      raise Refused, "#{given} is not one of the PR's commits (give at least 7 characters of one)" if matches.empty?
      raise Refused, "#{given} matches more than one of the PR's commits" if matches.size > 1
      raise Refused, "#{given} is before the finding's commit #{finding['commit'][0, 10]}; walk the steps at that commit or a later one" if shas.index(matches.first) < from

      matches.first
    end

    def anchor(site, key, id, finding, number)
      page = JSON.parse(site.file(key, 'review-data.json') || raise(Refused, "no review-data.json on #{key}; publish the page first"))
      entry = page['head']['files'].find { it['path'] == finding['file'] }
      head = entry && page['blobs'][entry['blob']]
      raise Refused, "#{id}: #{finding['file']} is not in the PR head" if head.nil?
      raise Refused, "#{id}: #{number} is not a line of #{finding['file']} at the PR head" if Anchor.line_at(head, number).nil?

      text = Rewritten.known_text(page, finding['commit'], finding['file'])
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
