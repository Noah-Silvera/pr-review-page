require_relative 'finding_identity'

module GenerateReviewArtifact
  module Dismissed
    module_function

    def match?(finding, docs)
      subject = FindingIdentity.normalize(finding['subject'])
      return false if subject.empty?

      docs.any? { dismissed?(it) && it['file'].to_s == finding['file'].to_s && FindingIdentity.normalize(it['subject']) == subject }
    end

    def dismissed?(doc)
      doc['source'] != 'github' && doc['decision'] == 'dropped' && !doc['dropped_at'].nil? && doc['deleted_on_github_at'].nil?
    end
  end
end
