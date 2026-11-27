module GenerateReviewArtifact
  module FindingIdentity
    module_function

    def normalize(subject) = subject.to_s.downcase.gsub(/[^[:alnum:]]+/, ' ').strip
  end
end
