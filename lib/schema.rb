require_relative 'reproduction'

module GenerateReviewArtifact
  module Schema
    LABELS = %w[issue suggestion nitpick question thought praise chore commit].freeze
    TAGS = %w[blocking non-blocking if-minor deferred pre-existing].freeze
    CONFIDENCE = %w[verified plausible reproduced not_reproduced].freeze
    DECISIONS = %w[open approved post_now dropped].freeze
    EVENTS = %w[COMMENT APPROVE REQUEST_CHANGES].freeze
    ROOT_CAUSE_BASES = %w[proven traced hypothesis].freeze
    MARKER_BLOCKS = %w[repro fix].freeze
    LEAK_FIELDS = %w[subject explanation impact reproduction_steps root_cause suggestion suggestion_code ask_starters].freeze
    STARTER_MAX = 140

    module_function

    def problems(doc, draft: false)
      errors = []
      doc = normalize(doc)
      pr = doc['pr']
      if pr.is_a?(Hash)
        errors << 'pr.repo must be owner/name' unless pr['repo'].to_s.match?(%r{\A[\w.-]+/[\w.-]+\z})
        errors << 'pr.number must be an integer' unless pr['number'].is_a?(Integer)
      else
        errors << 'pr is required: {"repo": "owner/name", "number": 123}'
      end
      commits = doc['commits'] || []
      if commits.is_a?(Array)
        commits.each_with_index do |entry, index|
          if !entry.is_a?(Hash)
            errors << "commits[#{index}] must be an object with a sha, not #{entry.inspect}"
          elsif entry['sha'].to_s.strip.empty?
            errors << "commits[#{index}].sha is required"
          end
        end
      else
        errors << 'commits must be a list'
      end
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
        %w[commit file subject explanation].each do |key|
          errors << "#{where}.#{key} is required" if finding[key].to_s.strip.empty?
        end
        errors << "#{where}.impact is required" if !draft && finding['label'] != 'praise' && finding['impact'].to_s.strip.empty?
        errors << "#{where}.behavior_claim must be true or false" unless [true, false].include?(finding['behavior_claim'])
        errors << "#{where}.reproduction_steps must be a string" if finding.key?('reproduction_steps') && !finding['reproduction_steps'].is_a?(String)
        errors.concat(Reproduction.problems(finding['reproductions'], "#{where}.reproductions")) if finding.key?('reproductions')
        if finding.key?('ask_starters')
          starters = finding['ask_starters']
          fine = starters.is_a?(Array) && (1..3).cover?(starters.size) && starters.all? { it.is_a?(String) && !it.strip.empty? && it.size <= STARTER_MAX }
          errors << "#{where}.ask_starters must be 1 to 3 non-empty questions of at most #{STARTER_MAX} characters" unless fine
        end
        errors.concat(root_cause_problems(finding, where))
        errors << "#{where}.line must be a positive integer" unless finding['line'].is_a?(Integer) && finding['line'].positive?
      end
      errors << 'finding ids must be unique' unless ids.uniq.size == ids.size
      Array(doc['dropped']).each_with_index do |dropped, index|
        errors << "dropped[#{index}] needs subject and reason" if dropped['subject'].to_s.empty? || dropped['reason'].to_s.empty?
      end
      errors
    end

    def root_cause_problems(finding, where)
      errors = []
      cause = finding['root_cause']
      basis = finding['root_cause_basis']
      errors << "#{where}.root_cause must be a string" unless cause.nil? || cause.is_a?(String)
      errors << "#{where}.root_cause_basis is required when root_cause is set" if cause.is_a?(String) && !cause.strip.empty? && basis.nil?
      if basis == 'proven'
        unless Array(finding['reproductions']).any? { Reproduction.reproduced?(it) }
          errors << "#{where}.root_cause_basis proven needs a reproduction with verdict reproduced in the finding, or one on the page; set it later with findings edit --root-cause-basis proven"
        end
      elsif !basis.nil? && !ROOT_CAUSE_BASES.include?(basis)
        errors << "#{where}.root_cause_basis #{basis.inspect} not in #{ROOT_CAUSE_BASES.join('|')}"
      end
      errors
    end

    def explained(entry)
      return entry unless entry.is_a?(Hash)

      entry = entry.merge('merged_from' => Array(entry['merged_from']).map { explained(it) }) if entry.key?('merged_from')
      return entry unless entry.key?('discussion')

      rest = entry.except('discussion')
      entry.key?('explanation') ? rest : rest.merge('explanation' => entry['discussion'])
    end

    def normalize(doc)
      return doc unless doc.is_a?(Hash)

      doc.merge(doc.slice('findings', 'dropped').transform_values { |list| Array(list).map { explained(it) } })
    end

    def leak_entries(findings)
      Array(findings).flat_map { |finding| LEAK_FIELDS.map { ["#{finding['id']} #{it}", finding[it]] } }
    end

    def written?(text)
      MARKER_BLOCKS.reduce(text.to_s) { |rest, kind| rest.gsub(/<!-- #{kind}:start ([a-z0-9-]+) -->.*?<!-- #{kind}:end \1 -->/m, '') }.match?(/\S/)
    end
  end
end
