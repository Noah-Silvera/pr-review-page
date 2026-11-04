require 'json'
require_relative 'commands'
require_relative 'run_file'
require_relative 'site'

module GenerateReviewArtifact
  module ReproUpload
    Refused = Commands::Refused

    VERDICTS = %w[reproduced not_reproduced could_not_check not_attempted].freeze
    QUALIFIERS = %w[introduced pre_existing unknown].freeze
    LEVELS = %w[request system unit].freeze

    module_function

    def call(site, key, dir)
      files = Dir.glob(File.join(dir, 'repro', '*.json')).sort
      raise Refused, "no repro records in #{dir}/repro" if files.empty?

      records = files.map { [File.basename(it, '.json'), JSON.parse(File.read(it))] }
      errors = records.flat_map { |id, record| problems(site, key, id, record) }
      raise Refused, errors.join("\n") if errors.any?

      records.each do |id, record|
        write(site, key, id, RunFile.site_record(record, repo_url: "https://github.com/#{key.split('/')[0, 2].join('/')}"))
        detail = record['verdict'] == 'not_attempted' ? record['reason'] : "#{record['qualifier']}, #{record['level']}"
        puts "repro/#{id}: #{record['verdict']} (#{detail})"
      end
      puts "#{site.page_base}/r/#{key}/"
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

    def write(site, key, id, record)
      Commands::MAX_TRIES.times do
        current = site.doc(key, 'repro', id)
        begin
          return site.write(key, [{ 'op' => 'set', 'collection' => 'repro', 'id' => id, 'data' => record, 'if_version' => current ? current['version'] : 0 }])
        rescue Site::Error => e
          raise unless e.code == 'version_conflict'
        end
      end
      raise Refused, "repro/#{id} kept changing (#{Commands::MAX_TRIES} tries); run it again"
    end
  end
end
