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

      on = equivalent_on(record, review)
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

    def equivalent_on(record, review)
      return record['on'] if %w[head first].include?(record['on'])

      old = Array(review['rewritten_commits']).find { it['sha'] == record['subject'] } ||
            raise(Refused, "#{record['subject'][0, 10]} is not in the PR's commits or its rewritten commits; re-run it with repro run --on <commit>")
      matches = Array(review['commits']).select { it['title'] == old['title'] && it['author'] == old['author'] }
      return matches.first['sha'] if matches.size == 1

      found = matches.empty? ? 'no commit' : "#{matches.size} commits (#{matches.map { it['sha'][0, 10] }.join(', ')})"
      raise Refused, "#{record['subject'][0, 10]} was rewritten and #{found} on the PR has its title #{old['title'].inspect} and author #{old['author'].inspect}; re-run it with repro run --on <commit>"
    end
  end
end
