require 'json'
require_relative 'commands'
require_relative 'registry'
require_relative 'repo_config'
require_relative 'repro_moved'
require_relative 'repro_publisher'
require_relative 'repro_store'
require_relative 'reproduction'
require_relative 'run_file'
require_relative 'site'
require_relative 'state'

module GenerateReviewArtifact
  module ReproUpload
    Refused = Commands::Refused

    VERDICTS = %w[reproduced not_reproduced could_not_check not_attempted].freeze
    QUALIFIERS = %w[introduced pre_existing unknown].freeze
    LEVELS = %w[request system unit].freeze

    module_function

    def call(site, key, dir, publisher: nil)
      files = Dir.glob(File.join(dir, 'repro', '*.json')).sort
      raise Refused, "no repro records in #{dir}/repro" if files.empty?

      records = files.map { [File.basename(it, '.json'), JSON.parse(File.read(it))] }
      errors = records.flat_map { |id, record| problems(site, key, id, record) }
      raise Refused, errors.join("\n") if errors.any?

      unpublished = auto_publish(site, key, records, publisher)
      records.each do |id, record|
        fix_file = File.join(dir, 'repro', id, 'fix.json')
        fix = File.file?(fix_file) ? JSON.parse(File.read(fix_file)) : nil
        write(site, key, id, RunFile.site_record(record, repo_url: "https://github.com/#{key.split('/')[0, 2].join('/')}"), fix)
        detail = record['verdict'] == 'not_attempted' ? record['reason'] : "#{record['qualifier']}, #{record['level']}"
        puts "reproduction/#{Reproduction.doc_id(id, Reproduction::RUNNER)}: #{record['verdict']} (#{detail})"
      end
      puts "#{site.page_base}/r/#{key}/"
      raise Refused, unpublished.join("\n") if unpublished.any?
    end

    def auto_publish(site, key, records, publisher)
      repo = key.split('/')[0, 2].join('/')
      state = State.new(key)
      return [] unless RepoConfig.new(repo, checkout: state.checkout_dir || Dir.pwd).value('repro.publish.auto')

      publisher ||= Registry.repro_publisher || ReproPublisher.new(repo)
      number = key.split('/').last
      records.each_with_object([]) do |entry, unpublished|
        id, record = entry
        next unless auto_publishable?(record)

        record, publish = ReproMoved.call(state, id, record, repo)
        entry[1] = record
        next unless publish && auto_publishable?(record)

        title_for(site, key, state, id)
        preview = publisher.preview(number, id)
        entry[1] = publisher.publish(number, id, preview['sha'])
        published = entry[1]['published'].last
        puts "repro/#{id}: published #{published['branch']} #{published['sha'].to_s[0, 10]}"
      rescue ReproPublisherError, ReproUsage, Refused => e
        unpublished << "repro/#{id}: not published: #{e.message}"
      end
    end

    def auto_publishable?(record)
      record['subject'] && record['verdict'] == 'reproduced' && (record['mode_kind'] != 'removal' || record['sensitivity'] == 'shown') &&
        ReproStore.published_for(record).empty?
    end

    def title_for(site, key, state, id)
      return unless ReproStore.meta(state, id)&.dig('title').to_s.strip.empty?

      subject = site.doc(key, 'findings', id)&.dig('data', 'subject').to_s.strip
      raise Refused, "no title: repro edit #{key} #{id} --title \"...\"" if subject.empty? || subject.length > ReproPublisher::TITLE_MAX

      ReproStore.write_title(state, id, subject)
    end

    def problems(site, key, id, record)
      errors = []
      errors << "#{id}: finding #{record['finding'].inspect} must equal the file name" unless record['finding'] == id
      errors << "#{id}: finding must match [a-z0-9-]+" unless id.match?(/\A[a-z0-9-]+\z/)
      errors << "#{id}: verdict #{record['verdict'].inspect} not in #{VERDICTS.join('|')}" unless VERDICTS.include?(record['verdict'])
      if record['verdict'] == 'not_attempted'
        errors << "#{id}: reason is required for not_attempted" if record['reason'].to_s.strip.empty?
      else
        errors.concat(run_problems(id, record))
      end
      errors << "#{id}: no such finding on #{key}" unless site.doc(key, 'findings', id)
      errors
    end

    def run_problems(id, record)
      errors = []
      errors << "#{id}: qualifier #{record['qualifier'].inspect} not in #{QUALIFIERS.join('|')}" unless QUALIFIERS.include?(record['qualifier'])
      errors << "#{id}: level #{record['level'].inspect} not in #{LEVELS.join('|')}" unless LEVELS.include?(record['level'])
      errors << "#{id}: spec_text is required" if record['spec_text'].to_s.strip.empty?
      errors << "#{id}: runs must be an object with a subject or x run" unless record['runs'].is_a?(Hash) && (record['runs'].key?('subject') || record['runs'].key?('x'))
      errors
    end

    def write(site, key, id, record, fix)
      doc_id = Reproduction.doc_id(id, Reproduction::RUNNER)
      Commands::MAX_TRIES.times do
        current = site.doc(key, 'reproduction', doc_id)
        old = site.doc(key, 'repro', id)
        data = Reproduction.runner_doc(id, record, repo: key.split('/')[0, 2].join('/'), fix:, kept: current&.dig('data'), at: record['at'] || Time.now.utc.iso8601)
        ops = [{ 'op' => 'set', 'collection' => 'reproduction', 'id' => doc_id, 'data' => data, 'if_version' => current ? current['version'] : 0 }]
        ops << { 'op' => 'delete', 'collection' => 'repro', 'id' => id, 'if_version' => old['version'] } if old
        begin
          return site.write(key, ops)
        rescue Site::Error => e
          raise unless e.code == 'version_conflict'
        end
      end
      raise Refused, "reproduction/#{doc_id} kept changing (#{Commands::MAX_TRIES} tries); run it again"
    end
  end
end
