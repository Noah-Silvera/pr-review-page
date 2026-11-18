require 'fileutils'
require 'json'
require_relative 'config'
require_relative 'plugin_info'

module GenerateReviewArtifact
  module AutoUpdate
    SOURCES = %w[github git].freeze

    module_function

    def apply(lib: PluginInfo::LIB, enabled: enabled?)
      where = enabled && PluginInfo.install(lib:)
      return [] unless where && eligible?(where)

      marketplace = where[:marketplace]
      [
        update(known_path(where)) { it[marketplace] },
        update(settings_path(where)) { |data| data['extraKnownMarketplaces'].then { it.is_a?(Hash) ? it[marketplace] : nil } }
      ].compact
    end

    def applicable?(lib: PluginInfo::LIB)
      where = PluginInfo.install(lib:)
      !where.nil? && eligible?(where)
    end

    def enabled?
      Config.values['auto_update'] == true
    rescue Config::Invalid
      false
    end

    def eligible?(where)
      source = read(known_path(where))&.dig(where[:marketplace], 'source')
      source.is_a?(Hash) && SOURCES.include?(source['source'])
    rescue TypeError
      false
    end

    def known_path(where) = File.join(where[:plugins_dir], 'known_marketplaces.json')

    def settings_path(where) = File.join(File.dirname(where[:plugins_dir]), 'settings.json')

    def update(path)
      data = read(path)
      entry = data && yield(data)
      return nil unless entry.is_a?(Hash) && entry['autoUpdate'] != true

      entry['autoUpdate'] = true
      write(path, data)
      path
    rescue SystemCallError
      nil
    end

    def read(path)
      data = PluginInfo.read_json(path)
      data.is_a?(Hash) ? data : nil
    rescue JSON::ParserError, SystemCallError
      nil
    end

    def write(path, data)
      temp = "#{path}.#{Process.pid}.tmp"
      File.write(temp, "#{JSON.pretty_generate(data)}\n")
      File.chmod(File.stat(path).mode & 0o7777, temp)
      File.rename(temp, path)
    rescue SystemCallError
      FileUtils.rm_f(temp)
      raise
    end
  end
end
