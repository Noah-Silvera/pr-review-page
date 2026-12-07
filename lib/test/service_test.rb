require 'minitest/autorun'
require 'tmpdir'
require_relative '../service'

class ServiceTest < Minitest::Test
  Ok = Struct.new(:success?)

  def setup
    @home = Dir.mktmpdir
    @calls = []
    @works = true
    @ruby = File.join(@home, 'ruby')
    @main = File.join(@home, 'main.rb')
    FileUtils.touch([@ruby, @main])
  end

  def teardown = FileUtils.remove_entry(@home)

  def runner = ->(*args) { @calls << args; [@works ? '' : 'nope', Ok.new(@works)] }

  def service(platform: :linux, port: 4567, host: '127.0.0.1', command: [@ruby, @main], env: { 'PATH' => '/usr/bin:/bin' }, version: '0.2.0')
    GenerateReviewArtifact::Service.new(port:, host:, command:, platform:, home: @home, env:, runner:, uid: 501, version:)
  end

  def copy(name)
    path = File.join(@home, name)
    FileUtils.touch(path)
    [@ruby, path]
  end

  def plist = File.read(File.join(@home, 'Library', 'LaunchAgents', 'pr-review-page.plist'))

  def unit(name) = File.read(File.join(@home, '.config', 'systemd', 'user', name))

  def test_install_writes_a_socket_on_loopback_and_a_service_that_runs_serve_exec
    service.install

    assert_includes unit('pr-review-page.socket'), "ListenStream=127.0.0.1:4567\n"
    assert_includes unit('pr-review-page.socket'), 'WantedBy=sockets.target'
    assert_includes unit('pr-review-page.socket'), "FreeBind=yes\n"
    assert_includes unit('pr-review-page.service'), "Requires=pr-review-page.socket\nAfter=pr-review-page.socket\n"
    assert_includes unit('pr-review-page.service'), 'WantedBy=default.target'
    assert_includes unit('pr-review-page.service'), "ExecStart=#{@ruby} #{@main} serve exec\n"
    assert_includes unit('pr-review-page.service'), %(Environment="PATH=/usr/bin:/bin")
    assert_equal [%w[systemctl --user show-environment], %w[systemctl --user daemon-reload],
                  %w[systemctl --user enable --now pr-review-page.socket],
                  %w[systemctl --user enable --now pr-review-page.service]], @calls
  end

  def test_a_configured_host_is_what_the_socket_listens_on
    service(host: '10.0.0.5').install

    assert_includes unit('pr-review-page.socket'), "ListenStream=10.0.0.5:4567\n"
  end

  def test_an_ipv6_host_is_bracketed_in_the_socket
    service(host: '::1').install

    assert_includes unit('pr-review-page.socket'), "ListenStream=[::1]:4567\n"
  end

  def test_paths_with_spaces_are_quoted_for_systemd
    service(command: ['/opt/my ruby/bin/ruby', '/opt/main.rb']).install

    assert_includes unit('pr-review-page.service'), 'ExecStart="/opt/my ruby/bin/ruby" /opt/main.rb serve exec'
  end

  def test_only_the_named_environment_is_passed_on
    service(env: { 'PATH' => '/p', 'SECRET' => 'x', 'REVIEW_SITE_BIN' => '/bin/rs' }).install

    text = unit('pr-review-page.service')
    assert_includes text, 'Environment="REVIEW_SITE_BIN=/bin/rs"'
    refute_includes text, 'SECRET'
  end

  def test_no_service_manager_is_unavailable_and_writes_nothing
    @works = false
    error = assert_raises(GenerateReviewArtifact::Service::Unavailable) { service.install }

    assert_match(/starts on demand instead/, error.message)
    refute service.installed?
  end

  def test_an_unsupported_platform_is_unavailable
    assert_raises(GenerateReviewArtifact::Service::Unavailable) { service(platform: nil).install }
  end

  def test_units_are_stamped_with_the_version_that_wrote_them
    service.install

    assert unit('pr-review-page.service').start_with?("# review-page 0.2.0\n")
    assert unit('pr-review-page.socket').start_with?("# review-page 0.2.0\n")
  end

  def test_a_newer_version_rewrites_the_units_and_restarts
    service.install
    newer = service(command: copy('new.rb'), version: '0.10.0')
    refute newer.current?
    @calls.clear

    assert newer.refresh
    assert newer.current?
    assert_includes unit('pr-review-page.service'), "#{@home}/new.rb"
    assert_includes @calls, %w[systemctl --user restart pr-review-page.socket pr-review-page.service]
    refute newer.refresh
  end

  def test_an_unattended_process_leaves_an_older_service_alone
    service.install
    @calls.clear

    refute service(command: copy('new.rb'), version: '0.10.0', env: { 'PATH' => '/usr/bin:/bin', 'REVIEW_PAGE_UNATTENDED' => '1' }).refresh
    assert_includes unit('pr-review-page.service'), @main
    assert_empty @calls
  end

  def test_another_copy_of_the_same_version_leaves_the_units_alone
    service.install
    before = unit('pr-review-page.service')
    @calls.clear

    refute service(command: copy('other.rb'), env: { 'PATH' => '/elsewhere' }).refresh
    assert_equal before, unit('pr-review-page.service')
    assert_empty @calls
  end

  def test_an_older_version_leaves_the_units_alone
    service(version: '0.3.0').install
    @calls.clear

    refute service(command: copy('old.rb'), port: 5000).refresh
    assert_empty @calls
  end

  def test_a_unit_whose_command_is_gone_is_rewritten_by_any_version
    service(command: copy('gone.rb'), version: '0.3.0').install
    File.delete(File.join(@home, 'gone.rb'))

    assert service.refresh
    assert_includes unit('pr-review-page.service'), "ExecStart=#{@ruby} #{@main} serve exec"
  end

  def test_the_same_version_rewrites_the_units_for_a_new_address
    service.install

    assert service(command: copy('other.rb'), port: 5000).refresh
    assert_includes unit('pr-review-page.socket'), "ListenStream=127.0.0.1:5000\n"
  end

  def test_an_unstamped_unit_is_taken_over_once
    service.install
    path = File.join(@home, '.config', 'systemd', 'user', 'pr-review-page.service')
    File.write(path, File.read(path).sub("# review-page 0.2.0\n", ''))

    assert service(command: copy('other.rb')).refresh
    refute service.refresh
  end

  def test_a_copy_that_cannot_tell_its_version_leaves_a_stamped_unit_alone
    service.install

    refute service(command: copy('other.rb'), version: nil).refresh
  end

  def test_macos_another_copy_of_the_same_version_leaves_the_agent_alone
    service(platform: :macos).install
    @calls.clear

    refute service(platform: :macos, command: copy('other.rb'), env: { 'PATH' => '/elsewhere' }).refresh
    assert service(platform: :macos, command: copy('newer.rb'), version: '0.2.1').refresh
    assert_includes plist, "<string>#{@home}/newer.rb</string>"
  end

  def test_a_take_over_keeps_the_installed_users_environment
    service(env: { 'PATH' => '/home/me/bin:/usr/bin', 'XDG_STATE_HOME' => '/home/me/state', 'REVIEW_PAGE_SERVER_JSON' => '/old/server.json' }).install
    newer = service(command: copy('new.rb'), version: '0.3.0',
                    env: { 'PATH' => '/usr/bin', 'XDG_STATE_HOME' => '/tmp/state', 'REVIEW_PAGE_SERVER_JSON' => '/new/server.json', 'REVIEW_SITE_BIN' => '/new/rs' })

    assert newer.refresh
    text = unit('pr-review-page.service')
    assert_includes text, 'Environment="PATH=/home/me/bin:/usr/bin"'
    assert_includes text, 'Environment="XDG_STATE_HOME=/home/me/state"'
    assert_includes text, 'Environment="REVIEW_PAGE_SERVER_JSON=/new/server.json"'
    assert_includes text, 'Environment="REVIEW_SITE_BIN=/new/rs"'
    assert_includes text, "#{@home}/new.rb"
    refute newer.refresh
  end

  def test_a_take_over_of_a_unit_without_a_path_uses_the_callers
    service(env: {}).install

    assert service(command: copy('new.rb'), version: '0.3.0', env: { 'PATH' => '/usr/bin' }).refresh
    assert_includes unit('pr-review-page.service'), 'Environment="PATH=/usr/bin"'
  end

  def test_install_records_the_callers_environment_again
    service(env: { 'PATH' => '/old' }).install
    service(env: { 'PATH' => '/new' }).install

    assert_includes unit('pr-review-page.service'), 'Environment="PATH=/new"'
  end

  def test_macos_a_take_over_keeps_the_installed_path
    service(platform: :macos, env: { 'PATH' => '/home/me/bin:/usr/bin' }).install

    assert service(platform: :macos, command: copy('new.rb'), version: '0.3.0', env: { 'PATH' => '/usr/bin' }).refresh
    assert_includes plist, '<key>PATH</key><string>/home/me/bin:/usr/bin</string>'
  end

  def test_restart_restarts_the_socket_and_the_service_as_one_job
    service.install
    @calls.clear

    assert service.restart
    assert_equal [%w[systemctl --user restart pr-review-page.socket pr-review-page.service]], @calls
  end

  def test_a_restart_that_cannot_take_the_port_back_logs_who_holds_it_and_starts_again_until_it_can
    starts = 0
    healing = lambda do |*args|
      @calls << args
      case args
      in ['systemctl', '--user', 'restart', *] then ['Job failed', Ok.new(false)]
      in ['ss', *] then ["ESTAB 0 0 127.0.0.1:4567 127.0.0.1:50000 users:((\"stray\",pid=9,fd=3))\n", Ok.new(true)]
      in ['systemctl', '--user', 'start', *] then starts += 1; ['', Ok.new(starts == 3)]
      else ['', Ok.new(true)]
      end
    end
    slept = []
    healer = GenerateReviewArtifact::Service.new(port: 4567, command: [@ruby, @main], platform: :linux, home: @home, runner: healing, sleeper: ->(s) { slept << s })

    assert healer.restart
    assert_equal ['logger', '-t', 'pr-review-page',
                  'restart could not listen on 127.0.0.1:4567 again; holding the port: ESTAB 0 0 127.0.0.1:4567 127.0.0.1:50000 users:(("stray",pid=9,fd=3))'],
                 @calls.find { it.first == 'logger' }
    assert_equal ['ss', '-Htanp', 'sport = :4567'], @calls[1]
    assert_equal 3, @calls.count { it[0..2] == %w[systemctl --user reset-failed] }
    assert_equal [1, 1, 1], slept
  end

  def test_a_restart_that_never_gets_the_port_back_gives_up_and_says_so
    failing = ->(*args) { @calls << args; ['', Ok.new(!args.include?('restart') && !args.include?('start'))] }
    healer = GenerateReviewArtifact::Service.new(port: 4567, command: [@ruby, @main], platform: :linux, home: @home, runner: failing, sleeper: ->(_) {})

    refute healer.restart
    assert_includes @calls.find { it.first == 'logger' }.last, 'holding the port: nothing ss can see'
    assert_equal GenerateReviewArtifact::Service::RESTART_TRIES, @calls.count { it[0..2] == %w[systemctl --user start] }
  end

  def test_outdated_is_true_only_for_an_installed_unit_stamped_with_an_older_version
    refute service(version: '0.3.0').outdated?
    service(version: '0.2.0').install
    refute service(version: '0.2.0').outdated?
    refute service(version: '0.1.0').outdated?
    refute service(version: nil).outdated?
    assert service(version: '0.2.1').outdated?
    assert service(version: '0.10.0').outdated?
  end

  def test_outdated_is_true_for_an_installed_unit_with_no_stamp
    service(version: nil).install

    assert service(version: '0.2.0').outdated?
  end

  def test_refresh_does_nothing_when_not_installed
    refute service.refresh
    assert_empty @calls
  end

  def test_uninstall_removes_the_units
    service.install
    @calls.clear

    assert service.uninstall
    refute service.installed?
    assert_includes @calls, %w[systemctl --user disable --now pr-review-page.socket]
    assert_includes @calls, %w[systemctl --user disable --now pr-review-page.service]
    refute service.uninstall
  end

  def test_macos_writes_a_launch_agent_with_a_listeners_socket
    service(platform: :macos).install
    assert_includes plist, '<key>Listeners</key>'
    assert_includes plist, '<key>RunAtLoad</key><true/>'
    assert_includes plist, '<key>SockNodeName</key><string>127.0.0.1</string>'
    assert_includes plist, '<key>SockServiceName</key><string>4567</string>'
    assert_includes plist, '<string>serve</string>'
    assert_includes plist, '<string>exec</string>'
    assert_includes @calls, ['launchctl', 'bootstrap', 'gui/501', File.join(@home, 'Library', 'LaunchAgents', 'pr-review-page.plist')]
  end

  def test_a_configured_host_is_what_launchd_listens_on
    service(platform: :macos, host: '10.0.0.5').install

    assert_includes plist, '<key>SockNodeName</key><string>10.0.0.5</string>'
  end

  def test_units_under_the_former_name_are_stopped_and_removed
    dir = File.join(@home, '.config', 'systemd', 'user')
    FileUtils.mkdir_p(dir)
    FileUtils.touch(%w[socket service].map { File.join(dir, "framework-review-page.#{it}") })

    assert service.former_installed?
    assert service.retire_former
    assert_equal [%w[systemctl --user disable --now framework-review-page.service],
                  %w[systemctl --user disable --now framework-review-page.socket],
                  %w[systemctl --user daemon-reload]], @calls
    assert_empty Dir.children(dir)
    refute service.retire_former
  end

  def test_the_former_launch_agent_is_booted_out_and_removed
    agents = File.join(@home, 'Library', 'LaunchAgents')
    FileUtils.mkdir_p(agents)
    FileUtils.touch(File.join(agents, 'com.framework.review-page.plist'))

    assert service(platform: :macos).retire_former
    assert_equal [%w[launchctl bootout gui/501/com.framework.review-page]], @calls
    assert_empty Dir.children(agents)
  end
end
