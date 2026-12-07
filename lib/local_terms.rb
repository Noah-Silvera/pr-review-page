require_relative 'config'

module GenerateReviewArtifact
  module LocalTerms
    ENV_NAMES = %w[REVIEW_PAGE_TERMS_FILE GENERATE_REVIEW_ARTIFACT_LOCAL_TERMS].freeze

    module_function

    def load(path = Config.value('terms_file', ENV_NAMES))
      return [] unless path && File.file?(path)

      File.readlines(path, chomp: true).reject { it.strip.empty? || it.start_with?('#') }.uniq
    end

    def problems(entries, terms, pr_text)
      found = entries.to_h { |label, text| [label, terms.select { text.to_s.include?(it) }] }.reject { |_, hits| hits.empty? }
      return [] if found.empty?

      own = pr_text.call.to_s
      found.filter_map do |label, hits|
        hits = hits.reject { own.include?(it) }
        "#{label}: contains #{hits.map { "'#{it}'" }.join(', ')}, which is on the local terms list" if hits.any?
      end
    end
  end
end
