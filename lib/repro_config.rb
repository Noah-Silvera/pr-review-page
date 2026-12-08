require_relative 'commands'
require_relative 'repo_config'

module GenerateReviewArtifact
  class ReproUsage < StandardError; end

  class ReproConfig
    Refused = Commands::Refused

    def initialize(repo, checkout:, override: {})
      @repo = repo
      @info = RepoConfig.new(repo, checkout:)
      @override = override
    end

    def value(key)
      over = RepoConfig.dig(@override, key)
      over.nil? ? @info.value(key) : over
    end

    def runner = value('repro.runner')
    def classifier = value('repro.classifier')
    def setup = value('repro.setup') || []
    def test_command = value('repro.test_command')
    def command = value('repro.command')
    def timeout = value('repro.timeout')

    def display_command(spec_path, argv = nil)
      return value('repro.display_command')&.gsub(/\{(?:spec_)?path\}/, spec_path) unless argv

      argv.map { it.gsub(/\{(?:spec_)?(?:path|file)\}/, spec_path) }.join(' ')
    end

    def reproduction_command(argv)
      return nil unless argv
      raise Refused, "this reproduction has its own command, which only repro.runner auto runs; #{@repo} uses #{runner}" unless runner == 'auto'
      raise Refused, "repro.classifier junit reads the JUnit XML report written to {report}, but this reproduction's command has no {report}" if classifier == 'junit' && argv.none? { it.include?('{report}') }

      argv
    end

    def ready!
      raise Refused, "reproductions are not set up for #{@repo}: see config show --repo #{@repo}" if runner == 'none'

      key = runner == 'auto' ? 'repro.test_command' : 'repro.command'
      raise Refused, "repro.runner is #{runner} but #{key} is not set for #{@repo}" if value(key).nil?

      raise Refused, "#{key} must be a non-empty list of strings" unless string_list?(value(key)) && !value(key).empty?
      raise Refused, "repro.classifier junit reads the JUnit XML report the command writes to {report}, but #{key} has no {report}" if classifier == 'junit' && value(key).none? { it.include?('{report}') }
      raise Refused, 'repro.setup must be a list of lists of strings' unless setup.is_a?(Array) && setup.all? { string_list?(it) && it.any? }
      raise Refused, 'repro.timeout must be a positive whole number' unless timeout.is_a?(Integer) && timeout.positive?

      self
    end

    private

    def string_list?(list) = list.is_a?(Array) && list.all?(String)
  end
end
