require 'json'
require 'open3'
require_relative 'config'

module GenerateReviewArtifact
  class RepoConfig
    TEAM_FILE = '.review-page.json'.freeze

    KEYS = {
      'repro.runner' => { kind: :enum, values: %w[auto command none], default: 'none', about: 'how reproduction specs run; none = off' },
      'repro.classifier' => { kind: :enum, values: %w[rspec exit_code], default: 'exit_code', about: 'how a reproduction run is judged' },
      'repro.guidance' => { kind: :string, default: nil, about: "where this repo's spec-writing guidance lives" }
    }.freeze

    attr_reader :repo

    def initialize(repo, checkout: Dir.pwd, keys: KEYS)
      @repo = repo
      @checkout = checkout
      @keys = keys
    end

    def self.nest(path, value) = path.split('.').reverse.reduce(value) { |inner, part| { part => inner } }

    def self.dig(hash, path) = path.split('.').reduce(hash) { |node, part| node.is_a?(Hash) ? node[part] : nil }

    def self.merge(base, over)
      base.merge(over) { |_key, a, b| a.is_a?(Hash) && b.is_a?(Hash) ? merge(a, b) : b }
    end

    def self.leaves(hash, prefix = nil)
      hash.flat_map do |key, value|
        path = [prefix, key].compact.join('.')
        value.is_a?(Hash) && value.any? ? leaves(value, path) : [path]
      end
    end

    def value(key) = self.class.dig(merged, key)

    def layers
      @layers ||= [default_layer, *team_layer, user_layer]
    end

    def explain
      known = @keys.map do |key, spec|
        layer = layers.reverse.find { !self.class.dig(it[:values], key).nil? }
        { key:, value: layer && self.class.dig(layer[:values], key), layer: layer && layer[:name], source: layer && layer[:source], about: spec[:about] }
      end
      unknown = layers.flat_map do |layer|
        self.class.leaves(layer[:values]).reject { @keys.key?(it) }.map { |key| { key:, layer: layer[:name], source: layer[:source] } }
      end
      { known:, unknown: }
    end

    def team_note
      return "team file: #{team_path}" if team_path && !team_skip
      return "team file #{team_path} skipped: #{team_skip}" if team_skip

      "no #{TEAM_FILE} found from #{@checkout}"
    end

    private

    def merged = layers.reduce({}) { |acc, layer| self.class.merge(acc, layer[:values]) }

    def default_layer
      values = @keys.reduce({}) { |acc, (key, spec)| spec[:default].nil? ? acc : self.class.merge(acc, self.class.nest(key, spec[:default])) }
      { name: 'default', source: 'built in', values:, skipped: nil }
    end

    def team_layer
      return [] unless team_path

      return [{ name: 'repo file', source: team_path, values: {}, skipped: team_skip }] if team_skip

      [{ name: 'repo file', source: team_path, values: read_json(team_path), skipped: nil }]
    end

    def user_layer
      repos = Config.values['repos']
      values = repos.is_a?(Hash) && repos[repo].is_a?(Hash) ? repos[repo] : {}
      { name: 'user config', source: "repos.#{repo} in #{Config.path}", values:, skipped: nil }
    end

    def read_json(path)
      parsed = JSON.parse(File.read(path))
      raise Config::Invalid, "#{path}: expected a JSON object" unless parsed.is_a?(Hash)

      parsed
    rescue JSON::ParserError => e
      raise Config::Invalid, "#{path}: #{e.message}"
    end

    def team_path
      return @team_path if defined?(@team_path)

      root = checkout_root
      file = root && File.join(root, TEAM_FILE)
      @team_path = file && File.file?(file) ? file : nil
    end

    def team_skip
      return @team_skip if defined?(@team_skip)

      @team_skip = team_path && origin_mismatch
    end

    def checkout_root
      dir = File.expand_path(@checkout)
      loop do
        return dir if File.exist?(File.join(dir, '.git')) || File.exist?(File.join(dir, '.jj'))

        parent = File.dirname(dir)
        return nil if parent == dir

        dir = parent
      end
    end

    def origin_mismatch
      out, status = Open3.capture2e('git', '-C', checkout_root, 'remote', 'get-url', 'origin')
      return nil unless status.success?

      match = out.strip.match(%r{github\.com[:/]([^/\s]+)/([^/\s]+?)(?:\.git)?/?\z})
      return nil unless match

      actual = "#{match[1]}/#{match[2]}"
      actual.casecmp?(repo) ? nil : "checkout is #{actual}"
    rescue Errno::ENOENT
      nil
    end
  end
end
