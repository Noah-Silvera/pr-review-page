require 'time'

module GenerateReviewArtifact
  module Lifecycle
    EPOCH = Time.at(0).utc

    module_function

    def state(finding:, gh:, check:, viewer:, my_replies: [])
      return 'done' if done?(finding:, gh:, viewer:)
      return (foreign_to_check?(gh, finding, viewer, my_replies) ? 'to_check' : 'waiting') if foreign?(finding, viewer)
      return 'to_check' if to_check?(finding, gh, check, viewer, my_replies)

      gh['state'] == 'posted' ? 'waiting' : 'draft'
    end

    def done?(finding:, gh:, viewer:)
      done = done_at(finding, gh)
      reopened = reopened_at(finding, gh, viewer)
      !done.nil? && (reopened.nil? || reopened <= done)
    end

    def done_at(finding, gh)
      call = finding['call']
      [time(finding['done_at']),
       (time(call['at']) if call && call['verdict'] == 'agree'),
       (time(finding['dropped_at']) || EPOCH if finding['decision'] == 'dropped'),
       (time(finding['resolved_at']) || EPOCH if finding['resolved']),
       (time(gh['resolved_at']) || EPOCH if gh['resolved']),
       time(finding['seen_at'])].compact.max
    end

    def reopened_at(finding, gh, viewer)
      author = gh['author'] || finding['author']
      comment = time(gh['created_at']) if author != viewer
      [time(finding['reopened_at']), comment, *others(gh, viewer).map { time(it['created_at']) }].compact.max
    end

    def to_check?(finding, gh, check, viewer, my_replies)
      call = finding['call']
      reopened = time(finding['reopened_at'])
      mine = mine_at(finding, gh, viewer, my_replies)
      newest = others(gh, viewer).map { time(it['created_at']) }.compact.max
      (check && check['head'] != call&.dig('head')) || call&.dig('verdict') == 'disagree' ||
        (reopened && (time(call&.dig('at')).nil? || reopened > time(call['at']))) || (newest && (mine.nil? || newest > mine))
    end

    def foreign_to_check?(gh, finding, viewer, my_replies)
      mine = mine_at(finding, gh, viewer, my_replies)
      theirs = [time(gh['created_at']), *others(gh, viewer).map { time(it['created_at']) }].compact.max
      mine.nil? || (!theirs.nil? && theirs > mine)
    end

    def mine_at(finding, gh, viewer, my_replies)
      own = time(gh['created_at']) if (gh['author'] || finding['author']) == viewer
      [own, *viewers(gh, viewer).map { time(it['created_at']) }, *my_replies.map { time(it) }].compact.max
    end

    def foreign?(finding, viewer) = finding['source'] == 'github' && finding['author'] != viewer

    def others(gh, viewer) = Array(gh['replies']).reject { it['author'] == viewer }

    def viewers(gh, viewer) = Array(gh['replies']).select { it['author'] == viewer }

    def time(value) = value && Time.iso8601(value.to_s)
  end
end
