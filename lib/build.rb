require 'json'
require 'time'
require 'uri'
require_relative 'schema'
require_relative 'anchor'
require_relative 'local_terms'
require_relative 'review_app'
require_relative 'finding_identity'
require_relative 'relations'
require_relative 'state'
require_relative 'plugin_info'
require_relative 'reproduction'

module GenerateReviewArtifact
  class Build
    class Refused < StandardError; end

    CODE_LINK = %r{https://github\.com/(?<repo>[\w.-]+/[\w.-]+)/blob/(?<sha>\h{7,40})/(?<path>[^\s)#?`]*[^\s)#?`.,;:])(?:#L(?<start>\d+)(?:-L(?<end>\d+))?)?}
    LINKED_FIELDS = %w[explanation suggestion impact reproduction_steps root_cause].freeze

    def initialize(doc, github, terms: LocalTerms.load, previous: nil, base_dir: Dir.pwd, reproductions: false)
      @reproductions = reproductions
      @doc = Schema.normalize(doc)
      @base_dir = base_dir
      @previous = previous
      @github = github
      @terms = terms
      @blobs = {}
    end

    def run
      problems = Schema.problems(@doc)
      raise Refused, problems.join("\n") if problems.any?

      pr = @github.rest("pulls/#{number}")
      merge_base = @github.rest("compare/#{pr['base']['sha']}...#{pr['head']['sha']}")['merge_base_commit']['sha']
      commits = @github.rest_all("pulls/#{number}/commits").map { commit_entry(it) }
      head_files = @github.rest_all("pulls/#{number}/files").map do |file|
        entry = file_entry(file, pr['head']['sha'])
        base_path = file['previous_filename'] || file['filename']
        entry.merge('base_blob' => file['status'] == 'added' ? nil : store_blob("base:#{base_path}", @github.text_at(base_path, merge_base)))
      end
      rewritten = carry_rewritten(commits)
      pin_texts(rewritten)
      findings = Array(@doc['findings']).map { finding_doc(it, commits, rewritten, pr['head']['sha'], head_files) }
      own_text = -> { [pr['title'], pr['body'], *commits.map { it['message'] }, *@blobs.values].join("\n") }
      reproductions = Array(@doc['findings']).to_h { [it['id'], Reproduction.absolute(it['reproductions'], @base_dir)] }
      leak_entries = Schema.leak_entries(findings) + reproductions.flat_map { |id, list| Reproduction.leak_entries(id, list) }
      leaks = LocalTerms.problems(leak_entries, @terms, own_text)
      raise Refused, leaks.join("\n") if leaks.any?
      refs = code_refs(findings)
      dropped = Array(@doc['dropped']).each_with_index.map { |entry, index| dropped_doc(entry, index, pr['head']['sha'], head_files) }
      built_at = Time.now.utc.iso8601

      {
        'review_data' => {
          'version' => 1,
          'pr' => pr_summary(pr, merge_base),
          'commits' => commits,
          'head' => { 'sha' => pr['head']['sha'], 'files' => head_files },
          'blobs' => @blobs,
          'refs' => refs,
          'built_at' => built_at
        }.merge(@previous ? { 'rewritten_commits' => rewritten } : {}).then { with_relations(it) },
        'docs' => {
          'review/meta' => meta_doc(pr, merge_base, commits, rewritten, built_at),
          **(findings + dropped).to_h { ["findings/#{it['id']}", it] },
          **reproduction_docs(reproductions, built_at)
        }
      }
    end

    private

    def reproduction_docs(reproductions, at)
      reproductions.flat_map { |id, list| list.map { Reproduction.docs(id, it, at:) } }.reduce({}, :merge)
    rescue Reproduction::Invalid => e
      raise Refused, e.message
    end

    def with_relations(data)
      edges, source = Relations.sourced(data, Relations.read_cache(State.new("#{@doc['pr']['repo']}/#{number}")), nil)
      data.merge('relations' => edges, 'relations_source' => source)
    end

    def number = @doc['pr']['number']

    def pr_summary(pr, merge_base)
      {
        'repo' => @doc['pr']['repo'], 'number' => number, 'title' => pr['title'], 'url' => pr['html_url'],
        'author' => pr['user']['login'], 'base' => pr['base']['ref'], 'head_ref' => pr['head']['ref'],
        'head_sha' => pr['head']['sha'], 'merge_base' => merge_base,
        'review_app' => (@review_app ||= ReviewApp.lookup(@github, number, head: pr['head']['sha'])),
        'plugin' => PluginInfo.identity, 'reproductions' => @reproductions
      }
    end

    def carry_rewritten(commits)
      return [] unless @previous

      kept = commits.map { it['sha'] }
      old = (Array(@previous['commits']) + Array(@previous['rewritten_commits'])).reject { kept.include?(it['sha']) }.uniq { it['sha'] }
      old.each do |commit|
        commit['files'].each do |file|
          @blobs[file['blob']] ||= @previous['blobs'].fetch(file['blob']) if file['blob']
        end
      end
      old
    end

    def pin_texts(rewritten)
      comments = Array(@github.rest_all("pulls/#{number}/comments")).flat_map { |c| [[c['path'], c['commit_id']], [c['path'], c['original_commit_id']]] }
      (comments + Array(@doc['findings']).map { [it['file'], it['commit']] }).uniq.each do |path, sha|
        commit = path && sha && rewritten.find { it['sha'].start_with?(sha) }
        next if commit.nil? || commit['files'].any? { it['path'] == path }

        key = "#{commit['sha']}:#{path}"
        store_blob(key, @previous&.dig('blobs', key) || pinned_text(path, commit['sha']))
      end
    end

    def pinned_text(path, sha)
      @github.text_at(path, sha)
    rescue GitHubError
      nil
    end

    def meta_doc(pr, merge_base, commits, rewritten, built_at)
      verdicts = Array(@doc['commits']).to_h { [it['sha'], it['verdict']] }
      {
        'pr' => pr_summary(pr, merge_base),
        'commits' => commits.map do |commit|
          verdict = verdicts.find { |sha, _| commit['sha'].start_with?(sha) }&.last
          { 'sha' => commit['sha'], 'title' => commit['title'], 'verdict' => verdict }
        end,
        'built_at' => built_at
      }.merge(@previous ? { 'rewritten_commits' => rewritten.map { it.slice('sha', 'title') } } : {})
    end

    def commit_entry(commit)
      detail = @github.rest("commits/#{commit['sha']}")
      {
        'sha' => commit['sha'], 'title' => commit['commit']['message'].lines.first.chomp,
        'message' => commit['commit']['message'], 'author' => commit['author']&.dig('login'),
        'files' => detail['files'].map { file_entry(it, commit['sha']) }
      }
    end

    def file_entry(file, ref)
      blob = file['status'] == 'removed' ? nil : store_blob(file['sha'], @github.text_at(file['filename'], ref))
      { 'path' => file['filename'], 'status' => file['status'], 'patch' => file['patch'], 'blob' => blob }
    end

    def store_blob(key, text)
      return nil if text.nil?

      @blobs[key] ||= text
      key
    end

    def finding_doc(finding, commits, rewritten, head_sha, head_files)
      commit = commits.find { it['sha'].start_with?(finding['commit']) }
      old = commit.nil? && rewritten.find { it['sha'].start_with?(finding['commit']) }
      commit ||= old
      raise Refused, "#{finding['id']}: commit #{finding['commit']} is not in the PR" unless commit

      file = commit['files'].find { it['path'] == finding['file'] }
      blob = file && file['blob'] ? @blobs[file['blob']] : (old ? nil : @github.text_at(finding['file'], commit['sha']))
      line = old ? finding['line'] : commit_line(finding, commit, blob, file, head_sha, head_files)
      line_text = Anchor.line_at(blob, line)
      raise Refused, "#{finding['id']}: #{finding['file']}:#{line} does not exist at #{commit['sha'][0, 10]}" if line_text.nil?

      finding.slice('id', 'label', 'tag', 'deferred_to', 'confidence', 'subject', 'explanation', 'impact', 'root_cause', 'root_cause_basis', 'behavior_claim', 'reproduction_steps', 'suggestion', 'suggestion_code', 'ask_starters', 'file', 'line', 'found_by', 'merged_from').merge(
        'commit' => commit['sha'], 'line_text' => line_text, 'source' => 'claude', 'author' => nil,
        'decision' => 'open', 'body' => '', 'claude_body' => nil, 'reason' => nil, 'fingerprint' => FindingIdentity.fingerprint(finding), 'raised_at' => head_sha
      ).merge('line' => line).merge(old ? { 'rewritten' => true } : { 'line_basis' => 'commit' })
    end

    def commit_line(finding, commit, text, file, head_sha, head_files)
      line = finding['line']
      return line if commit['sha'] == head_sha || text.nil?

      head = head_text(finding['file'], head_sha, head_files)
      return line if text == head

      from_head = Anchor.head_to_commit(head, text, line)
      as_commit = Anchor.line_at(text, line) && line
      raise Refused, "#{finding['id']}: #{finding['file']}:#{line} is not a line of the PR head #{head_sha[0, 10]} nor of #{commit['sha'][0, 10]}" if from_head.nil? && as_commit.nil?
      return from_head || as_commit if from_head.nil? || as_commit.nil? || from_head == as_commit

      added = Anchor.added_lines(file && file['patch'])
      added.include?(as_commit) && !added.include?(from_head) ? as_commit : from_head
    end

    def code_refs(findings)
      before = @previous&.fetch('refs', nil) || {}
      links = findings.flat_map { |finding| finding.values_at(*LINKED_FIELDS).compact.flat_map { it.to_enum(:scan, CODE_LINK).map { Regexp.last_match } } }
      links.select { it[:repo] == @doc['pr']['repo'] }.uniq { it[0] }.each_with_object({}) do |link, refs|
        old = before[link[0]]
        if old && @previous['blobs']&.key?(old['blob'])
          @blobs[old['blob']] ||= @previous['blobs'][old['blob']]
          refs[link[0]] = old
          next
        end
        blob = begin
          path = URI.decode_uri_component(link[:path])
          store_blob("#{link[:sha]}:#{path}", @github.text_at(path, link[:sha]))
        rescue GitHubError, ArgumentError
          nil
        end
        refs[link[0]] = { 'path' => path, 'sha' => link[:sha], 'blob' => blob, 'start' => link[:start]&.to_i, 'end' => (link[:end] || link[:start])&.to_i } if blob
      end
    end

    def head_text(path, head_sha, head_files)
      entry = head_files.find { it['path'] == path }
      entry && entry['blob'] ? @blobs[entry['blob']] : @github.text_at(path, head_sha)
    end

    def dropped_doc(entry, index, head_sha, head_files)
      line_text = entry['file'] && entry['line'] ? Anchor.line_at(head_text(entry['file'], head_sha, head_files), entry['line']) : nil
      {
        'id' => "dropped-#{index + 1}", 'label' => entry['label'] || 'thought', 'tag' => entry['tag'] || 'non-blocking',
        'confidence' => 'verified', 'subject' => entry['subject'], 'explanation' => entry['explanation'].to_s,
        'file' => entry['file'], 'line' => entry['line'], 'commit' => nil, 'line_text' => line_text,
        'source' => 'claude', 'author' => nil, 'decision' => 'dropped', 'reason' => entry['reason'],
        'body' => nil, 'claude_body' => nil
      }.merge(line_text ? { 'line_basis' => 'head' } : {})
    end
  end
end
