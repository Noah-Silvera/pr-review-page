module GenerateReviewArtifact
  module Schema
    LABELS = %w[issue suggestion nitpick question thought praise chore commit].freeze
    TAGS = %w[blocking non-blocking if-minor deferred].freeze
    CONFIDENCE = %w[verified plausible reproduced not_reproduced].freeze
    DECISIONS = %w[open approved post_now dropped].freeze
    EVENTS = %w[COMMENT APPROVE REQUEST_CHANGES].freeze

    module_function

    def problems(doc, draft: false)
      errors = []
      pr = doc['pr'] || {}
      errors << 'pr.repo must be owner/name' unless pr['repo'].to_s.match?(%r{\A[\w.-]+/[\w.-]+\z})
      errors << 'pr.number must be an integer' unless pr['number'].is_a?(Integer)
      ids = []
      Array(doc['findings']).each_with_index do |finding, index|
        where = "findings[#{index}]"
        ids << finding['id']
        errors << "#{where}.id must match [a-z0-9-]+" unless finding['id'].to_s.match?(/\A[a-z0-9-]+\z/)
        errors << "#{where}.label #{finding['label'].inspect} not in #{LABELS.join('|')}" unless LABELS.include?(finding['label'])
        errors << "#{where}.tag #{finding['tag'].inspect} not in #{TAGS.join('|')}" unless TAGS.include?(finding['tag'])
        if finding.key?('deferred_to')
          errors << "#{where}.deferred_to must be a non-empty string" unless finding['deferred_to'].is_a?(String) && !finding['deferred_to'].strip.empty?
        end
        errors << "#{where}.confidence not in #{CONFIDENCE.join('|')}" unless CONFIDENCE.include?(finding['confidence'])
        %w[commit file subject discussion].each do |key|
          errors << "#{where}.#{key} is required" if finding[key].to_s.strip.empty?
        end
        errors << "#{where}.impact is required" if !draft && finding['label'] != 'praise' && finding['impact'].to_s.strip.empty?
        errors << "#{where}.behavior_claim must be true or false" unless [true, false].include?(finding['behavior_claim'])
        errors << "#{where}.reproduction_steps must be a string" if finding.key?('reproduction_steps') && !finding['reproduction_steps'].is_a?(String)
        errors << "#{where}.line must be a positive integer" unless finding['line'].is_a?(Integer) && finding['line'].positive?
      end
      errors << 'finding ids must be unique' unless ids.uniq.size == ids.size
      Array(doc['dropped']).each_with_index do |dropped, index|
        errors << "dropped[#{index}] needs subject and reason" if dropped['subject'].to_s.empty? || dropped['reason'].to_s.empty?
      end
      errors
    end

    def body_for(finding)
      tag = finding['tag'] == 'deferred' && finding['deferred_to'].to_s.strip != '' ? "deferred to #{finding['deferred_to']}" : finding['tag']
      parts = ["**#{finding['label']} (#{tag}):** #{finding['subject']}", finding['discussion']]
      parts << finding['suggestion'] if finding['suggestion'].to_s.strip != ''
      parts << "```suggestion\n#{finding['suggestion_code'].chomp}\n```" if finding['suggestion_code'].to_s.strip != ''
      parts.join("\n\n")
    end
  end
end
