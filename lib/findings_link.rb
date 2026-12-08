require 'json'
require 'optparse'
require_relative 'code_links'
require_relative 'commands'
require_relative 'findings_merge'
require_relative 'gem_links'
require_relative 'github'
require_relative 'repro_store'
require_relative 'repro_vcs'
require_relative 'schema'
require_relative 'state'

module GenerateReviewArtifact
  module FindingsLink
    Refused = Commands::Refused

    USAGE = 'findings link --findings <findings.json> --out <findings.json> (--key <owner/repo/n> | --git-dir <dir> --head <sha> --base <sha> [--main <sha>]) [--report <file>] | findings link --key <owner/repo/n> --page [--dry-run] [--report <file>]'.freeze
    FIELDS = %w[explanation suggestion reproduction_steps impact root_cause].freeze
    PAGE_FIELDS = %w[explanation discussion suggestion reproduction_steps impact root_cause].freeze
    DRAFT_FIELDS = %w[body claude_body].freeze
    ASSESS_FIELDS = %w[evidence draft_reply].freeze
    PAGE_OPTIONS = %w[page key dry-run report].freeze

    module_function

    def run(arguments, site: nil, github_for: ->(repo) { GitHub.new(repo) }, gem_fetcher: GemLinks::Fetcher.new)
      options = {}
      rest = OptionParser.new do |o|
        %w[findings out key git-dir head base main report].each { |name| o.on("--#{name} VALUE") { options[name] = it } }
        %w[page dry-run].each { |name| o.on("--#{name}") { options[name] = true } }
      end.parse(arguments)
      return run_page(options, rest, site, github_for, gem_fetcher) if options['page']

      raise Refused, USAGE if options['dry-run']
      shas = %w[git-dir head base main].select { options[it] }
      raise Refused, USAGE unless options['findings'] && options['out'] && rest.empty?
      raise Refused, USAGE unless options['key'] ? shas.empty? : %w[git-dir head base].all? { options[it] }

      options.merge!(from_checkout(options['key'], github_for)) if options['key']

      doc = FindingsMerge.read(options['findings'])
      pr = doc['pr'] || options['key'] && key_pr(options['key'])
      repo = pr&.dig('repo')
      raise Refused, "#{options['findings']} has no pr.repo" unless repo.is_a?(String) && !repo.empty?

      code_links = code_links_for(options, repo, github_for, gem_fetcher)
      result, report = link(doc, code_links)
      problems = Schema.problems(result.merge('pr' => pr))
      raise Refused, problems.join("\n") if problems.any?

      File.write(options['out'], JSON.pretty_generate(result))
      File.write(options['report'], JSON.pretty_generate(report)) if options['report']
      changed = report['links'].map { it['id'] }.uniq.size
      puts "#{report['links'].size} links in #{changed} findings written to #{options['out']} (#{report['unlinked'].size} left unlinked)"
    rescue OptionParser::ParseError, Errno::ENOENT => e
      raise Refused, "#{e.message}. #{USAGE}"
    end

    def code_links_for(options, repo, github_for, gem_fetcher)
      gems = GemLinks.new(fetcher: gem_fetcher, cache_dir: File.join(PluginInfo.cache_dir, 'gems'))
      repro = repro_data(State.new(options['key'])) if options['key']
      CodeLinks.new(git_dir: options['git-dir'], repo:, head: options['head'], base: options['base'], main: options['main'], check: github_check(github_for), gems:, repro:)
    end

    def repro_data(state)
      published = ReproStore.published(state).map { |id, entry| { 'id' => id, 'sha' => entry['sha'], 'files' => Array(entry['files']) } }
      ids = Dir.glob('*/meta.json', base: ReproStore.root(state)).map { File.dirname(it) } - published.map { it['id'] }
      { 'published' => published, 'unpublished' => ids.filter_map { ReproStore.meta(state, it)&.dig('spec_path') } }
    end

    def linker(key, github_for: ->(repo) { GitHub.new(repo) }, gem_fetcher: GemLinks::Fetcher.new)
      built = nil
      lambda do |text, at: nil, file: nil|
        built ||= begin
          { links: code_links_for(from_checkout(key, github_for), key_pr(key)['repo'], github_for, gem_fetcher) }
        rescue StandardError => e
          { error: e }
        end
        raise built[:error] if built[:error]

        built[:links].rewrite(text, at:, file:)['text']
      rescue StandardError => e
        warn "not linked: #{e.message}"
        text
      end
    end

    def link_text(key, text, at: nil, file: nil, github_for: ->(repo) { GitHub.new(repo) }, gem_fetcher: GemLinks::Fetcher.new) = linker(key, github_for:, gem_fetcher:).call(text, at:, file:)

    def link_answer(site, key, thread_id, text, github_for: ->(repo) { GitHub.new(repo) }, gem_fetcher: GemLinks::Fetcher.new)
      anchor = site.doc(key, 'threads', thread_id)&.dig('data', 'anchor')
      link_text(key, text, at: anchor&.dig('commit'), file: anchor&.dig('path'), github_for:, gem_fetcher:)
    rescue StandardError => e
      warn "not linked: #{e.message}"
      text
    end

    def run_page(options, rest, site, github_for, gem_fetcher)
      raise Refused, USAGE unless options['key'] && rest.empty? && (options.keys - PAGE_OPTIONS).empty?
      raise Refused, 'findings link --page needs the review site' unless site

      key = options['key']
      code_links = code_links_for(from_checkout(key, github_for), key_pr(key)['repo'], github_for, gem_fetcher)
      report = { 'links' => [], 'unlinked' => [], 'conflicts' => [] }
      written = page_edits(site.docs(key), code_links).filter_map { write_edit(site, key, it, report, options['dry-run']) }
      File.write(options['report'], JSON.pretty_generate(report)) if options['report']
      puts "#{report['links'].size} links in #{written.size} docs (#{report['unlinked'].size} left unlinked)#{' (dry run)' if options['dry-run']}"
      report['conflicts'].each { puts "#{it['doc']} changed meanwhile; run it again" }
    rescue OptionParser::ParseError, Errno::ENOENT => e
      raise Refused, "#{e.message}. #{USAGE}"
    end

    def write_edit(site, key, edit, report, dry_run)
      report['unlinked'].concat(edit['unlinked'])
      return if edit['data'].empty?

      unless dry_run
        site.write(key, [{ 'op' => 'update', 'collection' => edit['collection'], 'id' => edit['id'], 'data' => edit['data'], 'if_version' => edit['version'] }])
      end
      report['links'].concat(edit['links'])
      edit['doc']
    rescue Site::Error => e
      raise unless e.code == 'version_conflict'

      report['conflicts'] << { 'doc' => edit['doc'], 'fields' => edit['links'].map { it['field'] }.uniq }
      nil
    end

    def page_edits(docs, code_links)
      state = ->(collection, id) { docs.find { it['collection'] == collection && it['id'] == id }&.dig('data', 'state') }
      docs.filter_map do |doc|
        data = doc['data']
        edit = case doc['collection']
               when 'findings' then finding_edit(data, code_links) unless page_skipped?(data) || state.call('gh', doc['id']) == 'posted'
               when 'threads' then thread_edit(data, code_links)
               when 'assess' then assess_edit(data, code_links) unless state.call('gh_reply', doc['id']) == 'posted'
               end
        next unless edit

        label = "#{doc['collection']}/#{doc['id']}"
        edit.merge('collection' => doc['collection'], 'id' => doc['id'], 'doc' => label, 'version' => doc['version'],
                   'links' => edit['links'].map { it.merge('doc' => label) }, 'unlinked' => edit['unlinked'].map { it.merge('doc' => label) })
      end
    end

    def page_skipped?(data) = %w[github reviewer].include?(data['source']) || data['finalized']

    def finding_edit(data, code_links) = rewrite_fields(data, old_draft?(data) ? PAGE_FIELDS + DRAFT_FIELDS : PAGE_FIELDS, data['commit'], code_links, file: data['file'])

    def old_draft?(data) = data['claude_body'].is_a?(String) && data['body'] == data['claude_body']

    def assess_edit(data, code_links, file: nil) = rewrite_fields(data, ASSESS_FIELDS, nil, code_links, file:)

    def thread_edit(data, code_links)
      messages = data['messages']
      return unless messages.is_a?(Array)

      texts = messages.each_with_index.filter_map { |message, i| ["messages[#{i}]", message['text']] if message.is_a?(Hash) && message['who'] == 'claude' && message['text'].is_a?(String) }.to_h
      edit = rewrite_texts(texts, data.dig('anchor', 'commit'), code_links, file: data.dig('anchor', 'path'))
      return edit.merge('data' => {}) if edit['data'].empty?

      rewritten = messages.each_with_index.map { |message, i| edit['data'].key?("messages[#{i}]") ? message.merge('text' => edit['data']["messages[#{i}]"]) : message }
      edit.merge('data' => { 'messages' => rewritten })
    end

    def rewrite_fields(data, fields, at, code_links, file: nil) = rewrite_texts(data.slice(*fields).select { |_, text| text.is_a?(String) }, at, code_links, file:)

    def rewrite_texts(texts, at, code_links, file: nil)
      edit = { 'data' => {}, 'links' => [], 'unlinked' => [] }
      texts.each do |field, text|
        result = code_links.rewrite(text, at:, file:)
        edit['data'][field] = result['text'] unless result['text'] == text
        %w[links unlinked].each { |kind| edit[kind].concat(result[kind].map { it.merge('field' => field) }) }
      end
      edit
    end

    def from_checkout(key, github_for)
      state = State.new(key)
      dir = state.checkout_dir || raise(Refused, "no checkout for #{key}; run checkout up #{key} first")
      owner, name, number = State.split(key)
      git_dir = git_dir(dir) || git_dir(ReproVcs.locate("#{owner}/#{name}", start: Dir.pwd).root) || raise(Refused, "#{dir}: no git directory, and none in the repository's local_dir")
      github = github_for.call("#{owner}/#{name}")
      pr = github.rest("pulls/#{number}")
      head = pr['head']['sha']
      tip = pr['base']['sha']
      base = github.rest("compare/#{tip}...#{head}")['merge_base_commit']['sha']
      { 'git-dir' => git_dir, 'head' => head, 'base' => base, 'main' => (tip if commit?(git_dir, tip)), 'key' => key }
    end

    def key_pr(key)
      owner, name, number = State.split(key)
      { 'repo' => "#{owner}/#{name}", 'number' => number.to_i }
    end

    def git_dir(dir)
      git = File.exist?(File.join(dir, '.git'))
      out, _err, status = ReproVcs.capture(*(git ? ['git', '-C', dir, 'rev-parse', '--path-format=absolute', '--git-common-dir'] : ['jj', '-R', dir, '--ignore-working-copy', 'git', 'root']))
      File.expand_path(out.strip, dir) if status.success? && !out.strip.empty?
    end

    def github_check(github_for)
      clients = {}
      lambda do |repo, sha, path, blob|
        github = clients[repo] ||= github_for.call(repo)
        github.rest("contents/#{ERB::Util.url_encode(path).gsub('%2F', '/')}?ref=#{sha}")['sha'] == blob ? nil : 'not on GitHub'
      rescue GitHubError => e
        e.message.include?('HTTP 404') ? 'not on GitHub' : 'could not check GitHub'
      end
    end

    def commit?(git_dir, sha) = ReproVcs.capture('git', '--git-dir', git_dir, 'cat-file', '-e', "#{sha}^{commit}")[2].success?

    def link(doc, code_links)
      report = { 'links' => [], 'unlinked' => [] }
      findings = Array(doc['findings']).map do |finding|
        FIELDS.each_with_object(finding.dup) do |field, rewritten|
          next unless finding[field].is_a?(String)

          result = code_links.rewrite(finding[field], at: finding['commit'], file: finding['file'])
          rewritten[field] = result['text']
          %w[links unlinked].each { |kind| report[kind].concat(result[kind].map { it.merge('id' => finding['id'], 'field' => field) }) }
        end
      end
      [doc.merge('findings' => findings), report]
    end
  end
end
