require 'json'
require 'fileutils'
require 'net/http'
require 'socket'
require 'time'
require 'timeout'
require_relative 'config'
require_relative 'site'
require_relative 'server_binary'
require_relative 'service'

module GenerateReviewArtifact
  class Serve
    class Error < Site::Unreachable; end

    IDLE_SECONDS = 900
    READY_TRIES = 100

    attr_reader :state_dir

    def initialize(state_dir: self.class.default_state_dir, binary: nil, idle: IDLE_SECONDS)
      @state_dir = state_dir
      @binary = binary
      @idle = idle
    end

    def self.default_state_dir
      File.join(ENV['XDG_STATE_HOME'] || File.expand_path('~/.local/state'), 'framework-review-page')
    end

    def binary
      @binary ||= configured_binary || pinned_or_local_binary
    end

    def pinned_or_local_binary
      unpinned = nil
      pinned = begin
        pinned_binary
      rescue ServerBinary::Unpinned => e
        unpinned = e
        nil
      end
      pinned || local_binary || (raise unpinned if unpinned)
    end

    def local_binary
      [File.expand_path('~/.local/bin/review-site'), which('review-site')].compact.find { File.executable?(it) && !File.directory?(it) }
    end

    def configured_binary = [ENV['REVIEW_SITE_BIN'], Config.values['server_bin']].compact.find { File.executable?(it) && !File.directory?(it) }

    def pinned_binary
      manifest = ENV['REVIEW_PAGE_SERVER_JSON']
      ServerBinary.new(manifest_path: manifest, state_dir:).path if manifest && File.file?(manifest)
    end

    def status
      info = read_record
      return nil unless info && alive?(info['pid']) && healthy?(info['port'])

      info(info)
    end

    def start
      FileUtils.mkdir_p(state_dir)
      locked do
        if (running = status)
          running.merge(started: false)
        else
          launch.merge(started: true)
        end
      end
    end

    def service
      @service ||= Service.new(port: stable_port, command: [RbConfig.ruby, File.expand_path('main.rb', __dir__)])
    end

    def ensure_running
      return start[:url] unless service_installed?

      service.refresh
      url = "http://127.0.0.1:#{stable_port}"
      raise Error, "the installed review page service did not answer at #{url}; run `serve uninstall` to go back to starting on demand" unless healthy?(stable_port)

      url
    end

    def install_service
      FileUtils.mkdir_p(state_dir)
      raise Error, 'no review-site binary to run: see the config keys server_bin / REVIEW_SITE_BIN' unless binary
      stop
      wait_port_free
      service.install
      url = "http://127.0.0.1:#{stable_port}"
      raise Error, "the service was installed but did not answer at #{url}: #{log_tail}" unless wait_healthy(stable_port)

      url
    end

    def uninstall_service = service.uninstall

    def service_installed?
      Service.new(port: 0, command: []).installed?
    rescue Service::Unavailable
      false
    end

    def exec_server
      bin = binary or raise Error, 'no review-site binary found: set REVIEW_SITE_BIN or server_bin in the config file, or put review-site in ~/.local/bin'
      FileUtils.mkdir_p(state_dir)
      exec(bin, *server_args(stable_port))
    end

    def stop
      info = read_record
      FileUtils.rm_f(record_path)
      return false unless info && alive?(info['pid']) && healthy?(info['port'])

      Process.kill('TERM', info['pid'])
      true
    rescue Errno::ESRCH
      false
    end

    private

    def record_path = File.join(state_dir, 'server.json')
    def log_path = File.join(state_dir, 'server.log')

    def read_record
      JSON.parse(File.read(record_path))
    rescue Errno::ENOENT, JSON::ParserError
      nil
    end

    def info(record) = { port: record['port'], pid: record['pid'], url: "http://127.0.0.1:#{record['port']}" }

    def alive?(pid)
      Process.kill(0, pid)
      true
    rescue Errno::ESRCH
      false
    rescue Errno::EPERM
      true
    end

    def healthy?(port)
      res = Net::HTTP.start('127.0.0.1', port, open_timeout: 1, read_timeout: 2) { it.get('/healthz', 'Host' => "127.0.0.1:#{port}") }
      res.is_a?(Net::HTTPSuccess)
    rescue SystemCallError, IOError, Timeout::Error, SocketError
      false
    end

    def locked
      File.open(File.join(state_dir, 'start.lock'), File::CREAT | File::RDWR) do |lock|
        Timeout.timeout(15) { lock.flock(File::LOCK_EX) }
        yield
      end
    rescue Timeout::Error
      raise Error, "another start has held #{File.join(state_dir, 'start.lock')} for 15 s"
    end

    def launch
      bin = binary
      raise Error, "no review-site binary found: set REVIEW_SITE_BIN or server_bin in the config file, or put review-site in ~/.local/bin" unless bin && File.executable?(bin)
      port = stable_port
      File.write(log_path, '')
      pid = Process.spawn(bin, *server_args(port), in: :close, out: log_path, err: [log_path, 'a'], pgroup: true)
      Process.detach(pid)
      wait_ready(pid, port)
      File.write(record_path, JSON.generate('port' => port, 'pid' => pid, 'started_at' => Time.now.utc.iso8601, 'binary' => bin))
      { port:, pid:, url: "http://127.0.0.1:#{port}" }
    end

    def server_args(port)
      ['--bind', "127.0.0.1:#{port}", '--allow-host', "127.0.0.1:#{port}", '--allow-host', "localhost:#{port}",
       '--idle-exit', @idle.to_s, '--db', File.join(state_dir, 'reviews.sqlite3')]
    end

    def wait_healthy(port)
      READY_TRIES.times do
        return true if healthy?(port)

        sleep 0.05
      end
      false
    end

    def wait_ready(pid, port)
      READY_TRIES.times do
        return if healthy?(port)
        raise Error, "review-site exited at start: #{log_tail}" unless alive?(pid) && !zombie?(pid)

        sleep 0.05
      end
      Process.kill('TERM', pid) rescue nil
      raise Error, "review-site did not answer on port #{port}: #{log_tail}"
    end

    def zombie?(pid)
      File.read("/proc/#{pid}/stat")[/\) (\w)/, 1] == 'Z'
    rescue SystemCallError
      false
    end

    def log_tail = File.read(log_path).lines.last(5).join.strip

    def port_path = File.join(state_dir, 'port')

    def stable_port
      saved = File.read(port_path).to_i if File.file?(port_path)
      port = saved if saved&.positive? && (service_installed? || port_free?(saved))
      port ||= free_port
      File.write(port_path, port.to_s)
      port
    end

    def wait_port_free
      saved = File.read(port_path).to_i if File.file?(port_path)
      return unless saved&.positive?

      50.times do
        return if port_free?(saved)

        sleep 0.1
      end
    end

    def port_free?(port)
      TCPServer.new('127.0.0.1', port).close
      true
    rescue SystemCallError
      false
    end

    def free_port
      server = TCPServer.new('127.0.0.1', 0)
      server.addr[1]
    ensure
      server&.close
    end

    def which(name)
      ENV['PATH'].to_s.split(File::PATH_SEPARATOR).map { File.join(it, name) }.find { File.executable?(it) }
    end
  end
end
