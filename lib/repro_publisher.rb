require 'json'
require 'open3'
require_relative 'config'

module GenerateReviewArtifact
  class ReproPublisher
    class Error < StandardError; end

    def self.configured(script: Config.value('repro_publish_script', 'REPRO_PUBLISH_SCRIPT')) = script && File.exist?(script) ? new(script:) : nil

    def initialize(script: Config.value('repro_publish_script', 'REPRO_PUBLISH_SCRIPT'))
      @script = script
    end

    def preview(number, finding) = call('preview', number.to_s, finding, '--json')

    def publish(number, finding, sha) = call('publish', number.to_s, finding, '--expect-sha', sha, '--json')

    private

    def call(*args)
      raise Error, "repro publishing is not set up on this machine (no publish script at #{@script.inspect})" unless File.exist?(@script)

      out, err, status = Open3.capture3('bash', @script, *args)
      raise Error, err.strip.lines.map { it.strip.sub(/\Arefused: /, '') }.reject(&:empty?).join('; ') unless status.success?

      JSON.parse(out)
    rescue JSON::ParserError
      raise Error, "#{File.basename(@script)} #{args.first} did not print JSON"
    end
  end
end
