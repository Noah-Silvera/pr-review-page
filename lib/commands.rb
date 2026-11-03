require 'json'
require 'time'
require 'fileutils'
require 'tmpdir'
require_relative 'store'
require_relative 'sync'
require_relative 'site'
require_relative 'schema'
require_relative 'local_terms'
require_relative 'run_file'

module GenerateReviewArtifact
  module Commands
    class Refused < StandardError; end

    PAGE_DIR = File.expand_path('page', __dir__)
    DUMPED = %w[review findings gh github assess gh_reply repro].freeze
    MAX_TRIES = 3
    VERDICTS = ['addressed', 'partly', 'pushed back: sound', 'pushed back: unsound', 'asks you a question', 'untouched', "outdated, can't tell"].freeze
    REPRO_VERDICTS = %w[reproduced not_reproduced could_not_check not_attempted].freeze
    REPRO_QUALIFIERS = %w[introduced pre_existing unknown].freeze
    REPRO_LEVELS = %w[request system unit].freeze
    SPECS = ['red→green', 'still red', 'not run', 'n/a'].freeze
    STACKS = %w[up static static_after_wait].freeze
    STATIC_REASONS = { 'up' => nil, 'static' => 'replies only, no new code', 'static_after_wait' => 'the stack was busy for over an hour' }.freeze
    COUNT_KEYS = { 'addressed' => 'addressed', 'partly' => 'partly', 'pushed back: sound' => 'pushed_back', 'pushed back: unsound' => 'pushed_back',
                   'asks you a question' => 'question', 'untouched' => 'untouched', "outdated, can't tell" => 'outdated' }.freeze

    module_function

    def render_page(data)
      shim = File.read(File.join(PAGE_DIR, 'site-shim.js'))
      vendor = Dir[File.join(PAGE_DIR, 'vendor', '*.js')].sort.map { "<script>#{File.read(it)}</script>" }.join("\n")
      File.read(File.join(PAGE_DIR, 'index.html'))
          .sub(%r{<title>.*?</title>}) { "<title>PR ##{data['pr']['number']} Review</title>" }
          .sub('<!-- vendor -->') { vendor }
          .sub('<!-- site-shim -->') { "<script>#{shim}</script>" }
    end

    def write_docs(out, docs, versions = {})
      writes = docs.map do |key, data|
        collection, doc_id = key.split('/', 2)
        path = File.expand_path(File.join(out, 'db', collection, "#{doc_id}.json"))
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, JSON.pretty_generate(data))
        entry = { 'op' => 'set', 'collection' => collection, 'doc_id' => doc_id, 'file_path' => path, 'data' => data }
        versions[key] ? entry.merge('if_version' => versions[key]) : entry
      end
      File.write(File.join(out, 'writes.json'), JSON.pretty_generate(writes))
      writes.size
    end

    def key_for(data) = "#{data['pr']['repo']}/#{data['pr']['number']}"

    def publish(site, dir, github:, replace: false, sync: true, repro_publish: !ReproPublisher.configured.nil?)
      build = File.join(dir, 'build')
      files = %w[index.html review-data.json].to_h { [it, File.read(File.join(build, it))] }
      key = key_for(JSON.parse(files['review-data.json']))
      eager = site.settings.fetch('repro_eager')
      exists = site.page?(key)
      raise Refused, "page exists: #{site.page_base}/r/#{key}/" if exists && !replace
      raise Refused, 'no page to replace' if replace && !exists

      writes = JSON.parse(File.read(File.join(build, 'writes.json')))
      site.put_page(key, files, replace:)
      ops = writes.map do |entry|
        data = entry.key?('data') ? entry['data'] : JSON.parse(File.read(entry['file_path']))
        data = data.merge('repro_publish' => true) if repro_publish && entry['collection'] == 'review' && entry['doc_id'] == 'meta'
        data = data.merge('repro' => eager) if entry['collection'] == 'review' && entry['doc_id'] == 'meta'
        { 'op' => 'create', 'collection' => entry['collection'], 'id' => entry['doc_id'], 'data' => data }
      end
      ops = replace_ops(site, key, ops) if replace
      site.write(key, ops) if ops.any?
      site_sync(site, key, github:) if sync
      url = "#{site.page_base}/r/#{key}/"
      File.write(File.join(dir, 'url'), url)
      puts url
    end

    def replace_ops(site, key, ops)
      meta, others = ops.partition { it['collection'] == 'review' && it['id'] == 'meta' }
      replace_meta(site, key, meta.first) if meta.any?
      existing = site.docs(key).map { "#{it['collection']}/#{it['id']}" }
      others.reject { existing.include?("#{it['collection']}/#{it['id']}") }
    end

    def replace_meta(site, key, op)
      MAX_TRIES.times do
        current = site.doc(key, 'review', 'meta')
        begin
          return site.write(key, [op.merge('op' => 'set', 'data' => keep_repro(op['data'], current), 'if_version' => current ? current['version'] : 0)])
        rescue Site::Error => e
          raise unless e.code == 'version_conflict'
        end
      end
      raise Refused, "review/meta kept changing under the replace (#{MAX_TRIES} tries); run it again"
    end

    def keep_repro(data, current)
      kept = data.except('repro')
      current && current['data'].key?('repro') ? kept.merge('repro' => current['data']['repro']) : kept
    end

    def settings(site, verb, key = nil, value = nil)
      doc = site.settings_doc
      current = doc.fetch('settings')
      raise Refused, "unknown setting #{key}" if key && !current.key?(key)
      return current.map { "#{it[0]}: #{setting_text(it[1])}" }.join("\n") if verb == 'get' && key.nil?
      return setting_text(current.fetch(key)) if verb == 'get'

      site.put_settings(current.merge(key => setting_value(current.fetch(key), value)), doc.fetch('version'))
      "#{key}: #{value}"
    end

    def setting_text(value) = { true => 'yes', false => 'no' }.fetch(value, value.to_s)

    def setting_value(current, text)
      if [true, false].include?(current)
        { 'yes' => true, 'true' => true, 'no' => false, 'false' => false }.fetch(text) { raise Refused, "#{text} is not yes or no" }
      else
        Integer(text, exception: false) || raise(Refused, "#{text} is not a whole number")
      end
    end

    def dump(site, key, dir)
      docs = site.docs(key).select { DUMPED.include?(it['collection']) }
      raise Refused, "no review/meta on #{key}; publish the page first" unless docs.any? { it['collection'] == 'review' && it['id'] == 'meta' }

      docs.each_with_object({}) do |doc, versions|
        path = File.join(dir, doc['collection'], "#{doc['id']}.json")
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, JSON.generate(doc['data']))
        versions["#{doc['collection']}/#{doc['id']}"] = doc['version']
      end.tap { File.write(File.join(dir, 'versions.json'), JSON.generate(it)) }
    end

    def site_sync(site, key, github:, apply: nil, confirm: nil, out: nil)
      MAX_TRIES.times do
        Dir.mktmpdir('review-sync') do |dir|
          versions = dump(site, key, dir)
          store = Store.load(dir)
          result = Sync.new(store, github.call(store.meta.dig('pr', 'repo').to_s)).run(apply:, confirm:)
          if out
            FileUtils.mkdir_p(out)
            File.write(File.join(out, 'plan.json'), JSON.pretty_generate(result['plan']))
          end
          ops = result['docs'].map do |path, data|
            collection, id = path.split('/', 2)
            { 'op' => 'set', 'collection' => collection, 'id' => id, 'data' => data, 'if_version' => versions.fetch(path, 0) }
          end
          begin
            site.write(key, ops)
          rescue Site::Error => e
            raise unless e.code == 'version_conflict'
            raise Refused, "the page changed after GitHub was updated; not re-running the apply. Run sync again without --apply to record it. #{result['report']}" if apply && result['report'].match?(/^applied /)

            next
          end
          puts result['report']
          puts "#{ops.size} docs written to the site"
          return result
        end
      end
      raise Refused, "the page kept changing under the sync (#{MAX_TRIES} tries); run it again"
    end

    def round(site, dir, number:, stack:, assess:, findings: nil, terms: LocalTerms.load, clock: -> { Time.now.utc.iso8601 })
      review = JSON.parse(File.read(File.join(dir, 'build', 'review-data.json')))
      key = key_for(review)
      verdicts, summary = round_verdicts(assess, stack)
      new_findings = round_findings(findings, review, number)
      own_text = -> { [review['pr']['title'], *Array(review['commits']).map { it['message'] }, *review['blobs']&.values].join("\n") }
      entries = verdicts.flat_map { |v| [["assess/r#{number}-#{v['index']} evidence", v['evidence']], ["assess/r#{number}-#{v['index']} draft_reply", v['draft_reply']]] }
      entries += [["summary", summary]] + new_findings.map { [it['id'], it['body']] }
      leaks = LocalTerms.problems(entries, terms, own_text)
      raise Refused, leaks.join("\n") if leaks.any?

      if site.doc(key, 'round', number.to_s)
        puts "round #{number} already recorded"
        return
      end
      counts = round_counts(verdicts, new_findings)
      docs = verdicts.map { |v| ["assess/r#{number}-#{v['index']}", v.except('index').merge('round' => number)] } +
             new_findings.map { ["findings/#{it['id']}", it] }
      docs.each { |path, data| create_once(site, key, path, data) }
      round_doc = { 'round' => number, 'stack' => stack, 'static' => stack != 'up', 'static_reason' => STATIC_REASONS.fetch(stack),
                    'counts' => counts, 'summary' => summary, 'created_at' => clock.call }
      if create_once(site, key, "round/#{number}", round_doc)
        puts "round #{number}: #{counts.map { |name, n| "#{n} #{name}" }.join(', ')} (#{stack})"
      else
        puts "round #{number} already recorded"
      end
      puts "#{site.page_base}/r/#{key}/"
    end

    def round_verdicts(assess, stack)
      errors = []
      list = Array(assess['verdicts']).each_with_index.map do |verdict, i|
        where = "verdicts[#{i}]"
        errors << "#{where}.thread is required" if verdict['thread'].to_s.strip.empty?
        errors << "#{where}.verdict #{verdict['verdict'].inspect} not in #{VERDICTS.join('|')}" unless VERDICTS.include?(verdict['verdict'])
        errors << "#{where}.specs #{verdict['specs'].inspect} not in #{SPECS.join('|')}" unless verdict['specs'].nil? || SPECS.include?(verdict['specs'])
        specs = stack == 'up' || ['not run', 'n/a'].include?(verdict['specs']) ? verdict['specs'] : 'not run'
        verdict.slice('thread', 'verdict', 'evidence', 'draft_reply').merge('specs' => specs, 'index' => i + 1)
      end
      raise Refused, errors.join("\n") if errors.any?

      [list, assess['summary'].to_s]
    end

    def round_findings(findings, review, number)
      return [] unless findings

      doc = { 'pr' => review['pr'], 'findings' => findings['findings'] }
      errors = Schema.problems(doc)
      Array(findings['findings']).each do |finding|
        errors << "#{finding['id']}: id must be r#{number}-f<k>" unless finding['id'].to_s.match?(/\Ar#{number}-f\d+\z/)
      end
      raise Refused, errors.join("\n") if errors.any?

      Array(findings['findings']).map do |finding|
        body = Schema.body_for(finding)
        finding.slice('id', 'label', 'tag', 'confidence', 'subject', 'discussion', 'suggestion', 'suggestion_code', 'file', 'line', 'commit', 'line_text').merge(
          'line_text' => finding['line_text'] || head_line(review, finding['file'], finding['line'])
        ).merge(
          'source' => 'claude', 'author' => nil, 'decision' => 'open', 'body' => body, 'claude_body' => body, 'reason' => nil, 'round' => number
        )
      end
    end

    def head_line(review, path, line)
      blob = Array(review.dig('head', 'files')).find { it['path'] == path }&.dig('blob')
      text = blob && review.dig('blobs', blob)
      text && line ? text.split("\n")[line.to_i - 1] : nil
    end

    def round_counts(verdicts, new_findings)
      counts = COUNT_KEYS.values.uniq.to_h { [it, 0] }
      verdicts.each { counts[COUNT_KEYS.fetch(it['verdict'])] += 1 }
      counts.merge('new_findings' => new_findings.size)
    end

    def create_once(site, key, path, data)
      collection, id = path.split('/', 2)
      site.write(key, [{ 'op' => 'create', 'collection' => collection, 'id' => id, 'data' => data }])
      true
    rescue Site::Error => e
      raise unless e.code == 'exists'

      false
    end

    def repro(site, key, dir)
      files = Dir.glob(File.join(dir, 'repro', '*.json')).sort
      raise Refused, "no repro records in #{dir}/repro" if files.empty?

      records = files.map { [File.basename(it, '.json'), JSON.parse(File.read(it))] }
      errors = records.flat_map { |id, record| repro_problems(site, key, id, record) }
      raise Refused, errors.join("\n") if errors.any?

      records.each do |id, record|
        repro_write(site, key, id, RunFile.site_record(record, repo_url: "https://github.com/#{key.split('/')[0, 2].join('/')}"))
        detail = record['verdict'] == 'not_attempted' ? record['reason'] : "#{record['qualifier']}, #{record['level']}"
        puts "repro/#{id}: #{record['verdict']} (#{detail})"
      end
      puts "#{site.page_base}/r/#{key}/"
    end

    def repro_problems(site, key, id, record)
      errors = []
      errors << "#{id}: finding #{record['finding'].inspect} must equal the file name" unless record['finding'] == id
      errors << "#{id}: finding must match [a-z0-9-]+" unless id.match?(/\A[a-z0-9-]+\z/)
      errors << "#{id}: verdict #{record['verdict'].inspect} not in #{REPRO_VERDICTS.join('|')}" unless REPRO_VERDICTS.include?(record['verdict'])
      if record['verdict'] == 'not_attempted'
        errors << "#{id}: reason is required for not_attempted" if record['reason'].to_s.strip.empty?
      else
        errors.concat(repro_run_problems(id, record))
      end
      errors << "#{id}: no such finding on #{key}" unless site.doc(key, 'findings', id)
      errors
    end

    def repro_run_problems(id, record)
      errors = []
      errors << "#{id}: qualifier #{record['qualifier'].inspect} not in #{REPRO_QUALIFIERS.join('|')}" unless REPRO_QUALIFIERS.include?(record['qualifier'])
      errors << "#{id}: level #{record['level'].inspect} not in #{REPRO_LEVELS.join('|')}" unless REPRO_LEVELS.include?(record['level'])
      errors << "#{id}: spec_text is required" if record['spec_text'].to_s.strip.empty?
      errors << "#{id}: runs must be an object with a subject or x run" unless record['runs'].is_a?(Hash) && (record['runs'].key?('subject') || record['runs'].key?('x'))
      errors
    end

    def repro_write(site, key, id, record)
      MAX_TRIES.times do
        current = site.doc(key, 'repro', id)
        begin
          return site.write(key, [{ 'op' => 'set', 'collection' => 'repro', 'id' => id, 'data' => record, 'if_version' => current ? current['version'] : 0 }])
        rescue Site::Error => e
          raise unless e.code == 'version_conflict'
        end
      end
      raise Refused, "repro/#{id} kept changing (#{MAX_TRIES} tries); run it again"
    end

    def threads(site, key)
      puts JSON.pretty_generate(site.docs(key, 'threads').map { it.slice('id', 'version', 'data') })
    end

    def answer(site, key, thread_id, text, clock: -> { Time.now.utc.iso8601 })
      doc = site.doc(key, 'threads', thread_id) || raise(Refused, "no thread #{thread_id} on #{key}")
      data = doc['data'].merge(
        'messages' => Array(doc['data']['messages']) + [{ 'who' => 'claude', 'text' => text, 'at' => clock.call }],
        'status' => 'answered'
      )
      site.write(key, [{ 'op' => 'set', 'collection' => 'threads', 'id' => thread_id, 'data' => data, 'if_version' => doc['version'] }])
      puts "answered #{thread_id}"
    rescue Site::Error => e
      raise unless e.code == 'version_conflict'

      raise Refused, "thread #{thread_id} changed; re-read it with threads and answer the whole thread"
    end
  end
end
