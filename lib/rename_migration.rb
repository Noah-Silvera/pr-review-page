require 'fileutils'
require_relative 'plugin_info'

module GenerateReviewArtifact
  module RenameMigration
    @warned = {}

    BASES = { 'XDG_CONFIG_HOME' => '.config', 'XDG_STATE_HOME' => '.local/state', 'XDG_CACHE_HOME' => '.cache' }.freeze

    module_function

    def run(env: ENV, home: Dir.home, out: $stderr)
      BASES.each do |variable, default|
        base = env[variable] || File.join(home, default)
        call(File.join(base, PluginInfo::FORMER_NAME), File.join(base, PluginInfo::NAME), out:)
      end
    end

    def call(old, new, out: $stderr)
      return new unless File.directory?(old)

      FileUtils.mkdir_p(File.dirname(new))
      begin
        File.rename(old, new) unless File.exist?(new)
      rescue SystemCallError
        nil
      end
      merge(old, new, out) if File.directory?(old) && File.directory?(new)
      new
    end

    def merge(old, new, out)
      left = File.open(new) do |lock|
        lock.flock(File::LOCK_EX)
        File.directory?(old) ? fold(old, new) : []
      end
      return if left.empty? || @warned[old]

      @warned[old] = true
      out.puts "review-page: kept #{old}: #{left.size} of its files also exist in #{new}, which wins; " \
               "move or delete them by hand: #{left.first(3).join(', ')}#{left.size > 3 ? ', …' : ''}"
    end

    def fold(from, to)
      left = Dir.children(from).sort.flat_map do |name|
        source = File.join(from, name)
        target = File.join(to, name)
        if !File.exist?(target) && !File.symlink?(target)
          File.rename(source, target)
          []
        elsif real_dir?(source) && real_dir?(target)
          fold(source, target)
        else
          [source]
        end
      end
      Dir.rmdir(from) if Dir.empty?(from)
      left
    end

    def real_dir?(path) = File.directory?(path) && !File.symlink?(path)
  end
end
