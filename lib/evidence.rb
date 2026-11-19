module GenerateReviewArtifact
  module Evidence
    REASON = 'claims behaviour: add reproduction steps or a spec repro that runs'.freeze
    RAN = %w[reproduced not_reproduced].freeze

    module_function

    def missing?(finding, repro_record)
      return false unless finding['source'] == 'claude' && finding['behavior_claim'] == true
      return false if finding['decision'] == 'dropped'
      return false unless finding['reproduction_steps'].to_s.strip.empty?

      !(repro_record.is_a?(Hash) && RAN.include?(repro_record['verdict']))
    end

    def reason(record)
      verdict = record.is_a?(Hash) ? record['verdict'] : nil
      case verdict
      when 'not_attempted' then "#{REASON} (the repro was skipped: #{record['reason'].to_s.strip})"
      when nil then REASON
      else "#{REASON} (the spec repro could not run)"
      end
    end
  end
end
