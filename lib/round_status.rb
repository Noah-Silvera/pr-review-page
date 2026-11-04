require 'time'
require_relative 'round'

module GenerateReviewArtifact
  class RoundStatus
    Refused = Commands::Refused
    BUILT_FIELDS = %w[built_at generated_at created_at].freeze

    def initialize(state:, github:, session: nil)
      @state = state
      @github = github
      @session = session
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
      activity = state == 'open' ? author_activity(pr.dig('user', 'login'), after) : 0
      specs, static_reason = specs_for(new_commits)
      {
        'due' => state == 'open' && (new_commits || activity.positive?), 'reason' => reason(state, new_commits, activity, since, head, after),
        'state' => state, 'since' => since, 'head' => head, 'new_commits' => new_commits, 'author_activity' => activity,
        'next_round' => Round.next_round(log), 'specs' => specs, 'static_reason' => static_reason,
        'reviewer_model' => @config.value('round.reviewer_model'),
        'resume_command' => Round.fill(@config.value('round.resume_command'), session: @session, state: @state)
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

    def author_activity(author, after)
      [["issues/#{number}/comments", 'created_at'], ["pulls/#{number}/comments", 'created_at'], ["pulls/#{number}/reviews", 'submitted_at']].sum do |path, field|
        @github.rest_all(path).count { |item| item.dig('user', 'login').to_s.casecmp?(author.to_s) && item[field] && Time.parse(item[field]) > after }
      end
    end

    def specs_for(new_commits)
      return ['static', 'specs are not run for this repository'] if @config.value('round.specs') == 'static'
      return ['static', 'no repro runner is configured'] if @config.value('repro.runner') == 'none'
      return ['static', 'replies only, no new code'] unless new_commits

      ['ran', nil]
    end

    def reason(state, new_commits, activity, since, head, after)
      return "the pull request is #{state}" unless state == 'open'

      found = []
      found << "new commits since #{since[0, 10]} (head #{head.to_s[0, 10]})" if new_commits
      found << "#{activity} comment#{'s' unless activity == 1} or review#{'s' unless activity == 1} from the author since #{after.utc.iso8601}" if activity.positive?
      found.empty? ? "no new commits and no author activity since #{after.utc.iso8601}" : found.join(' and ')
    end
  end
end
