require 'json'
require 'open3'
require 'erb'

module GenerateReviewArtifact
  class GitHubError < StandardError; end

  class GitHub
    MAX_TEXT_BYTES = 400_000

    attr_reader :owner, :name

    def initialize(repo, runner: GitHub.method(:run_gh))
      @owner, @name = repo.split('/', 2)
      @runner = runner
    end

    def self.run_gh(args, input)
      out, err, status = Open3.capture3('gh', *args, stdin_data: input.to_s)
      raise GitHubError, "gh #{args.first(4).join(' ')}: #{err.strip}" unless status.success?

      out
    end

    def rest(path, method: 'GET', body: nil)
      args = ['api', '--method', method, repo_path(path)]
      args += ['--input', '-'] if body
      JSON.parse(@runner.call(args, body && JSON.generate(body)))
    end

    def rest_all(path)
      JSON.parse(@runner.call(['api', '--paginate', '--slurp', repo_path(path)], nil)).flatten
    end

    def graphql(query, **variables)
      response = JSON.parse(@runner.call(%w[api graphql --input -], JSON.generate(query:, variables:)))
      raise GitHubError, response['errors'].map { it['message'] }.join('; ') if response['errors']

      response['data']
    end

    def text_at(path, ref)
      file = rest("contents/#{ERB::Util.url_encode(path).gsub('%2F', '/')}?ref=#{ref}")
      return nil unless file.is_a?(Hash) && file['encoding'] == 'base64' && file['size'] <= MAX_TEXT_BYTES

      text = file['content'].unpack1('m').force_encoding('UTF-8')
      text.valid_encoding? && !text.include?("\0") ? text : nil
    rescue GitHubError => e
      raise unless e.message.include?('Not Found')
    end

    private

    def repo_path(path) = "repos/#{@owner}/#{@name}/#{path}"
  end
end
