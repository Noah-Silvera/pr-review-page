require 'time'

module GenerateReviewArtifact
  module Reproduction
    VERDICTS = %w[reproduced not_reproduced could_not_check not_attempted].freeze
    RAN = %w[reproduced not_reproduced].freeze
    RESULTS = %w[pass fail error].freeze
    EXPECTED = %w[pass fail].freeze
    NAME = /\A[a-z0-9][a-z0-9-]{0,39}\z/
    SHA = /\A[0-9a-f]{7,40}\z/
    TEXT_FIELDS = %w[title summary reason command comment].freeze
    IMAGE_TYPES = { '.jpg' => 'jpeg', '.jpeg' => 'jpeg', '.webp' => 'webp', '.png' => 'png' }.freeze
    MAX_IMAGE = 800 * 1024
    WALK = 'walk'.freeze
    RUNNER = 'runner'.freeze
    FIX_RESULTS = %w[fixed partly not_fixed cant_tell].freeze
    RUNNER_RUNS = { 'subject' => 'the commit under test', 'parent' => 'its parent', 'base' => 'the PR base', 'head' => 'the PR head',
                    'unchanged' => 'with the code kept', 'sensitive' => 'with the mechanism removed too' }.freeze
    RUNNER_STATUS = { 'passed' => 'pass', 'failed' => 'fail', 'error' => 'error' }.freeze
    RUNNER_MOVED = %w[finding verdict reason spec_text display_command at].freeze

    class Invalid < StandardError; end

    module_function

    def problems(list, where)
      return ["#{where} must be a list"] unless list.is_a?(Array)

      names = list.filter_map { it['name'] if it.is_a?(Hash) }
      errors = list.each_with_index.flat_map { |entry, index| entry_problems(entry, "#{where}[#{index}]") }
      errors << "#{where} names must be unique" unless names.uniq.size == names.size
      errors
    end

    def entry_problems(entry, where)
      return ["#{where} must be an object"] unless entry.is_a?(Hash)

      errors = []
      errors << "#{where}.name must match #{NAME.source}" unless entry['name'].is_a?(String) && entry['name'].match?(NAME)
      errors << "#{where}.title is required" unless text?(entry['title'])
      errors << "#{where}.verdict #{entry['verdict'].inspect} not in #{VERDICTS.join('|')}" unless VERDICTS.include?(entry['verdict'])
      errors << "#{where}.reason is required when the verdict is #{entry['verdict']}" if %w[not_attempted could_not_check].include?(entry['verdict']) && !text?(entry['reason'])
      (TEXT_FIELDS - %w[title]).each { |key| errors << "#{where}.#{key} must be a string" if entry.key?(key) && !entry[key].is_a?(String) }
      errors << "#{where}.head must be a commit sha" if entry.key?('head') && !entry['head'].to_s.match?(SHA)
      errors.concat(files_problems(entry['files'], "#{where}.files")) if entry.key?('files')
      errors.concat(links_problems(entry['links'], "#{where}.links")) if entry.key?('links')
      errors << "#{where}.runner must be an object" if entry.key?('runner') && !entry['runner'].is_a?(Hash)
      errors << "#{where}.name runner is the built-in runner's; give the reproduction another name" if entry['name'] == RUNNER && !entry['runner'].is_a?(Hash)
      runs = entry['runs']
      if entry.key?('runs') && !runs.is_a?(Array)
        errors << "#{where}.runs must be a list"
      else
        Array(runs).each_with_index { |run, index| errors.concat(run_problems(run, "#{where}.runs[#{index}]")) }
      end
      errors << "#{where}.runs needs at least one run when the verdict is #{entry['verdict']}" if RAN.include?(entry['verdict']) && Array(runs).empty?
      errors
    end

    def run_problems(run, where)
      return ["#{where} must be an object"] unless run.is_a?(Hash)

      errors = []
      errors << "#{where}.label is required" unless text?(run['label'])
      errors << "#{where}.result #{run['result'].inspect} not in #{RESULTS.join('|')}" unless RESULTS.include?(run['result'])
      errors << "#{where}.expected #{run['expected'].inspect} not in #{EXPECTED.join('|')}" if run.key?('expected') && !EXPECTED.include?(run['expected'])
      errors << "#{where}.commit must be a commit sha" if run.key?('commit') && !run['commit'].to_s.match?(SHA)
      errors << "#{where}.url must start with https://" if run.key?('url') && !run['url'].to_s.start_with?('https://')
      errors << "#{where} has both a commit and a url; give one target" if run.key?('commit') && run.key?('url')
      %w[note log].each { |key| errors << "#{where}.#{key} must be a string" if run.key?(key) && !run[key].is_a?(String) }
      shots = run['screenshots']
      errors << "#{where}.screenshots must be a list of image paths" if run.key?('screenshots') && !(shots.is_a?(Array) && shots.all? { it.is_a?(String) && IMAGE_TYPES.key?(File.extname(it).downcase) })
      errors
    end

    def files_problems(files, where)
      return ["#{where} must be a list"] unless files.is_a?(Array)

      files.each_with_index.flat_map do |file, index|
        next ["#{where}[#{index}] must be an object"] unless file.is_a?(Hash)

        [("#{where}[#{index}].path is required" unless text?(file['path'])), ("#{where}[#{index}].text must be a string" unless file['text'].is_a?(String))].compact
      end
    end

    def links_problems(links, where)
      return ["#{where} must be a list"] unless links.is_a?(Array)

      links.each_with_index.flat_map do |link, index|
        next ["#{where}[#{index}] must be an object"] unless link.is_a?(Hash)

        [("#{where}[#{index}].label is required" unless text?(link['label'])), ("#{where}[#{index}].url must start with https://" unless link['url'].to_s.start_with?('https://'))].compact
      end
    end

    def ran?(entry) = entry.is_a?(Hash) && RAN.include?(entry['verdict'])

    def reproduced?(entry) = entry.is_a?(Hash) && entry['verdict'] == 'reproduced'

    def absolute(list, dir)
      Array(list).map do |entry|
        next entry unless entry.is_a?(Hash) && entry['runs'].is_a?(Array)

        entry.merge('runs' => entry['runs'].map { |run| run.is_a?(Hash) && run['screenshots'].is_a?(Array) ? run.merge('screenshots' => run['screenshots'].map { File.expand_path(it, dir) }) : run })
      end
    end

    def concat(lists)
      taken = []
      lists.flat_map { Array(it) }.map do |entry|
        next entry unless entry.is_a?(Hash) && entry['name'].is_a?(String)

        name = entry['name']
        name = (2..).lazy.map { |n| "#{entry['name'][0, 36]}-#{n}" }.find { !taken.include?(it) } if taken.include?(name)
        taken << name
        entry.merge('name' => name)
      end
    end

    def doc_id(finding_id, name) = "#{finding_id}-#{name}"

    def from_runner(record, fix: nil, repo: nil)
      path = Array(record['spec_paths']).first
      removal = record['mode_kind'] == 'removal'
      runs = RUNNER_RUNS.filter_map do |key, label|
        runner_run(record.dig('runs', key), removal && key == 'subject' ? 'with the code removed' : label, removal ? nil : record.dig('expect', key))
      end
      { 'name' => RUNNER, 'title' => Array(record['published']).last&.dig('title') || path || 'Not attempted by the runner',
        'verdict' => record['verdict'], 'reason' => runner_reason(record), 'command' => record['display_command'],
        'files' => (path && record['spec_text'].is_a?(String) ? [{ 'path' => path, 'text' => record['spec_text'] }] : nil),
        'head' => (record['pr_head'] if record['pr_head'].to_s.match?(SHA)), 'runs' => (runs unless runs.empty?),
        'links' => runner_links(record, repo), 'fix' => runner_fix(fix), 'runner' => runner_object(record) }.compact
    end

    def runner_record(entry)
      return nil unless entry.is_a?(Hash) && entry['name'] == RUNNER

      (entry['runner'] || {}).merge({ 'finding' => entry['finding'], 'verdict' => entry['verdict'], 'reason' => entry['reason'],
                                      'spec_text' => Array(entry['files']).first&.dig('text'), 'display_command' => entry['command'], 'at' => entry['at'] }.compact)
    end

    def runner_records(entries) = Array(entries).filter_map { runner_record(it) }.to_h { [it['finding'], it] }

    def runner_doc(finding_id, record, repo:, fix: nil, kept: nil, at: Time.now.utc.iso8601)
      entry = from_runner(record, fix:, repo:)
      fixes = (kept&.dig('fix') || {}).merge(entry['fix'] || {})
      docs(finding_id, fixes.empty? ? entry : entry.merge('fix' => fixes), at:).fetch("reproduction/#{doc_id(finding_id, RUNNER)}")
    end

    def runner_run(run, label, expect)
      return nil unless run.is_a?(Hash) && RUNNER_STATUS.key?(run['status'])

      note = run['reason'] || Array(run['failures']).filter_map { it['message'].to_s.strip if it.is_a?(Hash) }.reject(&:empty?).first(3).join("\n\n")
      { 'label' => label, 'commit' => (run['commit'] if run['commit'].to_s.match?(SHA)), 'expected' => ('pass' if EXPECTED.include?(expect)),
        'result' => RUNNER_STATUS[run['status']], 'note' => (note unless note.to_s.empty?), 'log' => (run['tail'] unless run['tail'].to_s.empty?) }.compact
    end

    def runner_reason(record)
      case record['verdict']
      when 'not_attempted' then record['reason'].to_s.strip.empty? ? 'no reason recorded' : record['reason']
      when 'could_not_check'
        [record['reason'], *Array(record['runs']&.values).filter_map { it['reason'] if it.is_a?(Hash) }].find { text?(it) } || 'the runner could not run'
      end
    end

    def runner_links(record, repo)
      return nil unless repo

      links = Array(record['published']).filter_map do |entry|
        next unless entry.is_a?(Hash) && entry['sha'].to_s.match?(SHA)

        { 'label' => "Published on #{entry['branch'] || 'a branch'}", 'url' => "https://github.com/#{repo}/commit/#{entry['sha']}" }
      end
      links unless links.empty?
    end

    def runner_fix(fix)
      checks = fix.is_a?(Hash) && fix['checks'].is_a?(Hash) ? fix['checks'] : {}
      results = checks.select { |head, check| head.match?(SHA) && check.is_a?(Hash) && FIX_RESULTS.include?(check['result']) }
                      .transform_values { { 'result' => it['result'], 'at' => it['at'], 'note' => it['reason'] }.compact }
      results unless results.empty?
    end

    def runner_object(record)
      rest = record.except(*RUNNER_MOVED)
      rest = rest.merge('runs' => rest['runs'].transform_values { it.is_a?(Hash) ? it.except('json', 'tail') : it }) if rest['runs'].is_a?(Hash)
      rest
    end

    def fix_result(list, head)
      results = Array(list).filter_map { it.is_a?(Hash) ? it.dig('fix', head, 'result') : nil }
      return nil if results.empty?

      decisive = results.uniq - ['cant_tell']
      return 'cant_tell' if decisive.empty?

      decisive.size == 1 ? decisive.first : 'partly'
    end

    def docs(finding_id, entry, at: Time.now.utc.iso8601)
      id = doc_id(finding_id, entry['name'])
      shots = {}
      runs = Array(entry['runs']).each_with_index.map do |run, index|
        next run unless run['screenshots']

        names = run['screenshots'].each_with_index.map do |path, k|
          name = "#{id}-#{index + 1}-#{k + 1}"
          shots[name] = { 'finding' => finding_id, 'reproduction' => id, 'n' => k + 1, 'data_url' => image(path) }
          name
        end
        run.merge('screenshots' => names)
      end
      record = entry.merge('finding' => finding_id, 'at' => at).merge(entry.key?('runs') ? { 'runs' => runs } : {})
      { "reproduction/#{id}" => record, **shots.transform_keys { "walk/#{it}" } }
    end

    def image(path)
      type = IMAGE_TYPES[File.extname(path).downcase] || raise(Invalid, "#{path}: a screenshot is a #{IMAGE_TYPES.keys.join(', ')} file")
      raise Invalid, "no such file: #{path}" unless File.file?(path)
      raise Invalid, "#{path} is #{File.size(path) / 1024} KB, over the #{MAX_IMAGE / 1024} KB limit; take the screenshot as JPEG" if File.size(path) > MAX_IMAGE

      "data:image/#{type};base64,#{[File.binread(path)].pack('m0')}"
    end

    def leak_entries(finding_id, list)
      Array(list).flat_map do |entry|
        where = "#{finding_id} reproductions #{entry['name']}"
        TEXT_FIELDS.map { ["#{where} #{it}", entry[it]] } +
          Array(entry['files']).map { ["#{where} file #{it['path']}", it['text']] } +
          Array(entry['runs']).flat_map { |run| %w[label note log].map { ["#{where} run #{run['label']} #{it}", run[it]] } }
      end
    end

    def text?(value) = value.is_a?(String) && !value.strip.empty?
  end
end
