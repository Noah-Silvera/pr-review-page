require 'uri'

module GenerateReviewArtifact
  module Evidence
    REASON = 'claims behaviour: add reproduction steps or a reproduction that runs'.freeze
    SPEC_ONLY = 'reproduced with no steps: add manual steps on the review app'.freeze
    CREDENTIALS = 'steps put credentials in a URL; never write them'.freeze
    NOT_LOOKED_UP = 'review app not looked up: rebuild the review data'.freeze
    NO_APP = 'no review app for the PR head'.freeze
    NOT_LINKED = 'steps do not link the review app'.freeze
    RAN = %w[reproduced not_reproduced].freeze

    module_function

    def rule_on?(pr) = !(pr.is_a?(Hash) && pr['reproductions'] == false)

    def missing?(finding, repro_record, reproductions = [])
      return false unless finding['source'] == 'claude' && finding['behavior_claim'] == true
      return false if finding['decision'] == 'dropped'
      return false unless finding['reproduction_steps'].to_s.strip.empty?
      return false if Array(reproductions).any? { it.is_a?(Hash) && RAN.include?(it['verdict']) }

      !(repro_record.is_a?(Hash) && RAN.include?(repro_record['verdict']))
    end

    def by_finding(records) = records.values.select { it.is_a?(Hash) }.group_by { it['finding'] }

    def reason(record)
      verdict = record.is_a?(Hash) ? record['verdict'] : nil
      case verdict
      when 'not_attempted' then "#{REASON} (the repro was skipped: #{record['reason'].to_s.strip})"
      when nil then REASON
      else "#{REASON} (the reproduction could not run)"
      end
    end

    def steps_problem(finding, repro_record, review_app)
      return nil unless finding['source'] == 'claude' && finding['decision'] != 'dropped'

      steps = finding['reproduction_steps'].to_s.strip
      url = review_app && review_app['url']
      if steps.empty?
        return nil unless repro_record.is_a?(Hash) && repro_record['verdict'] == 'reproduced'

        return { 'reason' => url ? "#{SPEC_ONLY} #{url}" : "#{SPEC_ONLY} (none found: #{review_app ? review_app['reason'] : 'not looked up'}; say so in the steps)", 'fixable' => true }
      end
      return { 'reason' => CREDENTIALS, 'fixable' => true } if steps.match?(%r{https?://[^\s/@]+@})
      return { 'reason' => NOT_LOOKED_UP, 'fixable' => false } unless review_app
      return { 'reason' => "#{NO_APP} (#{review_app['reason']}): the steps must say so; flagged for the reviewer", 'fixable' => false } unless url

      steps.include?(URI(url).origin) ? nil : { 'reason' => "#{NOT_LINKED} #{url}", 'fixable' => true }
    end
  end
end
