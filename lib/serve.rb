require 'json'
require 'fileutils'
require 'net/http'
require 'socket'
require 'time'
require 'timeout'
require_relative 'config'
require_relative 'plugin_info'
require_relative 'site'
require_relative 'server_binary'
require_relative 'service'

module GenerateReviewArtifact
  class Serve
    class Error < Site::Unreachable; end

    IDLE_SECONDS = 900
    READY_TRIES = 100
    DEFAULT_HOST = '127.0.0.1'.freeze
    REVIEW_COMMAND = ['claude', '-p', "/#{PluginInfo::NAME}:review {key}"].freeze
    ROUND_COMMAND = ['claude', '-p', "/#{PluginInfo::NAME}:round {key}"].freeze

    attr_reader :state_dir

    def initialize(state_dir: self.class.default_state_dir, binary: nil, idle: IDLE_SECONDS, home: Dir.home)
      @state_dir = state_dir
      @binary = binary
      @idle = idle
      @home = home
    end

    def self.default_state_dir
      PluginInfo.state_dir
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
      return service_status if service_installed?

      info = read_record
      return nil unless info && alive?(info['pid']) && healthy?(info['port'], record_host(info))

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
      @service ||= Service.new(port: listen_port, host: listen_host, command: cli_command, home: @home)
    end

    def service_status = (healthy?(listen_port, listen_host) ? { port: listen_port, pid: nil, url: listen_url, service: true } : nil)

    def cli_command = [RbConfig.ruby, File.expand_path('main.rb', __dir__)]

    def bind_setting = Config.dig('server', 'bind')

    def listen_host = bind_setting ? bind_setting.rpartition(':').first.delete('[]') : DEFAULT_HOST

    def listen_port = bind_setting ? bind_setting.rpartition(':').last.to_i : stable_port

    def listen_url = url_for(listen_host, listen_port)

    def ensure_running
      return start[:url] unless service_installed?

      service.refresh
      url = listen_url
      raise Error, "the installed review page service did not answer at #{url}; run `serve uninstall` to go back to starting on demand" unless healthy?(listen_port, listen_host)

      url
    end

    def install_service
      FileUtils.mkdir_p(state_dir)
      raise Error, 'no review-site binary to run: see the config keys server_bin / REVIEW_SITE_BIN' unless binary
      service_probe.retire_former
      stop
      wait_port_free
      service.install
      url = listen_url
      raise Error, "the service was installed but did not answer at #{url}: #{log_tail}" unless wait_healthy(listen_port, listen_host)

      url
    end

    def uninstall_service = service.uninstall

    def restart
      if service_installed?
        service.refresh || service.restart
        url = listen_url
        raise Error, "the service was restarted but did not answer at #{url}: #{log_tail}" unless wait_healthy(listen_port, listen_host)

        return url
      end
      raise Error, 'no review server is running here: nothing to restart' unless stop

      wait_port_free
      start[:url]
    end

    def refresh_service
      return install_service if service_probe.former_installed?

      service_installed? && service.outdated? && service.refresh
    end

    def service_installed?
      service_probe.installed?
    rescue Service::Unavailable
      false
    end

    def service_probe = Service.new(port: 0, command: [], home: @home)

    def exec_server
      bin = binary or raise Error, 'no review-site binary found: set REVIEW_SITE_BIN or server_bin in the config file, or put review-site in ~/.local/bin'
      FileUtils.mkdir_p(state_dir)
      exec(bin, *server_args(listen_host, listen_port))
    end

    def stop
      info = read_record
      FileUtils.rm_f(record_path)
      return false unless info && alive?(info['pid']) && healthy?(info['port'], record_host(info))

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

    def record_host(record) = record['host'] || DEFAULT_HOST

    def authority(host, port) = "#{host.include?(':') ? "[#{host}]" : host}:#{port}"

    def url_for(host, port) = "http://#{authority(host, port)}"

    def info(record) = { port: record['port'], pid: record['pid'], url: url_for(record_host(record), record['port']) }

    def alive?(pid)
      Process.kill(0, pid)
      true
    rescue Errno::ESRCH
      false
    rescue Errno::EPERM
      true
    end

    def healthy?(port, host = listen_host)
      allowed = allow_hosts(host, port)
      own = authority(host, port)
      res = Net::HTTP.start(host, port, open_timeout: 1, read_timeout: 2) { it.get('/healthz', 'Host' => allowed.include?(own) ? own : allowed.first) }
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
      host = listen_host
      port = listen_port
      File.write(log_path, '')
      pid = Process.spawn(bin, *server_args(host, port), in: :close, out: log_path, err: [log_path, 'a'], pgroup: true)
      Process.detach(pid)
      wait_ready(pid, host, port)
      File.write(record_path, JSON.generate('host' => host, 'port' => port, 'pid' => pid, 'started_at' => Time.now.utc.iso8601, 'binary' => bin))
      { port:, pid:, url: url_for(host, port) }
    end

    def allow_hosts(host, port)
      configured = Config.dig('server', 'allow_hosts')
      configured.is_a?(Array) && configured.any? ? configured : [authority(host, port), "localhost:#{port}"]
    end

    def server_args(host, port)
      ['--bind', authority(host, port), *allow_hosts(host, port).flat_map { ['--allow-host', it] },
       '--idle-exit', @idle.to_s, '--db', Config.dig('server', 'db') || File.join(state_dir, 'reviews.sqlite3'),
       *backup_args, *watch_args, *dispatch_args]
    end

    def backup_args
      dir, keep, on = %w[dir keep on].map { Config.dig('server', 'backup', it) }
      [*(['--backup-dir', dir.to_s] if dir), *(['--backup-keep', keep.to_s] if keep), *('--no-backup' if on == false)]
    end

    def watch_args
      interval = Config.dig('watch', 'interval')
      [*(['--watch-interval', interval.to_s] if interval), *Array(Config.dig('watch', 'repos')).flat_map { ['--watch-repo', it] }]
    end

    def dispatch_args
      settle = Config.dig('dispatch', 'round_settle')
      review_settle = Config.dig('dispatch', 'review_settle')
      sync = [*cli_command, 'sync', '--key', '{key}']
      status = [*cli_command, 'round', 'status', '{key}']
      review = Config.dig('dispatch', 'review_command') || REVIEW_COMMAND
      round = Config.dig('dispatch', 'round_command') || ROUND_COMMAND
      [*(['--round-settle', settle.to_s] if settle), *(['--review-settle', review_settle.to_s] if review_settle), '--state-dir', state_dir, '--sync-command', JSON.generate(sync), '--round-status-command', JSON.generate(status),
       '--review-command', JSON.generate(review), '--round-command', JSON.generate(round)]
    end

    def wait_healthy(port, host = listen_host)
      READY_TRIES.times do
        return true if healthy?(port, host)

        sleep 0.05
      end
      false
    end

    def wait_ready(pid, host, port)
      READY_TRIES.times do
        return if healthy?(port, host)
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
      saved = bind_setting ? listen_port : (File.read(port_path).to_i if File.file?(port_path))
      return unless saved&.positive?

      50.times do
        return if port_free?(saved, listen_host)

        sleep 0.1
      end
    end

    def port_free?(port, host = DEFAULT_HOST)
      TCPServer.new(host, port).close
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
