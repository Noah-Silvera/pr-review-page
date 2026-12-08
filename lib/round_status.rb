require 'time'
require_relative 'round'

module GenerateReviewArtifact
  class RoundStatus
    Refused = Commands::Refused
    BUILT_FIELDS = %w[built_at generated_at created_at].freeze

    def initialize(state:, github:, site:, static: false)
      @state = state
      @github = github
      @site = site
      @static = static
      @config = Round.config_of(state)
    end

    def call
      review = Round.review_data(@state) || {}
      log = Round.rounds(@state)
      since = log['reviewed_head'] || review.dig('pr', 'head_sha') || raise(Refused, "no reviewed head for #{@state.key}: build the review or record a round first")
      after = since_time(log, review)
      pr = @github.rest("pulls/#{number}")
      state = pr['merged'] || pr['merged_at'] ? 'merged' : pr['state']
      head = pr.dig('head', 'sha')
      new_commits = head != since
      author = pr.dig('user', 'login').to_s
      reviewer = @site.doc(@state.key, 'github', 'snapshot')&.dig('data', 'viewer')
      lists = state == 'open' ? activity_lists : {}
      activity = author_activity(lists, author, after)
      threads = Array(lists[:review_comments]).select { !it['in_reply_to_id'] && same?(it, reviewer) }
      counted = replies_on(threads, lists[:review_comments], author, after)
      specs, static_reason = specs_for(new_commits)
      {
        'due' => state == 'open' && (new_commits || counted.positive?),
        'reason' => reason(state, new_commits, counted, since, head, after, page_empty: threads.empty? && @site.docs(@state.key, 'findings').empty?, reviewer:),
        'state' => state, 'since' => since, 'head' => head, 'new_commits' => new_commits, 'author_activity' => activity, 'activity_on_reviewer_threads' => counted,
        'next_round' => Round.next_round(log), 'specs' => specs, 'static_reason' => static_reason,
        'reviewer_model' => @config.value('round.reviewer_model')
      }
    end

    private

    def number = @state.key.split('/').last

    def since_time(log, review)
      stamp = Array(log['rounds']).last&.dig('at') || BUILT_FIELDS.filter_map { review[it] }.first
      return Time.parse(stamp) if stamp

      File.mtime(File.join(@state.dir, 'build', 'review-data.json')).utc
    rescue Errno::ENOENT
      raise Refused, "no time to count author activity from for #{@state.key}: build the review or record a round first"
    end

    def activity_lists
      { comments: @github.rest_all("issues/#{number}/comments"), review_comments: @github.rest_all("pulls/#{number}/comments"), reviews: @github.rest_all("pulls/#{number}/reviews") }
    end

    def author_activity(lists, author, after)
      { comments: 'created_at', review_comments: 'created_at', reviews: 'submitted_at' }.sum do |list, field|
        Array(lists[list]).count { |item| same?(item, author) && item[field] && Time.parse(item[field]) > after }
      end
    end

    def replies_on(threads, comments, author, after)
      ids = threads.map { it['id'] }
      Array(comments).count { ids.include?(it['in_reply_to_id']) && same?(it, author) && it['created_at'] && Time.parse(it['created_at']) > after }
    end

    def same?(item, login) = !login.nil? && item.dig('user', 'login').to_s.casecmp?(login)

    def specs_for(new_commits)
      return ['static', 'specs are not run for this repository'] if @config.value('round.specs') == 'static'
      return ['static', 'no repro runner is configured'] if @config.value('repro.runner') == 'none'
      return ['static', 'the round was started without a stack'] if @static
      return ['static', 'replies only, no new code'] unless new_commits

      ['ran', nil]
    end

    def reason(state, new_commits, counted, since, head, after, page_empty:, reviewer:)
      return "the pull request is #{state}" unless state == 'open'

      found = []
      found << "new commits since #{since[0, 10]} (head #{head.to_s[0, 10]})" if new_commits
      found << "#{counted} author repl#{counted == 1 ? 'y' : 'ies'} on the reviewer's threads since #{after.utc.iso8601}" if counted.positive?
      return found.join(' and ') if found.any?

      text = page_empty ? 'no new commits and no page threads or findings' : "no new commits and no author replies on the reviewer's threads since #{after.utc.iso8601}"
      reviewer ? text : "#{text} (no sync snapshot names the reviewer)"
    end
  end
end
