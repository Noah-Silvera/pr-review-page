require 'json'
require_relative 'plugin_info'

module GenerateReviewArtifact
  module Config
    class Invalid < StandardError; end

    module_function

    def path
      File.join(PluginInfo.config_dir, 'config.json')
    end

    def value(key, env_var, default = nil)
      ENV[env_var] || values[key] || default
    end

    def dig(*path) = path.reduce(values) { |node, part| node.is_a?(Hash) ? node[part] : nil }

    def values
      file = path
      return {} unless File.file?(file)

      JSON.parse(File.read(file))
    rescue JSON::ParserError => e
      raise Invalid, "#{file}: #{e.message}"
    end
  end
end
