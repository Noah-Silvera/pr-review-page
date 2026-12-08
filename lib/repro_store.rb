require 'json'
require 'fileutils'
require 'time'
require 'digest'
require_relative 'commands'
require_relative 'repro_config'
require_relative 'repro_judge'

module GenerateReviewArtifact
  module ReproStore
    Refused = Commands::Refused
    ID = /\A[a-z0-9-]+\z/
    RESERVED_ENDINGS = %w[-without -breaks -copy].freeze
    PATCHES = { without_patch: 'without.patch', breaks_patch: 'breaks.patch' }.freeze

    module_function

    def root(state) = File.join(state.dir, 'repro')

    def item(state, id) = File.join(root(state), id)

    def record_path(state, id) = File.join(root(state), "#{id}.json")

    def fix_path(state, id) = File.join(item(state, id), 'fix.json')

    def check_id!(id)
      raise Refused, "finding id #{id.inspect} must match [a-z0-9-]+" unless id.to_s.match?(ID)
      raise Refused, "finding id #{id.inspect} may not end in #{RESERVED_ENDINGS.join(', ')}" if RESERVED_ENDINGS.any? { id.end_with?(it) }
    end

    def check_spec_path!(path)
      parts = path.to_s.split('/')
      return unless path.to_s.empty? || path.start_with?('/') || parts.include?('..') || parts.include?('.')

      raise Refused, "--path must be a path relative to the repository root without '..': #{path.inspect}"
    end

    def meta(state, id)
      file = File.join(item(state, id), 'meta.json')
      File.file?(file) ? JSON.parse(File.read(file)) : nil
    end

    def spec_file(state, id) = Dir.glob(File.join(item(state, id), 'spec*')).first

    def patch_file(state, id, name)
      file = File.join(item(state, id), PATCHES.fetch(name))
      File.file?(file) ? file : nil
    end

    def create(state, id, options)
      check_id!(id)
      raise Refused, "reproduction #{id} exists; change it with repro edit" if meta(state, id)
      raise ReproUsage, 'repro new needs --path and --file' unless options[:spec_path] && options[:spec_file]

      save(state, id, options, {})
    end

    def edit(state, id, options)
      check_id!(id)
      current = meta(state, id) || raise(Refused, "no reproduction #{id} on #{state.key}; create it with repro new")
      save(state, id, options, current)
    end

    def save(state, id, options, current)
      spec_path = options[:spec_path] || current['spec_path']
      check_spec_path!(spec_path)
      check_removal_options!(state, id, options)
      texts = options.slice(:spec_file, :claim_file, *PATCHES.keys).transform_values { read_input(it) }
      check_patch!(texts[:without_patch], spec_path, 'without') if texts[:without_patch]
      check_patch!(texts[:breaks_patch], spec_path, 'breaks') if texts[:breaks_patch]
      raise Refused, '--claim-file is empty' if texts.key?(:claim_file) && texts[:claim_file].strip.empty?
      raise Refused, '--file is empty' if texts.key?(:spec_file) && texts[:spec_file].strip.empty?
      command = options[:command] ? parse_command(options[:command]) : current['command']
      check_title!(options[:title]) if options[:title]

      FileUtils.mkdir_p(item(state, id))
      store_spec(state, id, spec_path, texts[:spec_file])
      PATCHES.each { |name, file| File.write(File.join(item(state, id), file), texts[name]) if texts[name] }
      data = { 'finding' => id, 'spec_path' => spec_path, 'claim' => texts[:claim_file]&.strip || current['claim'],
               'removal_title' => options[:removal_title] || current['removal_title'], 'breaks_title' => options[:breaks_title] || current['breaks_title'] }
      title = options[:title]&.strip || current['title']
      data['title'] = title if title
      data['command'] = command if command
      File.write(File.join(item(state, id), 'meta.json'), JSON.pretty_generate(data))
      puts "#{id}: #{spec_path} saved under #{item(state, id)}"
    end

    def write_title(state, id, title)
      current = meta(state, id) || raise(Refused, "no reproduction #{id} on #{state.key}; create it with repro new")
      File.write(File.join(item(state, id), 'meta.json'), JSON.pretty_generate(current.merge('title' => title)))
    end

    def parse_command(text)
      argv = begin
        JSON.parse(text)
      rescue JSON::ParserError
        nil
      end
      raise Refused, "--command must be a JSON list of strings, such as [\"sh\", \"{path}\"]: #{text}" unless argv.is_a?(Array) && argv.any? && argv.all?(String)

      argv
    end

    def check_title!(title)
      raise Refused, '--title is empty' if title.strip.empty?
      raise Refused, "--title is #{title.strip.length} characters (max 72)" if title.strip.length > 72
    end

    def check_removal_options!(state, id, options)
      has_without = options[:without_patch] || patch_file(state, id, :without_patch)
      raise Refused, '--removal-title needs a --without-patch' if options[:removal_title] && !has_without
      raise Refused, '--breaks-patch needs a without patch first (--without-patch)' if options[:breaks_patch] && !has_without
      raise Refused, '--breaks-title needs a --breaks-patch' if options[:breaks_title] && !(options[:breaks_patch] || patch_file(state, id, :breaks_patch))
    end

    def read_input(path)
      File.read(path)
    rescue SystemCallError => e
      raise Refused, "cannot read #{path}: #{e.message}"
    end

    def check_patch!(text, spec_path, kind)
      raise Refused, "the #{kind} patch is empty" if text.strip.empty?
      raise Refused, "the #{kind} patch may only modify or delete files, not add them" if text.match?(/^new file mode|^--- \/dev\/null/)
      raise Refused, "the #{kind} patch touches the spec file #{spec_path}" if paths_of(text).include?(spec_path)
    end

    def paths_of(patch) = patch.scan(%r{^diff --git a/(.+?) b/(.+)$}).map(&:last).uniq

    def store_spec(state, id, spec_path, text)
      target = File.join(item(state, id), "spec#{File.extname(spec_path)}")
      old = spec_file(state, id)
      File.rename(old, target) if old && old != target && text.nil?
      File.write(target, text) if text
      FileUtils.rm_f(old) if old && old != target && text
    end

    def list(state)
      ids = (Dir.glob('*/meta.json', base: root(state)).map { File.dirname(it) } + Dir.glob('*.json', base: root(state)).map { File.basename(it, '.json') }).uniq.sort
      ids.each do |id|
        record = load_record(state, id)
        puts "#{id}  #{meta(state, id)&.fetch('spec_path') || '-'}  #{record ? record['verdict'] : 'not run'}"
      end
    end

    def published(state)
      ids = Dir.glob('*.json', base: root(state)).map { File.basename(it, '.json') }.sort
      ids.flat_map { |id| Array(load_record(state, id)&.fetch('published', nil)).map { |entry| [id, entry] } }
    end

    def spec_digest(record) = Digest::SHA256.hexdigest(record['spec_text'].to_s)

    def published_for(record)
      Array(record['published']).select do |entry|
        next false unless entry['subject'] == record['subject']

        next entry['spec_digest'] == spec_digest(record) if entry['spec_digest']

        Array(entry['files']).empty? || (Array(entry['files']) & Array(record['spec_paths'])).any?
      end
    end

    def load_record(state, id)
      file = record_path(state, id)
      File.file?(file) ? JSON.parse(File.read(file)) : nil
    end

    def write_record(state, id, record)
      earlier = load_record(state, id)&.dig('published')
      record = record.merge('published' => earlier) if earlier && !record.key?('published')
      FileUtils.mkdir_p(root(state))
      tmp = File.join(root(state), ".#{id}.json.#{Process.pid}.#{rand(1_000_000)}")
      File.write(tmp, "#{JSON.pretty_generate(record)}\n")
      File.rename(tmp, record_path(state, id))
      record_path(state, id)
    end

    def load_fix(state, id)
      file = fix_path(state, id)
      File.file?(file) ? JSON.parse(File.read(file)) : nil
    end

    def write_fix(state, id, fix)
      FileUtils.mkdir_p(item(state, id))
      tmp = File.join(item(state, id), ".fix.json.#{Process.pid}.#{rand(1_000_000)}")
      File.write(tmp, "#{JSON.pretty_generate(fix)}\n")
      File.rename(tmp, fix_path(state, id))
      fix_path(state, id)
    end

    def adopt_runs(state, id, record)
      from = File.join(item(state, id), 'fix-runs', record['subject'])
      to = File.join(item(state, id), 'runs')
      FileUtils.rm_rf(to)
      File.rename(from, to)
      record.merge('runs' => record['runs'].transform_values { |run| run && run['json'] ? run.merge('json' => run['json'].sub(from, to)) : run })
    end

    def add_fix_check(state, id, record, head, run)
      was = { 'sha' => record['subject'], 'spec_digest' => Digest::SHA256.hexdigest(record['spec_text'].to_s), 'run' => record.dig('runs', 'subject') }
      check = { 'run' => run }.merge(ReproJudge.fix(was: was['run'], now: run)).merge('at' => Time.now.utc.iso8601)
      checks = (load_fix(state, id) || {}).fetch('checks', {}).merge(head => check)
      [check, write_fix(state, id, { 'was' => was, 'checks' => checks })]
    end

    def skip(state, id, reason)
      check_id!(id)
      raise Refused, '--reason is required' if reason.to_s.strip.empty?

      write_record(state, id, { 'finding' => id, 'verdict' => 'not_attempted', 'reason' => reason.strip, 'at' => Time.now.utc.iso8601 })
      puts "#{id}: not_attempted (#{reason.strip})"
    end
  end
end
