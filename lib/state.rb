require 'json'
require_relative 'github'
require_relative 'plugin_info'

module GenerateReviewArtifact
  class State
    SEGMENT = /\A[A-Za-z0-9._-]+\z/
    KEY = %r{\A([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)/(\d+)\z}
    PULL_URL = %r{\Ahttps://github\.com/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)/pull/(\d+)(?:[/?#].*)?\z}

    attr_reader :key

    def self.base
      File.join(PluginInfo.state_dir, 'reviews')
    end

    def self.split(text)
      match = text.to_s.match(KEY)
      return nil unless match && match.captures.first(2).none? { it.match?(/\A\.+\z/) } && match[3].to_i.positive?

      match.captures
    end

    def self.parse_ref(text, current_repo: -> { run_current_repo })
      text = text.to_s.strip
      case text
      when KEY then key = text
      when PULL_URL then key = "#{$1}/#{$2}/#{$3}"
      when /\A\d+\z/ then key = "#{current_repo.call}/#{text}"
      else raise Commands::Refused, "#{text.inspect} is not owner/repo/number, a pull request URL or a number"
      end
      split(key) ? key : raise(Commands::Refused, "#{text.inspect} is not a valid review reference")
    end

    def self.run_current_repo
      GitHub.run_gh(%w[repo view --json nameWithOwner -q .nameWithOwner], nil).strip
    end

    def self.all
      Dir.glob('*/*/*', base:).filter_map do |relative|
        new(relative) if relative.match?(KEY) && split(relative) && File.directory?(File.join(base, relative))
      end.sort_by(&:key)
    end

    def initialize(key)
      @key = key
      @owner, @repo, @number = self.class.split(key) || raise(Commands::Refused, "#{key.inspect} is not owner/repo/number")
    end

    def dir = File.join(self.class.base, @owner, @repo, @number)

    def url = read('url')&.strip

    def built_head = json('build/review-data.json')&.dig('head', 'sha')

    def checkout_dir = json('checkout.json')&.dig('dir')

    def checkout_head = json('checkout.json')&.dig('head_sha')

    def checkout_files_only? = json('checkout.json')&.dig('files_only') == true

    def live_run
      run = json('live-run.json')
      run.is_a?(Hash) ? run.merge('alive' => alive?(run['pid'])) : nil
    end

    def to_h
      { 'key' => key, 'state_dir' => dir, 'exists' => Dir.exist?(dir), 'url' => url, 'built_head' => built_head,
        'checkout_dir' => checkout_dir, 'live_run' => live_run }
    end

    private

    def read(name)
      File.read(File.join(dir, name))
    rescue Errno::ENOENT, Errno::ENOTDIR
      nil
    end

    def json(name)
      text = read(name)
      text && JSON.parse(text)
    rescue JSON::ParserError
      nil
    end

    def alive?(pid)
      return false unless pid.is_a?(Integer) && pid.positive?

      Process.kill(0, pid)
      true
    rescue Errno::EPERM
      true
    rescue Errno::ESRCH
      false
    end
  end
end
