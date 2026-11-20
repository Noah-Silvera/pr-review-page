require 'json'
require 'optparse'
require_relative 'anchor'
require_relative 'commands'
require_relative 'github'
require_relative 'site'
require_relative 'rewritten'

module GenerateReviewArtifact
  module FindingsReanchor
    Refused = Commands::Refused

    USAGE = 'findings reanchor --key <owner/repo/n> [--dry-run]'.freeze

    module_function

    def run(arguments, site:, github_for: nil)
      key = nil
      dry_run = false
      OptionParser.new do |o|
        o.on('--key KEY') { key = it }
        o.on('--dry-run') { dry_run = true }
      end.parse!(arguments)
      raise Refused, USAGE unless key

      data = JSON.parse(site.file(key, 'review-data.json') || raise(Refused, "no review-data.json on #{key}; build and publish the page first"))
      docs = site.docs(key)
      gh = docs.select { it['collection'] == 'gh' }.to_h { [it['id'], it['data']] }
      github = github_for&.call(key.split('/')[0, 2].join('/'))
      moves = []
      counts = Hash.new(0)
      docs.select { it['collection'] == 'findings' }.each do |doc|
        outcome, line, move = plan(doc, data, gh[doc['id']], github)
        counts[outcome] += 1
        puts "#{doc['id']}: #{line}"
        moves << move if move
      end
      write(site, key, moves) if moves.any? && !dry_run
      puts "#{'dry run: ' if dry_run}reanchored #{counts[:moved]}, left #{counts[:left]}, skipped #{counts[:skipped]}"
      prune(site, key, data, docs, moves, dry_run)
    rescue OptionParser::ParseError => e
      raise Refused, "#{e.message}. #{USAGE}"
    end

    def write(site, key, moves)
      ops = moves.map { |id, version, data| { 'op' => 'set', 'collection' => 'findings', 'id' => id, 'data' => data, 'if_version' => version } }
      site.write(key, ops)
    rescue Site::Error => e
      raise unless e.code == 'version_conflict'

      raise Refused, 'the page changed while reanchoring; run it again'
    end

    def prune(site, key, data, docs, moves, dry_run)
      moved = moves.to_h { |id, _, finding| [id, finding] }
      references = docs.reject { it['collection'] == 'review' && it['id'] == 'meta' }
                       .map { it['collection'] == 'findings' && moved.key?(it['id']) ? moved[it['id']] : it['data'] }
      pruned = Rewritten.prune(data, references)
      dropped = Array(data['rewritten_commits']).size - Array(pruned['rewritten_commits']).size
      return if dropped.zero?

      unless dry_run
        index = site.file(key, 'index.html') || raise(Refused, "no index.html on #{key}; publish the page again")
        site.put_page(key, { 'index.html' => index, 'review-data.json' => JSON.generate(pruned) }, replace: true)
      end
      puts "#{'dry run: ' if dry_run}dropped #{dropped} rewritten commit#{'s' unless dropped == 1} nothing on the page refers to"
    end

    def plan(doc, data, link, github)
      finding = doc['data']
      skip = skip_reason(finding, data, link)
      return [:skipped, "skipped (#{skip})"] if skip

      here = "#{finding['file']}:#{finding['line']} @#{finding['commit'].to_s[0, 10]}"
      old_file = nil
      fetched = false
      old = lambda do
        old_file = old_file_text(finding, data, github) unless fetched
        fetched = true
        old_file
      end
      old_text = finding['line_text'] || Anchor.line_at(old.call, finding['line'])
      return [:left, "left at #{here} (old line text unknown)"] if old_text.nil?

      head_file = data['head']['files'].find { it['path'] == finding['file'] }
      head_text = head_file && data['blobs'][head_file['blob']]
      return [:left, "left at #{here} (file not in the PR head)"] if head_text.nil?

      line = Anchor.relocate(head_text, finding['line'], old_text)
      note = ''
      if line.nil?
        line = Anchor.map_line(old.call, head_text, finding['line'])
        return [:left, "left at #{here} (line text not found exactly once at head)"] if line.nil?

        note = ' (line changed; nearest surviving line)'
      end

      sha = commit_for(data['commits'], finding['file'], line)
      return [:left, "left at #{here} (no PR commit touches the file)"] if sha.nil?

      commit_text = known_text(data, sha, finding['file'])
      kept = sha == data['head']['sha'] || commit_text == head_text
      line = Anchor.head_to_commit(head_text, commit_text, line) unless commit_text.nil? || kept
      moved = finding.merge('commit' => sha, 'line' => line, 'line_text' => Anchor.line_at(commit_text || head_text, line))
      moved = moved.merge('line_basis' => 'commit') unless commit_text.nil?
      [:moved, "#{here} → #{finding['file']}:#{line} @#{sha[0, 10]}#{note}", [doc['id'], doc['version'], moved]]
    end

    def skip_reason(finding, data, link)
      if finding['decision'] == 'dropped' then 'dropped'
      elsif finding['finalized'] then 'finalized'
      elsif link && (link['state'] == 'pending' || (link['state'] == 'posted' && finding['source'] != 'github')) then "#{link['state']} on GitHub"
      elsif finding['file'].nil? || finding['line'].nil? then 'no file or line'
      elsif data['commits'].any? { it['sha'] == finding['commit'] } then 'already on a current commit'
      end
    end

    def old_file_text(finding, data, github)
      known = known_text(data, finding['commit'], finding['file'])
      return known if known
      return nil if github.nil? || finding['commit'].to_s.empty?

      github.text_at(finding['file'], finding['commit'])
    rescue GitHubError
      nil
    end

    def known_text(data, sha, path)
      commit = (Array(data['commits']) + Array(data['rewritten_commits'])).find { it['sha'] == sha }
      file = commit && commit['files'].find { it['path'] == path }
      file && file['blob'] && data['blobs'][file['blob']]
    end

    def commit_for(commits, path, line)
      touching = commits.select { |commit| commit['files'].any? { it['path'] == path } }
      cursor = line
      touching.reverse_each do |commit|
        patch = commit['files'].find { it['path'] == path }['patch']
        return commit['sha'] if patch.nil? || Anchor.added_lines(patch).include?(cursor)

        cursor = Anchor.left_line(patch, cursor)
      end
      touching.last&.fetch('sha')
    end
  end
end
