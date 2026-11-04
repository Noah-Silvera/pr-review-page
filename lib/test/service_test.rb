require 'minitest/autorun'
require 'tmpdir'
require_relative '../service'

class ServiceTest < Minitest::Test
  Ok = Struct.new(:success?)

  def setup
    @home = Dir.mktmpdir
    @calls = []
    @works = true
  end

  def teardown = FileUtils.remove_entry(@home)

  def runner = ->(*args) { @calls << args; [@works ? '' : 'nope', Ok.new(@works)] }

  def service(platform: :linux, port: 4567, host: '127.0.0.1', command: ['/usr/bin/ruby', '/opt/main.rb'], env: { 'PATH' => '/usr/bin:/bin' })
    GenerateReviewArtifact::Service.new(port:, host:, command:, platform:, home: @home, env:, runner:, uid: 501)
  end

  def unit(name) = File.read(File.join(@home, '.config', 'systemd', 'user', name))

  def test_install_writes_a_socket_on_loopback_and_a_service_that_runs_serve_exec
    service.install

    assert_includes unit('framework-review-page.socket'), "ListenStream=127.0.0.1:4567\n"
    assert_includes unit('framework-review-page.socket'), 'WantedBy=sockets.target'
    assert_includes unit('framework-review-page.socket'), "FreeBind=yes\n"
    assert_includes unit('framework-review-page.service'), "Requires=framework-review-page.socket\nAfter=framework-review-page.socket\n"
    assert_includes unit('framework-review-page.service'), 'WantedBy=default.target'
    assert_includes unit('framework-review-page.service'), "ExecStart=/usr/bin/ruby /opt/main.rb serve exec\n"
    assert_includes unit('framework-review-page.service'), %(Environment="PATH=/usr/bin:/bin")
    assert_equal [%w[systemctl --user show-environment], %w[systemctl --user daemon-reload],
                  %w[systemctl --user enable --now framework-review-page.socket],
                  %w[systemctl --user enable --now framework-review-page.service]], @calls
  end

  def test_a_configured_host_is_what_the_socket_listens_on
    service(host: '10.0.0.5').install

    assert_includes unit('framework-review-page.socket'), "ListenStream=10.0.0.5:4567\n"
  end

  def test_an_ipv6_host_is_bracketed_in_the_socket
    service(host: '::1').install

    assert_includes unit('framework-review-page.socket'), "ListenStream=[::1]:4567\n"
  end

  def test_paths_with_spaces_are_quoted_for_systemd
    service(command: ['/opt/my ruby/bin/ruby', '/opt/main.rb']).install

    assert_includes unit('framework-review-page.service'), 'ExecStart="/opt/my ruby/bin/ruby" /opt/main.rb serve exec'
  end

  def test_only_the_named_environment_is_passed_on
    service(env: { 'PATH' => '/p', 'SECRET' => 'x', 'REVIEW_SITE_BIN' => '/bin/rs' }).install

    text = unit('framework-review-page.service')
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

  def test_current_follows_the_command_and_refresh_rewrites_and_restarts
    service.install
    assert service.current?
    moved = service(command: ['/usr/bin/ruby', '/opt/new/main.rb'])
    refute moved.current?
    @calls.clear

    assert moved.refresh
    assert moved.current?
    assert_includes unit('framework-review-page.service'), '/opt/new/main.rb'
    assert_includes @calls, %w[systemctl --user restart framework-review-page.socket]
    assert_includes @calls, %w[systemctl --user enable --now framework-review-page.service]
    refute moved.refresh
  end

  def test_restart_restarts_the_socket_and_starts_the_service
    service.install
    @calls.clear

    assert service.restart
    assert_equal [%w[systemctl --user stop framework-review-page.service], %w[systemctl --user restart framework-review-page.socket],
                  %w[systemctl --user enable --now framework-review-page.service]], @calls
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
    assert_includes @calls, %w[systemctl --user disable --now framework-review-page.socket]
    assert_includes @calls, %w[systemctl --user disable --now framework-review-page.service]
    refute service.uninstall
  end

  def test_macos_writes_a_launch_agent_with_a_listeners_socket
    service(platform: :macos).install
    plist = File.read(File.join(@home, 'Library', 'LaunchAgents', 'com.framework.review-page.plist'))

    assert_includes plist, '<key>Listeners</key>'
    assert_includes plist, '<key>RunAtLoad</key><true/>'
    assert_includes plist, '<key>SockNodeName</key><string>127.0.0.1</string>'
    assert_includes plist, '<key>SockServiceName</key><string>4567</string>'
    assert_includes plist, '<string>serve</string>'
    assert_includes plist, '<string>exec</string>'
    assert_includes @calls, ['launchctl', 'bootstrap', 'gui/501', File.join(@home, 'Library', 'LaunchAgents', 'com.framework.review-page.plist')]
  end

  def test_a_configured_host_is_what_launchd_listens_on
    service(platform: :macos, host: '10.0.0.5').install

    assert_includes File.read(File.join(@home, 'Library', 'LaunchAgents', 'com.framework.review-page.plist')), '<key>SockNodeName</key><string>10.0.0.5</string>'
  end
end
