require 'json'
require_relative 'commands'
require_relative 'repro_run'
require_relative 'repro_store'

module GenerateReviewArtifact
  module ReproMoved
    Refused = Commands::Refused

    module_function

    def call(state, id, record, repo)
      review = review_data(state)
      return [record, true] unless moved?(record, review)

      on = equivalent_on(record, review, -> { local_title(state, repo, record['subject']) })
      options = { on:, without: record['mode_kind'] == 'removal', expect: record['expect'].to_h.map { |label, value| "#{label}=#{value}" } }
      rerun, = ReproRun.new(state:, id:, repo:, options:, write: false).call
      return fix_only(state, id, record, rerun) if record['verdict'] == 'reproduced' && rerun['verdict'] != 'reproduced'

      rerun = ReproStore.adopt_runs(state, id, rerun)
      rerun = rerun.merge('published' => record['published']) if record['published']
      ReproStore.write_record(state, id, rerun)
      puts "repro/#{id}: #{record['subject'][0, 10]} is gone from the PR; re-ran on #{rerun['subject'][0, 10]}: #{rerun['verdict']}"
      [rerun, true]
    end

    def fix_only(state, id, record, rerun)
      ReproStore.add_fix_check(state, id, record, rerun['subject'], rerun['runs']['subject'])
      puts "repro/#{id}: no longer reproduces at #{rerun['subject'][0, 10]}; see the fix check"
      [record, false]
    end

    def review_data(state)
      file = File.join(state.dir, 'build', 'review-data.json')
      File.file?(file) ? JSON.parse(File.read(file)) : nil
    end

    def moved?(record, review)
      return false unless review && record['subject'] && record['on'] != 'base'

      record['subject'] != review.dig('pr', 'head_sha') && Array(review['commits']).none? { it['sha'] == record['subject'] }
    end

    def equivalent_on(record, review, local_title)
      return record['on'] if %w[head first].include?(record['on'])

      sha = record['subject'][0, 10]
      old = Array(review['rewritten_commits']).find { it['sha'] == record['subject'] }
      return same_commit(review, sha, old['title'], old['author']) if old

      title = local_title.call
      raise Refused, "#{sha} is not in the PR's commits, its rewritten commits or the local repository; re-run it with repro run --on <commit>" if title.to_s.empty?

      same_commit(review, sha, title, nil)
    end

    def same_commit(review, sha, title, author)
      matches = Array(review['commits']).select { it['title'] == title && (author.nil? || it['author'] == author) }
      return matches.first['sha'] if matches.size == 1

      found = matches.empty? ? 'no commit' : "#{matches.size} commits (#{matches.map { it['sha'][0, 10] }.join(', ')})"
      has = author ? "its title #{title.inspect} and author #{author.inspect}" : "its local title #{title.inspect}"
      raise Refused, "#{sha} was rewritten and #{found} on the PR has #{has}; re-run it with repro run --on <commit>"
    end

    def local_title(state, repo, sha)
      ReproVcs.locate(repo, start: Dir.pwd, state_checkout: ReproVcs.review_checkout(state)).title(sha)
    end
  end
end
