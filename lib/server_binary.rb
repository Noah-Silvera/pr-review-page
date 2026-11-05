require 'json'
require 'fileutils'
require 'digest'
require 'open3'
require 'rbconfig'
require 'tmpdir'
require_relative 'site'

module GenerateReviewArtifact
  class ServerBinary
    class Error < Site::Unreachable; end

    class Unpinned < Error; end

    ASSET = 'review-site'.freeze

    def initialize(manifest_path:, state_dir:, target: self.class.detect_target, runner: self.class.method(:run_gh))
      @manifest_path = manifest_path
      @state_dir = state_dir
      @target = target
      @runner = runner
    end

    def self.detect_target
      os = RbConfig::CONFIG['host_os']
      cpu = RbConfig::CONFIG['host_cpu']
      arch = cpu =~ /arm64|aarch64/ ? 'aarch64' : (cpu =~ /x86_64|amd64|x64/ ? 'x86_64' : nil)
      return nil unless arch

      case os
      when /linux/ then "#{arch}-unknown-linux-musl"
      when /darwin/ then "#{arch}-apple-darwin"
      end
    end

    def self.run_gh(*args)
      Open3.capture3('gh', *args)
    rescue Errno::ENOENT
      ['', 'gh is not installed', Struct.new(:success?).new(false)]
    end

    def path
      path = File.join(@state_dir, 'server', version, "#{ASSET}-#{target}")
      return path if File.executable?(path) && verified?(path)

      download(path)
    end

    private

    def manifest
      @manifest ||= JSON.parse(File.read(@manifest_path))
    rescue Errno::ENOENT, JSON::ParserError => e
      raise Error, "cannot read #{@manifest_path}: #{e.message}"
    end

    def version = manifest.fetch('version')

    def target
      @target or raise Error, "no review server build for #{RbConfig::CONFIG['host_os']} on #{RbConfig::CONFIG['host_cpu']}: set server_bin in the config file"
    end

    def expected_sha
      manifest.dig('sha256', target) or raise Unpinned,
                                             "server.json pins no checksum for #{target} at #{version}: refusing to download an unchecked binary. " \
                                             'No server release is published for this plugin version yet; build one with `cargo build --release` ' \
                                             'in servers/review-page of a fw-ai checkout, then `review-page config set server_bin <checkout>/servers/review-page/target/release/review-site`'
    end

    def verified?(file) = Digest::SHA256.file(file).hexdigest == expected_sha

    def download(dest)
      expected = expected_sha
      FileUtils.mkdir_p(File.dirname(dest))
      Dir.mktmpdir('fetch', File.dirname(dest)) do |tmp|
        out, err, status = @runner.call('release', 'download', "#{manifest.fetch('tag_prefix')}#{version}", '--repo', manifest.fetch('repo'),
                                        '--pattern', "#{ASSET}-#{target}", '--dir', tmp)
        raise Error, "gh release download #{manifest.fetch('tag_prefix')}#{version} failed: #{(err.to_s.strip.empty? ? out : err).strip}" unless status.success?

        got = File.join(tmp, "#{ASSET}-#{target}")
        actual = File.file?(got) ? Digest::SHA256.file(got).hexdigest : nil
        raise Error, "checksum mismatch for #{target} #{version}: expected #{expected}, got #{actual.inspect}; nothing installed" unless actual == expected

        File.chmod(0o755, got)
        File.rename(got, dest)
      end
      dest
    end
  end
end
