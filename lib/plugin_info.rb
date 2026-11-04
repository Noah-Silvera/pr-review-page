require 'json'

module GenerateReviewArtifact
  module PluginInfo
    NAME = 'framework-review-page'.freeze
    LIB = __dir__
    MANIFESTS = ['../.claude-plugin/plugin.json', "../../plugins/#{NAME}/.claude-plugin/plugin.json"].freeze
    CACHED = %r{\A(?<plugins>.+/plugins)/cache/(?<marketplace>[^/]+)/(?<plugin>[^/]+)/[^/]+/lib\z}

    module_function

    def manifest_path(lib: LIB) = MANIFESTS.map { File.expand_path(it, lib) }.find { File.file?(it) }

    def version(lib: LIB)
      path = manifest_path(lib:)
      path && JSON.parse(File.read(path))['version']
    end

    def install(lib: LIB)
      match = File.expand_path(lib).match(CACHED)
      match && { plugins_dir: match[:plugins], marketplace: match[:marketplace], plugin: match[:plugin] }
    end

    def newer?(left, right) = (parts(left) <=> parts(right)) == 1

    def parts(version) = version.to_s.split('.').map(&:to_i)
  end
end
