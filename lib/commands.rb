require 'json'
require 'digest'
require 'time'
require 'fileutils'
require 'tmpdir'
require_relative 'store'
require_relative 'sync'
require_relative 'site'
require_relative 'schema'
require_relative 'local_terms'
require_relative 'registry'
require_relative 'state'
require_relative 'rewritten'
require_relative 'findings_place'
require_relative 'dismissed'
require_relative 'finding_identity'
require_relative 'relations'

module GenerateReviewArtifact
  module Commands
    class Refused < StandardError; end

    PAGE_DIR = File.expand_path('page', __dir__)
    DUMPED = %w[review findings gh github assess gh_reply repro reproduction pushes pcommit].freeze
    MAX_TRIES = 3

    module_function

    def highlighter
      content = File.read(File.join(PAGE_DIR, 'lazy', 'shiki.js'))
      { "shiki-#{Digest::SHA256.hexdigest(content)[0, 16]}.js" => content }
    end

    def highlighter_name(index) = index[/<meta name="review-highlighter" content="(shiki-\h{16}\.js)">/, 1]

    def built_highlighter(build, index)
      path = highlighter_name(index)&.then { File.join(build, it) }
      path && File.exist?(path) ? { File.basename(path) => File.read(path) } : {}
    end

    def render_page(data)
      shim = File.read(File.join(PAGE_DIR, 'site-shim.js'))
      vendor = Dir[File.join(PAGE_DIR, 'vendor', '*.js')].sort.map { "<script>#{File.read(it)}</script>" }.join("\n")
      File.read(File.join(PAGE_DIR, 'index.html'))
          .sub(%r{<title>.*?</title>}) { "<title>PR ##{data['pr']['number']} Review</title>" }
          .sub('<!-- highlighter -->') { %(<meta name="review-highlighter" content="#{highlighter.keys.first}">) }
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

    def publish(site, dir, github:, replace: false, sync: true, repro_publish: true, place: true)
      build = File.file?(File.join(dir, 'build', 'review-data.json')) ? File.join(dir, 'build') : dir
      files = %w[index.html review-data.json].to_h { [it, File.read(File.join(build, it))] }
      files.merge!(built_highlighter(build, files['index.html']))
      parsed = JSON.parse(files['review-data.json'])
      key = key_for(parsed)
      state = State.new(key)
      pruned, related = Relations.with_outside_files(parsed, build == dir ? state.dir : dir)
      files['review-data.json'] = JSON.generate(pruned) unless pruned.equal?(parsed)
      files.merge!(related)
      eager = site.settings.fetch('repro_eager')
      exists = site.page?(key)
      raise Refused, "page exists: #{site.page_base}/r/#{key}/" if exists && !replace
      raise Refused, 'no page to replace' if replace && !exists

      writes = JSON.parse(File.read(File.join(build, 'writes.json')))
      ops = writes.map do |entry|
        data = entry.key?('data') ? entry['data'] : JSON.parse(File.read(entry['file_path']))
        data = data.merge('repro_publish' => true) if repro_publish && entry['collection'] == 'review' && entry['doc_id'] == 'meta'
        data = data.merge('repro' => eager) if entry['collection'] == 'review' && entry['doc_id'] == 'meta'
        { 'op' => 'create', 'collection' => entry['collection'], 'id' => entry['doc_id'], 'data' => data }
      end
      existing = replace ? site.docs(key) : []
      clashes = replace ? FindingIdentity.collisions(ops, existing) : []
      unless clashes.empty?
        found = clashes.map { |id, old, new| "#{id} is #{old['subject'].inspect} in #{old['file']} on the page but #{new['subject'].inspect} in #{new['file']} in the rebuild" }
        raise Refused, "#{found.join("\n")}\nRebuild from the findings.json the page was published from, or give the new findings ids the page does not use. Nothing was changed."
      end
      ops = carry_referenced(build, files, existing, ops) if replace
      site.put_page(key, files, replace:)
      ops = replace_ops(site, key, ops, existing) if replace
      site.write(key, ops) if ops.any?
      FindingsPlace.apply(site, key, quiet_empty: true) if replace && place
      url = "#{site.page_base}/r/#{key}/"
      File.write(File.join(dir, 'url'), url)
      state_build = File.join(state.dir, 'build')
      if replace && File.expand_path(build) != File.expand_path(state_build)
        FileUtils.mkdir_p(state.dir)
        FileUtils.rm_rf(state_build)
        FileUtils.cp_r(build, state_build)
        File.write(File.join(state.dir, 'url'), url)
      end
      begin
        site_sync(site, key, github:) if sync
      rescue GitHubError, Site::Unreachable => e
        raise e.class, "#{e.message}\nthe page was created at #{url} but its first sync did not run: fix the above, then run `sync --key #{key} --apply private` (publish would refuse, the page exists)"
      end
      puts url
    end

    def publish_page(site, key)
      stored = site.file(key, 'review-data.json') || raise(Refused, "no review-data.json on #{key}; publish the page first")
      data = JSON.parse(stored).then do |previous|
        edges, source = Relations.sourced(previous, Relations.read_cache(State.new(key)), previous)
        previous.merge('relations' => edges, 'relations_source' => source)
      end
      data, related = Relations.with_outside_files(data, State.new(key).dir)
      site.put_page(key, { 'index.html' => render_page(data), 'review-data.json' => JSON.generate(data) }.merge(highlighter).merge(related), replace: true)
      puts "#{site.page_base}/r/#{key}/"
    end

    def page_current?(site, key) = site.file(key, 'index.html') == render_page('pr' => { 'number' => key.split('/').last.to_i })

    def meta?(doc) = doc['collection'] == 'review' && doc['id'] == 'meta'

    def carry_referenced(build, files, existing, ops)
      data = JSON.parse(files['review-data.json'])
      return ops unless data.key?('rewritten_commits')

      pruned = Rewritten.prune(data, [*existing, *ops].reject { meta?(it) }.map { it['data'] })
      files['review-data.json'] = JSON.generate(pruned)
      File.write(File.join(build, 'review-data.json'), files['review-data.json'])
      kept = pruned['rewritten_commits'].map { it.slice('sha', 'title') }
      ops.map { meta?(it) ? it.merge('data' => it['data'].merge('rewritten_commits' => kept)) : it }
    end

    def replace_ops(site, key, ops, existing)
      meta, others = ops.partition { meta?(it) }
      replace_meta(site, key, meta.first) if meta.any?
      repair_anchors(site, key, others, existing)
      ids = existing.map { "#{it['collection']}/#{it['id']}" }
      findings = existing.select { it['collection'] == 'findings' }.map { it['data'] }
      others.reject { ids.include?("#{it['collection']}/#{it['id']}") || (it['collection'] == 'findings' && Dismissed.match?(it['data'], findings)) }
    end

    REPAIR_FIELDS = %w[line line_text line_basis].freeze

    def repair_anchors(site, key, ops, existing)
      current = existing
      MAX_TRIES.times do
        repairs = anchor_repairs(ops, current)
        return if repairs.empty?

        begin
          site.write(key, repairs.map(&:first))
          repairs.filter_map(&:last).each { puts it }
          return
        rescue Site::Error => e
          raise unless e.code == 'version_conflict'
        end
        current = site.docs(key)
      end
      raise Refused, "the findings kept changing under the replace (#{MAX_TRIES} tries); run it again"
    end

    def anchor_repairs(ops, existing)
      docs = existing.to_h { ["#{it['collection']}/#{it['id']}", it] }
      ops.filter_map do |op|
        next unless op['collection'] == 'findings' && (doc = docs["findings/#{op['id']}"])

        fresh = op['data']
        old = doc['data']
        if fresh['line_basis'] == 'head'
          next unless old['commit'].nil? && old['line_text'].nil? && old.values_at('file', 'line', 'subject') == fresh.values_at('file', 'line', 'subject')

          next [{ 'op' => 'update', 'collection' => 'findings', 'id' => op['id'], 'data' => fresh.slice('line_text', 'line_basis'), 'if_version' => doc['version'] },
                "#{op['id']}: took the text of #{old['file']}:#{old['line']} from the PR head"]
        end
        next if fresh['line_basis'] != 'commit' || fresh['commit'] != old['commit']
        next if old['decision'] == 'dropped' || old['finalized'] || old['source'] == 'github' || old['line_set']
        next if %w[pending posted].include?(docs["gh/#{op['id']}"]&.dig('data', 'state'))

        moved = fresh['line'] != old['line'] || fresh['line_text'] != old['line_text']
        next unless moved || old['line_basis'].nil?

        update = { 'op' => 'update', 'collection' => 'findings', 'id' => op['id'], 'data' => fresh.slice(*REPAIR_FIELDS), 'if_version' => doc['version'] }
        [update, (moved ? "#{op['id']}: re-anchored #{old['file']}:#{old['line']} → #{fresh['line']} @#{fresh['commit'][0, 10]}" : nil)]
      end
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
      end.tap do |versions|
        File.write(File.join(dir, 'versions.json'), JSON.generate(versions))
        page_data = site.file(key, 'review-data.json')
        File.write(File.join(dir, 'review-data.json'), page_data) if page_data
      end
    end

    def site_sync(site, key, github:, apply: nil, confirm: nil, allow_unproven: [], out: nil)
      MAX_TRIES.times do
        Dir.mktmpdir('review-sync') do |dir|
          versions = dump(site, key, dir)
          store = Store.load(dir)
          result = Sync.new(store, github.call(store.meta.dig('pr', 'repo').to_s)).run(apply:, confirm:, allow_unproven:)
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

    def status(site, ref, json: false, current_repo: State.method(:run_current_repo))
      key = State.parse_ref(ref, current_repo:)
      info = State.new(key).to_h.merge('page' => site.page?(key))
      puts json ? JSON.pretty_generate(info) : info.map { |name, value| "#{name}: #{status_text(name, value)}" }.join("\n")
    end

    def status_text(name, value)
      return '-' if value.nil?
      return value.to_s unless name == 'live_run'

      "pid #{value['pid']} #{value['kind']} since #{value['started_at']} (#{value['alive'] ? 'alive' : 'dead'})"
    end

    def list(json: false)
      reviews = State.all.map(&:to_h)
      return puts(JSON.pretty_generate(reviews)) if json

      reviews.each do |info|
        live = info['live_run'] ? (info['live_run']['alive'] ? 'yes' : 'no') : '-'
        puts "#{info['key']}  built #{info['built_head']&.slice(0, 10) || '-'}  url #{info['url'] || '-'}  live #{live}"
      end
    end

    def threads(site, key)
      state = State.new(key)
      built, checked = state.built_head, state.checkout_head
      if built && checked && built != checked && File.directory?(state.checkout_dir.to_s)
        warn "checkout is at #{checked[0, 8]}, the page at #{built[0, 8]}: answers read code the page does not show; run checkout finish #{key}, then checkout up #{key}"
      end
      sent, rest = site.docs(key, 'threads').partition { it.dig('data', 'status') == 'sent' }
      asked = ->(doc) { Array(doc.dig('data', 'messages')).select { it['who'] == 'reviewer' }.map { it['at'].to_s }.max.to_s }
      ordered = sent.each_with_index.sort_by { |doc, index| [asked.call(doc), index] }.map(&:first) + rest
      places = moved(site, key, ordered)
      puts JSON.pretty_generate(ordered.map { |doc| doc.slice('id', 'version', 'data').merge(places.key?(doc['id']) ? { 'moved' => places[doc['id']] } : {}) })
    end

    def moved(site, key, threads)
      data = site.file(key, 'review-data.json')
      return {} unless data

      Placement.compute(JSON.parse(data), threads.map { it.merge('collection' => 'threads') }).first.to_h do |_path, place|
        [place['item'].split('/', 2).last, place.slice('from', 'commit', 'line', 'outdated')]
      end
    end

    def answer(site, key, thread_id, text, clock: -> { Time.now.utc.iso8601 })
      doc = site.doc(key, 'threads', thread_id) || raise(Refused, "no thread #{thread_id} on #{key}")
      place = moved(site, key, [doc])[thread_id]
      if place
        on = "thread #{thread_id} is on #{place['from'][0, 10]}, which the PR no longer has"
        warn place['outdated'] ? "warning: #{on}, and no current commit holds its line; say so in the answer" : "warning: #{on}; its line is now #{place['commit'][0, 10]} #{doc.dig('data', 'anchor', 'path')}:#{place['line']}, so read the code there"
      end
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
