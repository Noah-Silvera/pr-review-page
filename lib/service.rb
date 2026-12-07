require 'fileutils'
require 'open3'
require 'rbconfig'
require 'shellwords'
require_relative 'plugin_info'
require_relative 'site'

module GenerateReviewArtifact
  # Keeps the review server's port open for the user's service manager, so the first request after a
  # reboot or an idle exit starts the server and an old link keeps working. systemd user units on
  # Linux (a .socket owns the port, a .service runs `serve exec`), a launchd agent on macOS.
  class Service
    class Unavailable < Site::Unreachable; end

    NAME = PluginInfo::NAME
    LABEL = NAME
    FORMER_NAME = PluginInfo::FORMER_NAME
    FORMER_LABEL = 'com.framework.review-page'.freeze
    PASS_THROUGH = %w[PATH XDG_STATE_HOME XDG_CONFIG_HOME REVIEW_PAGE_SERVER_JSON REVIEW_SITE_BIN].freeze
    KEPT = %w[PATH XDG_STATE_HOME XDG_CONFIG_HOME REVIEW_SITE_BIN].freeze
    STAMP = /^(?:# |<!-- )review-page (\S+)(?: -->)?\n/
    RESTART_TRIES = 20

    def self.run(*args)
      Open3.capture2e(*args)
    rescue Errno::ENOENT => e
      [e.message, Struct.new(:success?).new(false)]
    end

    def initialize(port:, command:, host: '127.0.0.1', platform: self.class.platform, home: Dir.home, env: ENV.to_h, runner: self.class.method(:run), uid: Process.uid, version: PluginInfo.version, sleeper: ->(seconds) { sleep seconds })
      @port = port
      @sleeper = sleeper
      @host = host
      @command = command
      @platform = platform
      @home = home
      @env = env
      @runner = runner
      @uid = uid
      @version = version
    end

    def self.platform
      case RbConfig::CONFIG['host_os']
      when /linux/ then :linux
      when /darwin/ then :macos
      end
    end

    def installed? = files.keys.any? { File.file?(it) }

    def current? = files.all? { |path, text| File.file?(path) && File.read(path) == text }

    def outdated?
      installed = installed_text[STAMP, 1]
      installed? && !@version.nil? && (installed.nil? || PluginInfo.newer?(@version, installed))
    end

    def install
      check_manager
      files.each do |path, text|
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, text)
      end
      activate
    end

    def uninstall
      return false unless installed?

      deactivate
      files.each_key { FileUtils.rm_f(it) }
      reload
      true
    end

    def refresh
      return false if @env['REVIEW_PAGE_UNATTENDED'] == '1'
      return false unless installed? && !current? && takes_over?

      @env = @env.merge(installed_environment.slice(*KEPT))
      check_manager
      files.each { |path, text| File.write(path, text) }
      reload
      restart
      true
    end

    def former_files
      case @platform
      when :linux then %w[socket service].map { File.join(@home, '.config', 'systemd', 'user', "#{FORMER_NAME}.#{it}") }
      when :macos then [File.join(@home, 'Library', 'LaunchAgents', "#{FORMER_LABEL}.plist")]
      else []
      end
    end

    def former_installed? = former_files.any? { File.file?(it) }

    def retire_former
      return false unless former_installed?

      case @platform
      when :linux
        sh('systemctl', '--user', 'disable', '--now', "#{FORMER_NAME}.service")
        sh('systemctl', '--user', 'disable', '--now', "#{FORMER_NAME}.socket")
      when :macos
        sh('launchctl', 'bootout', "gui/#{@uid}/#{FORMER_LABEL}")
      end
      former_files.each { FileUtils.rm_f(it) }
      reload
      true
    end

    def files
      case @platform
      when :linux
        dir = File.join(@home, '.config', 'systemd', 'user')
        { File.join(dir, "#{NAME}.socket") => socket_unit, File.join(dir, "#{NAME}.service") => service_unit }
      when :macos
        { File.join(@home, 'Library', 'LaunchAgents', "#{LABEL}.plist") => plist }
      else
        raise Unavailable, "no service manager is supported on #{RbConfig::CONFIG['host_os']}"
      end
    end

    private

    def takes_over?
      return true unless installed_command&.all? { File.exist?(it) }

      installed = installed_text[STAMP, 1]
      return false if installed && (@version.nil? || PluginInfo.newer?(installed, @version))
      return true if @version && (installed.nil? || PluginInfo.newer?(@version, installed))

      files.any? { |path, text| shape(File.file?(path) ? File.read(path) : '') != shape(text) }
    end

    def installed_text = File.file?(files.keys.last) ? File.read(files.keys.last) : ''

    def installed_command
      case @platform
      when :linux
        line = installed_text[/^ExecStart=(.*) serve exec$/, 1]
        line && Shellwords.split(line)
      when :macos
        args = installed_text[%r{<key>ProgramArguments</key>\s*<array>(.*?)</array>}m, 1]
        args && args.scan(%r{<string>(.*?)</string>}).flatten.map { unxml(it) } - %w[serve exec]
      end
    end

    def installed_environment
      case @platform
      when :linux
        installed_text.scan(/^[ \t]*Environment="(.*)"$/).to_h { |(pair)| pair.gsub('\\"', '"').split('=', 2) }
      when :macos
        vars = installed_text[%r{<key>EnvironmentVariables</key>\s*<dict>(.*?)</dict>}m, 1].to_s
        vars.scan(%r{<key>(.*?)</key><string>(.*?)</string>}).to_h { |key, value| [unxml(key), unxml(value)] }
      end
    end

    def shape(text)
      text.sub(STAMP, '').gsub(/^[ \t]*(?:Environment|ExecStart)=.*\n/, '')
          .gsub(%r{<key>(ProgramArguments|EnvironmentVariables)</key>\s*<(array|dict)>.*?</\2>}m, '')
    end

    def stamp = @version ? "# review-page #{@version}\n" : ''

    def environment = PASS_THROUGH.filter_map { |key| @env[key] && [key, @env[key]] }

    def socket_unit
      stamp + <<~UNIT
        [Unit]
        Description=Review page server socket

        [Socket]
        ListenStream=#{@host.include?(':') ? "[#{@host}]" : @host}:#{@port}
        FreeBind=yes

        [Install]
        WantedBy=sockets.target
      UNIT
    end

    def service_unit
      env = environment.map { |key, value| %(Environment="#{key}=#{value.gsub('"', '\"')}"\n) }.join
      stamp + <<~UNIT
        [Unit]
        Description=Review page server
        Requires=#{NAME}.socket
        After=#{NAME}.socket

        [Service]
        #{env.chomp}
        ExecStart=#{@command.map { systemd_quote(it) }.join(' ')} serve exec

        [Install]
        WantedBy=default.target
      UNIT
    end

    def systemd_quote(word) = word.match?(/\A[\w\/.:@%+-]+\z/) ? word : %("#{word.gsub('\\', '\\\\\\\\').gsub('"', '\"')}")

    def plist
      env = environment.map { |key, value| "      <key>#{xml(key)}</key><string>#{xml(value)}</string>\n" }.join
      args = (@command + %w[serve exec]).map { "      <string>#{xml(it)}</string>\n" }.join
      <<~PLIST
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        #{@version && "<!-- review-page #{@version} -->\n"}<plist version="1.0">
        <dict>
          <key>Label</key><string>#{LABEL}</string>
          <key>ProgramArguments</key>
          <array>
        #{args.chomp}
          </array>
          <key>RunAtLoad</key><true/>
          <key>EnvironmentVariables</key>
          <dict>
        #{env.chomp}
          </dict>
          <key>Sockets</key>
          <dict>
            <key>Listeners</key>
            <dict>
              <key>SockNodeName</key><string>#{xml(@host)}</string>
              <key>SockServiceName</key><string>#{@port}</string>
            </dict>
          </dict>
        </dict>
        </plist>
      PLIST
    end

    def xml(text) = text.to_s.gsub('&', '&amp;').gsub('<', '&lt;').gsub('>', '&gt;')

    def unxml(text) = text.gsub('&lt;', '<').gsub('&gt;', '>').gsub('&amp;', '&')

    def check_manager
      files
      ok = case @platform
           when :linux then sh('systemctl', '--user', 'show-environment')
           when :macos then sh('launchctl', 'version')
           end
      raise Unavailable, 'no user service manager answered (systemctl --user / launchctl); the server starts on demand instead' unless ok
    end

    def activate
      case @platform
      when :linux
        sh!('systemctl', '--user', 'daemon-reload')
        sh!('systemctl', '--user', 'enable', '--now', "#{NAME}.socket")
        sh!('systemctl', '--user', 'enable', '--now', "#{NAME}.service")
      when :macos
        sh('launchctl', 'bootout', "gui/#{@uid}/#{LABEL}")
        sh!('launchctl', 'bootstrap', "gui/#{@uid}", files.keys.first)
      end
    end

    def deactivate
      case @platform
      when :linux
        sh('systemctl', '--user', 'disable', '--now', "#{NAME}.service")
        sh('systemctl', '--user', 'disable', '--now', "#{NAME}.socket")
      when :macos
        sh('launchctl', 'bootout', "gui/#{@uid}/#{LABEL}")
      end
    end

    def reload = (sh('systemctl', '--user', 'daemon-reload') if @platform == :linux)

    public

    def restart
      case @platform
      when :linux
        units = ["#{NAME}.socket", "#{NAME}.service"]
        return true if sh('systemctl', '--user', 'restart', *units)

        holders = @runner.call('ss', '-Htanp', "sport = :#{@port}").first.strip
        sh('logger', '-t', NAME, "restart could not listen on #{@host}:#{@port} again; holding the port: #{holders.empty? ? 'nothing ss can see' : holders}")
        return RESTART_TRIES.times.any? {
          @sleeper.call(1)
          sh('systemctl', '--user', 'reset-failed', *units)
          sh('systemctl', '--user', 'start', *units)
        }
      when :macos
        sh('launchctl', 'bootout', "gui/#{@uid}/#{LABEL}")
        sh('launchctl', 'bootstrap', "gui/#{@uid}", files.keys.first)
      end
      true
    end

    private

    def sh(*args) = @runner.call(*args).last.success?

    def sh!(*args)
      out, status = @runner.call(*args)
      raise Unavailable, "#{args.join(' ')}: #{out.strip}" unless status.success?
    end
  end
end
