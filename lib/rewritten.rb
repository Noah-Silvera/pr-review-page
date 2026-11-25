require 'json'
require 'set'

module GenerateReviewArtifact
  module Rewritten
    SHA_TOKEN = /\b\h{7,40}\b/
    PAIR_OVERLAP = 0.5

    module_function

    def prune(data, references)
      return data unless data.key?('rewritten_commits')

      tokens = JSON.generate(references).scan(SHA_TOKEN).map(&:downcase).uniq
      kept = data['rewritten_commits'].select { |commit| tokens.any? { commit['sha'].start_with?(it) } }
      pinned = data['blobs'].keys.select { |key| key.start_with?(*[*Array(data['commits']), *kept].map { "#{it['sha']}:" }) }
      data.merge('rewritten_commits' => kept, 'blobs' => data['blobs'].slice(*blob_keys(data['commits'], kept, data['head']), *pinned))
    end

    def blob_keys(commits, kept, head)
      [*Array(commits), *kept].flat_map { |commit| commit['files'].map { it['blob'] } } +
        Array(head && head['files']).flat_map { it.values_at('blob', 'base_blob') }
    end

    def known_text(data, sha, path)
      commit = (Array(data['commits']) + Array(data['rewritten_commits'])).find { it['sha'] == sha }
      file = commit && commit['files'].find { it['path'] == path }
      file && file['blob'] ? data['blobs'][file['blob']] : Hash(data['blobs'])["#{sha}:#{path}"]
    end

    def pairs(rewritten, commits)
      current = Array(commits)
      changed = current.to_h { [it['sha'], changed_lines(it)] }
      taken = Set.new
      Array(rewritten).each_with_object({}) do |old, found|
        titled = current.select { it['title'] == old['title'] }
        by_title = titled.one? && !taken.include?(titled.first['sha'])
        sha = by_title ? titled.first['sha'] : closest(changed_lines(old), changed)
        next unless sha

        taken << sha if by_title
        found[old['sha']] = sha
      end
    end

    def changed_lines(commit)
      Array(commit['files']).flat_map do |file|
        file['patch'].to_s.each_line(chomp: true).select { it.start_with?('+', '-') }.map { |row| "#{file['path']}\t#{row}" }
      end.to_set
    end

    def closest(lines, candidates)
      best, runner = candidates.map { |sha, other| [overlap(lines, other), sha] }.sort_by { -it[0] }
      best[1] if best && best[0] >= PAIR_OVERLAP && (runner.nil? || best[0] > runner[0])
    end

    def overlap(one, other)
      union = (one | other).size
      union.zero? ? 0.0 : (one & other).size.to_f / union
    end
  end
end
