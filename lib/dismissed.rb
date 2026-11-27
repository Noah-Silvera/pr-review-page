module GenerateReviewArtifact
  module Dismissed
    module_function

    def match?(finding, docs)
      subject = normalize(finding['subject'])
      return false if subject.empty?

      docs.any? { dismissed?(it) && it['file'].to_s == finding['file'].to_s && normalize(it['subject']) == subject }
    end

    def dismissed?(doc)
      doc['source'] != 'github' && doc['decision'] == 'dropped' && !doc['dropped_at'].nil? && doc['deleted_on_github_at'].nil?
    end

    def normalize(subject) = subject.to_s.downcase.gsub(/[^[:alnum:]]+/, ' ').strip
  end
end
