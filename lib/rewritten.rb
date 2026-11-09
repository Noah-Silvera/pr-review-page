require 'json'

module GenerateReviewArtifact
  module Rewritten
    SHA_TOKEN = /\b\h{7,40}\b/

    module_function

    def prune(data, references)
      return data unless data.key?('rewritten_commits')

      tokens = JSON.generate(references).scan(SHA_TOKEN).map(&:downcase).uniq
      kept = data['rewritten_commits'].select { |commit| tokens.any? { commit['sha'].start_with?(it) } }
      data.merge('rewritten_commits' => kept, 'blobs' => data['blobs'].slice(*blob_keys(data['commits'], kept, data['head'])))
    end

    def blob_keys(commits, kept, head)
      [*Array(commits), *kept].flat_map { |commit| commit['files'].map { it['blob'] } } +
        Array(head && head['files']).flat_map { it.values_at('blob', 'base_blob') }
    end
  end
end
