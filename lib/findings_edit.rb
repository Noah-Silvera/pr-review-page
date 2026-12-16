require 'json'
require 'optparse'
require 'time'
require_relative 'anchor'
require_relative 'commands'
require_relative 'reproduction'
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
    MAX_TRANSCRIPT = 100 * 1024
    USAGE = 'findings edit <owner/repo/n> <finding-id> [--subject <text>] [--tag <tag>] [--explanation-file <file>] [--impact-file <file>] [--steps-file <file>] [--root-cause-file <file>] [--root-cause-basis proven|traced|hypothesis] [--behavior-claim yes|no] [--line <head line>] [--walked seen|not_seen --head <sha> --screenshot <image>...|--transcript <file>]'.freeze

    DROP_USAGE = 'findings drop <owner/repo/n> <finding-id>'.freeze

    module_function

    def run(arguments, site:)
      files = {}
      subject = nil
      tag = nil
      claim = nil
      line = nil
      basis = nil
      walked = nil
      head = nil
      shots = []
      transcript = nil
      OptionParser.new do |o|
        o.on('--subject TEXT') { subject = it.strip }
        o.on('--tag VALUE', Schema::TAGS) { tag = it }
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
        o.on('--transcript FILE') { transcript = it }
      end.parse!(arguments)
      raise Refused, USAGE unless arguments.size == 2
      raise Refused, "--head, --screenshot and --transcript need --walked seen|not_seen. #{USAGE}" if walked.nil? && (head || shots.any? || transcript)
      raise Refused, "nothing to change. #{USAGE}" if files.empty? && subject.nil? && tag.nil? && claim.nil? && line.nil? && basis.nil? && walked.nil?
      raise Refused, 'the subject is empty' if subject&.empty?

      key, id = arguments
      walk = walked && walk_of(walked, head, shots, transcript)
      changes = files.sort_by { |field, _| FIELDS.index(field) }.to_h { |field, path| [field, read(path)] }
      changes = { 'subject' => subject }.merge(changes) if subject
      changes['tag'] = tag if tag
      changes['behavior_claim'] = claim unless claim.nil?
      changes['root_cause_basis'] = basis if basis
      write(site, key, id, changes, line, walk)
      puts "#{id}: updated #{[*changes.keys, *('reproduction walk' if walk), *('line' if line)].join(', ')}"
    rescue OptionParser::ParseError => e
      raise Refused, "#{e.message}. #{USAGE}"
    end

    def drop(arguments, site:)
      raise Refused, DROP_USAGE unless arguments.size == 2

      key, id = arguments
      write(site, key, id, { 'decision' => 'dropped', 'dropped_at' => Time.now.utc.iso8601 }, nil, nil)
      puts "#{id}: dropped"
    end

    def read(path)
      text = File.exist?(path) ? File.read(path).strip : raise(Refused, "no such file: #{path}")
      raise Refused, "#{path} is empty" if text.empty?

      text
    end

    def walk_of(walked, head, shots, transcript)
      raise Refused, "--walked needs --head <sha>. #{USAGE}" unless head
      raise Refused, "--walked needs either --screenshot or --transcript (a saved request and response), not both. #{USAGE}" if shots.empty? == transcript.nil?
      return { 'result' => walked, 'head' => head, 'shots' => shots } unless transcript

      log = read(transcript)
      raise Refused, "#{transcript} is #{log.bytesize / 1024} KB, over the #{MAX_TRANSCRIPT / 1024} KB limit; keep the requests and responses that show it" if log.bytesize > MAX_TRANSCRIPT

      { 'result' => walked, 'head' => head, 'log' => log }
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
      return if seen
      replaced = walk && Reproduction.doc_id(id, Reproduction::WALK)
      return if site.docs(key, 'reproduction').any? { it['id'] != replaced && it.dig('data', 'finding') == id && it.dig('data', 'verdict') == 'reproduced' }

      raise Refused, "#{id}: proven needs a reproduction with verdict reproduced (walk the steps and record it with --walked seen); none exists"
    end

    def record_walk(site, key, id, finding, data, walk)
      steps = data.fetch('reproduction_steps') { finding['reproduction_steps'] }
      raise Refused, "#{id} has no reproduction steps to walk; give --steps-file" if steps.to_s.strip.empty?

      docs = walk_docs(site, key, id, walk, walk_head(site, key, id, finding, walk['head']))
      kept = docs.keys.map { it.split('/', 2).last }
      previous = site.doc(key, 'reproduction', Reproduction.doc_id(id, Reproduction::WALK))
      old = Array(previous&.dig('data', 'runs')).flat_map { Array(it['screenshots']) } + Array(finding.dig('steps_walk', 'screenshots')).map { it.split('/', 2).last }
      deletes = (old.uniq - kept).select { site.doc(key, 'walk', it) }.map { { 'op' => 'delete', 'collection' => 'walk', 'id' => it } }
      sets = docs.map { |path, doc| path.split('/', 2).then { |collection, doc_id| { 'op' => 'set', 'collection' => collection, 'id' => doc_id, 'data' => doc } } }
      [finding.key?('steps_walk') ? data.merge('steps_walk' => nil) : data, sets + deletes]
    end

    def walk_docs(site, key, id, walk, head)
      seen = walk['result'] == 'seen'
      app = site.doc(key, 'review', 'meta')&.dig('data', 'pr', 'review_app', 'url').to_s
      run = { 'label' => 'review app', 'expected' => 'pass', 'result' => seen ? 'fail' : 'pass' }.merge(walk['log'] ? { 'log' => walk['log'] } : { 'screenshots' => walk['shots'] })
      run['url'] = app if app.start_with?('https://')
      entry = { 'name' => Reproduction::WALK, 'title' => 'Walked the reproduction steps on the review app',
                'verdict' => seen ? 'reproduced' : 'not_reproduced', 'head' => head, 'runs' => [run] }
      Reproduction.docs(id, entry)
    rescue Reproduction::Invalid => e
      raise Refused, e.message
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
