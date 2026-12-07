require 'json'
require 'fileutils'
require_relative 'github'

module GenerateReviewArtifact
  module PluginInfo
    NAME = 'pr-review-page'.freeze
    FORMER_NAME = 'framework-review-page'.freeze
    LIB = __dir__
    MANIFESTS = ['../.claude-plugin/plugin.json'].freeze
    CACHED = %r{\A(?<plugins>.+/plugins)/cache/(?<marketplace>[^/]+)/(?<plugin>[^/]+)/[^/]+/lib\z}
    DAY = 86_400

    module_function

    def manifest_path(lib: LIB) = MANIFESTS.map { File.expand_path(it, lib) }.find { File.file?(it) }

    def identity(lib: LIB)
      path = manifest_path(lib:)
      path && JSON.parse(File.read(path)).slice('name', 'repository')
    end

    def version(lib: LIB)
      path = manifest_path(lib:)
      path && JSON.parse(File.read(path))['version']
    end

    def install(lib: LIB)
      match = File.expand_path(lib).match(CACHED)
      match && { plugins_dir: match[:plugins], marketplace: match[:marketplace], plugin: match[:plugin] }
    end

    def update(lib: LIB, version: version(lib:), gh: GitHub.method(:run_gh), cache: default_cache, now: Time.now)
      where = install(lib:)
      found = where && version && latest(where, gh, cache, now)
      return nil unless found && newer?(found, version)

      plugin = "#{where[:plugin]}@#{where[:marketplace]}"
      { 'latest' => found, 'version' => version, 'commands' => ["/plugin marketplace update #{where[:marketplace]}", "/plugin update #{plugin}"] }
    end

    def latest(where, gh, cache, now)
      source = read_json(File.join(where[:plugins_dir], 'known_marketplaces.json'))&.dig(where[:marketplace], 'source')
      case source && source['source']
      when 'directory' then directory_version(source['path'], where[:plugin])
      when 'github' then cached_github_version(source, where[:plugin], gh, cache, now)
      end
    rescue JSON::ParserError, SystemCallError
      nil
    end

    def directory_version(path, plugin)
      dir = plugin_dir(read_json(File.join(path, '.claude-plugin', 'marketplace.json')), plugin)
      dir && read_json(File.join(path, dir, '.claude-plugin', 'plugin.json'))&.dig('version')
    end

    def cached_github_version(source, plugin, gh, cache, now)
      key = "#{source['repo']}@#{source['ref']}"
      saved = read_json(cache)
      return saved['latest'] if saved && saved['key'] == key && now.to_i - saved['checked_at'].to_i < DAY

      found = github_version(source, plugin, gh)
      FileUtils.mkdir_p(File.dirname(cache))
      File.write(cache, JSON.generate('key' => key, 'checked_at' => now.to_i, 'latest' => found))
      found
    end

    def github_version(source, plugin, gh)
      dir = plugin_dir(JSON.parse(github_text(source, '.claude-plugin/marketplace.json', gh)), plugin)
      dir && JSON.parse(github_text(source, File.join(dir, '.claude-plugin', 'plugin.json').delete_prefix('./'), gh))['version']
    rescue GitHubError
      nil
    end

    def github_text(source, path, gh)
      query = source['ref'] ? "?ref=#{source['ref']}" : ''
      JSON.parse(gh.call(['api', "repos/#{source['repo']}/contents/#{path}#{query}"], nil))['content'].to_s.unpack1('m')
    end

    def plugin_dir(marketplace, plugin)
      entry = Array(marketplace && marketplace['plugins']).find { it['name'] == plugin }
      entry && entry['source'].is_a?(String) ? entry['source'] : nil
    end

    def read_json(path) = File.file?(path) ? JSON.parse(File.read(path)) : nil

    def config_dir = File.join(ENV['XDG_CONFIG_HOME'] || File.expand_path('~/.config'), NAME)

    def state_dir = File.join(ENV['XDG_STATE_HOME'] || File.expand_path('~/.local/state'), NAME)

    def cache_dir = File.join(ENV['XDG_CACHE_HOME'] || File.expand_path('~/.cache'), NAME)

    def default_cache = File.join(state_dir, 'update-check.json')

    def newer?(left, right) = (parts(left) <=> parts(right)) == 1

    def parts(version) = version.to_s.split('.').map(&:to_i)
  end
end
