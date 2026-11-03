require 'minitest/autorun'
require 'tmpdir'
require 'json'
require 'rbconfig'
require_relative '../site'
require_relative '../serve'

class ServeTest < Minitest::Test
  Serve = GenerateReviewArtifact::Serve

  FAKE_SERVER = <<~RUBY.freeze
    require 'socket'
    args = ARGV.dup
    File.write(ENV.fetch('FAKE_ARGS'), args.join(' '))
    bind = args[args.index('--bind') + 1]
    host, port = bind.split(':')
    server = TCPServer.new(host, port.to_i)
    loop do
      c = server.accept
      c.gets
      c.print "HTTP/1.1 200 OK\\r\\nContent-Length: 2\\r\\nConnection: close\\r\\n\\r\\nok"
      c.close
    end
  RUBY

  def setup
    @dir = Dir.mktmpdir
    @state = File.join(@dir, 'state')
    @bin = File.join(@dir, 'fake-review-site')
    File.write(@bin, "#!#{RbConfig.ruby}\n#{FAKE_SERVER}")
    File.chmod(0o755, @bin)
    @args_file = File.join(@dir, 'args.txt')
    ENV['FAKE_ARGS'] = @args_file
    @pids = []
  end

  def teardown
    @pids.each { |pid| Process.kill('KILL', pid) rescue nil }
    ENV.delete('FAKE_ARGS')
    FileUtils.rm_rf(@dir)
  end

  def serve(binary: @bin, **opts) = Serve.new(state_dir: @state, binary:, **opts)

  def started(serve)
    serve.start.tap { @pids << it[:pid] }
  end

  def test_start_runs_the_binary_on_a_free_loopback_port_and_records_it
    info = started(serve)
    args = File.read(@args_file)

    assert_match(/\Ahttp:\/\/127\.0\.0\.1:\d+\z/, info[:url])
    assert_equal true, info[:started]
    assert_includes args, "--bind 127.0.0.1:#{info[:port]}"
    assert_includes args, "--allow-host 127.0.0.1:#{info[:port]}"
    assert_includes args, "--allow-host localhost:#{info[:port]}"
    assert_includes args, '--idle-exit 900'
    assert_includes args, "--db #{File.join(@state, 'reviews.sqlite3')}"
    assert_equal({ 'port' => info[:port], 'pid' => info[:pid] }, JSON.parse(File.read(File.join(@state, 'server.json'))).slice('port', 'pid'))
  end

  def test_start_twice_keeps_the_running_server
    first = started(serve)
    second = serve.start

    assert_equal first[:pid], second[:pid]
    assert_equal false, second[:started]
  end

  def test_a_stale_record_with_a_dead_process_is_replaced
    FileUtils.mkdir_p(@state)
    File.write(File.join(@state, 'server.json'), JSON.generate('port' => 1, 'pid' => 2_999_999))
    info = started(serve)

    assert_equal true, info[:started]
    refute_equal 1, info[:port]
  end

  def test_status_is_nil_when_nothing_runs_and_the_info_when_something_does
    assert_nil serve.status
    info = started(serve)

    assert_equal info[:url], serve.status[:url]
  end

  def test_stop_ends_the_server_and_forgets_it
    info = started(serve)

    assert_equal true, serve.stop
    Process.wait(info[:pid]) rescue nil
    assert_nil serve.status
    refute File.exist?(File.join(@state, 'server.json'))
    assert_equal false, serve.stop
  end

  def test_a_restart_keeps_the_same_port_so_old_links_work
    first = started(serve)
    serve.stop
    Process.wait(first[:pid]) rescue nil
    second = started(serve)

    assert_equal first[:port], second[:port]
    assert_equal first[:port].to_s, File.read(File.join(@state, 'port'))
  end

  def test_a_saved_port_that_is_taken_is_replaced
    taken = TCPServer.new('127.0.0.1', 0)
    FileUtils.mkdir_p(@state)
    File.write(File.join(@state, 'port'), taken.addr[1].to_s)
    info = started(serve)

    refute_equal taken.addr[1], info[:port]
    assert_equal info[:port].to_s, File.read(File.join(@state, 'port'))
  ensure
    taken&.close
  end

  def test_two_starts_at_once_make_one_server
    infos = 2.times.map { Thread.new { serve.start } }.map(&:value)
    @pids.concat(infos.map { it[:pid] })

    assert_equal 1, infos.map { it[:pid] }.uniq.size
    assert_equal 1, infos.count { it[:started] }
  end

  def test_no_binary_is_an_unreachable_error_that_says_how_to_fix_it
    error = assert_raises(GenerateReviewArtifact::Site::Unreachable) { serve(binary: File.join(@dir, 'missing')).start }

    assert_match(/no review-site binary/, error.message)
    assert_match(/REVIEW_SITE_BIN|server_bin/, error.message)
  end

  def test_a_binary_that_exits_at_once_is_an_error_with_the_log
    bad = File.join(@dir, 'bad')
    File.write(bad, "#!/bin/sh\necho boom >&2\nexit 2\n")
    File.chmod(0o755, bad)
    error = assert_raises(GenerateReviewArtifact::Site::Unreachable) { serve(binary: bad).start }

    assert_includes error.message, 'boom'
    refute File.exist?(File.join(@state, 'server.json'))
  end

  def test_the_binary_comes_from_the_environment_then_the_config
    ENV['REVIEW_SITE_BIN'] = @bin
    assert_equal @bin, Serve.new(state_dir: @state).binary
  ensure
    ENV.delete('REVIEW_SITE_BIN')
  end

  def test_a_pinned_manifest_is_used_when_nothing_is_configured
    manifest = File.join(@dir, 'server.json')
    File.write(manifest, '{}')
    seen = nil
    klass = GenerateReviewArtifact::ServerBinary
    original = klass.method(:new)
    klass.define_singleton_method(:new) { |**args| seen = args; Struct.new(:path).new('/pinned/review-site') }
    ENV['REVIEW_PAGE_SERVER_JSON'] = manifest

    assert_equal '/pinned/review-site', Serve.new(state_dir: @state).binary
    assert_equal manifest, seen[:manifest_path]
  ensure
    klass.define_singleton_method(:new, original)
    ENV.delete('REVIEW_PAGE_SERVER_JSON')
  end

  def with_unpinned_manifest
    manifest = File.join(@dir, 'server.json')
    File.write(manifest, '{}')
    klass = GenerateReviewArtifact::ServerBinary
    original = klass.method(:new)
    klass.define_singleton_method(:new) { |**| raise GenerateReviewArtifact::ServerBinary::Unpinned, 'server.json pins no checksum' }
    ENV['REVIEW_PAGE_SERVER_JSON'] = manifest
    yield
  ensure
    klass.define_singleton_method(:new, original)
    ENV.delete('REVIEW_PAGE_SERVER_JSON')
  end

  def test_a_manifest_with_no_checksum_falls_back_to_a_local_binary
    home = ENV['HOME']
    FileUtils.mkdir_p(File.join(@dir, 'home', '.local', 'bin'))
    local = File.join(@dir, 'home', '.local', 'bin', 'review-site')
    FileUtils.cp(@bin, local)
    ENV['HOME'] = File.join(@dir, 'home')
    with_unpinned_manifest { assert_equal local, Serve.new(state_dir: @state).binary }
  ensure
    ENV['HOME'] = home
  end

  def test_a_manifest_with_no_checksum_and_no_local_binary_still_says_so
    home = ENV['HOME']
    ENV['HOME'] = File.join(@dir, 'empty')
    path = ENV['PATH']
    ENV['PATH'] = ''
    with_unpinned_manifest do
      error = assert_raises(GenerateReviewArtifact::ServerBinary::Unpinned) { Serve.new(state_dir: @state).binary }
      assert_match(/pins no checksum/, error.message)
    end
  ensure
    ENV['HOME'] = home
    ENV['PATH'] = path
  end

  def test_an_installed_service_keeps_the_saved_port_even_while_it_is_held
    held = TCPServer.new('127.0.0.1', 0)
    port = held.addr[1]
    FileUtils.mkdir_p(@state)
    File.write(File.join(@state, 'port'), port.to_s)
    s = Serve.new(state_dir: @state, binary: @bin)
    s.define_singleton_method(:service_installed?) { true }

    assert_equal port, s.send(:stable_port)
    assert_equal port.to_s, File.read(File.join(@state, 'port'))
  ensure
    held&.close
  end

  def test_a_taken_saved_port_is_still_replaced_when_no_service_is_installed
    held = TCPServer.new('127.0.0.1', 0)
    FileUtils.mkdir_p(@state)
    File.write(File.join(@state, 'port'), held.addr[1].to_s)
    s = Serve.new(state_dir: @state, binary: @bin)
    s.define_singleton_method(:service_installed?) { false }

    refute_equal held.addr[1], s.send(:stable_port)
  ensure
    held&.close
  end

  def test_the_state_dir_follows_xdg_state_home
    ENV['XDG_STATE_HOME'] = @dir
    assert_equal File.join(@dir, 'framework-review-page'), Serve.new(binary: @bin).state_dir
  ensure
    ENV.delete('XDG_STATE_HOME')
  end

  def test_a_site_with_no_address_starts_the_local_server_lazily_and_once
    calls = 0
    site = GenerateReviewArtifact::Site.new(nil, page_base: nil, starter: -> { calls += 1; 'http://127.0.0.1:5555' })

    assert_equal 0, calls
    assert_equal 'http://127.0.0.1:5555', site.base
    assert_equal 'http://127.0.0.1:5555', site.page_base
    assert_equal 1, calls
  end

  def test_a_site_with_an_address_never_starts_anything
    site = GenerateReviewArtifact::Site.new('http://10.0.0.5:4310/', page_base: 'https://reviews.example.test/', starter: -> { flunk 'started' })

    assert_equal 'http://10.0.0.5:4310', site.base
    assert_equal 'https://reviews.example.test', site.page_base
  end
end
