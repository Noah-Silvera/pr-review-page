require 'minitest/autorun'
require 'tmpdir'
require 'json'
require 'digest'
require_relative '../server_binary'

class ServerBinaryTest < Minitest::Test
  ServerBinary = GenerateReviewArtifact::ServerBinary
  Status = Struct.new(:success?)
  TARGET = 'x86_64-unknown-linux-musl'.freeze
  BODY = "#!/bin/sh\necho hi\n".freeze

  def setup
    @dir = Dir.mktmpdir
    @state = File.join(@dir, 'state')
    @calls = []
  end

  def teardown = FileUtils.rm_rf(@dir)

  def manifest(sha: Digest::SHA256.hexdigest(BODY))
    path = File.join(@dir, 'server.json')
    File.write(path, JSON.generate('repo' => 'acme/tools', 'tag_prefix' => 'srv-v', 'version' => '1.2.3', 'sha256' => { TARGET => sha }))
    path
  end

  def runner(body: BODY, ok: true)
    lambda do |*args|
      @calls << args
      File.write(File.join(args[args.index('--dir') + 1], "review-site-#{TARGET}"), body) if ok
      ['', ok ? '' : 'not found', Status.new(ok)]
    end
  end

  def binary(manifest_path = manifest, **opts) = ServerBinary.new(manifest_path:, state_dir: @state, target: TARGET, runner: runner, **opts)

  def test_downloads_the_pinned_build_once_and_reuses_it
    first = binary.path
    second = binary.path

    assert_equal first, second
    assert_equal File.join(@state, 'server', '1.2.3', "review-site-#{TARGET}"), first
    assert File.executable?(first)
    assert_equal 1, @calls.size
    assert_equal %w[release download srv-v1.2.3 --repo acme/tools --pattern review-site-x86_64-unknown-linux-musl], @calls.first.first(7)
  end

  def test_a_checksum_mismatch_installs_nothing
    error = assert_raises(ServerBinary::Error) { ServerBinary.new(manifest_path: manifest, state_dir: @state, target: TARGET, runner: runner(body: 'tampered')).path }

    assert_match(/checksum mismatch/, error.message)
    refute File.exist?(File.join(@state, 'server', '1.2.3', "review-site-#{TARGET}"))
  end

  def test_no_pinned_checksum_refuses_to_download
    error = assert_raises(ServerBinary::Error) { binary(manifest(sha: nil)).path }

    assert_match(/pins no checksum/, error.message)
    assert_match(%r{in server/ of a checkout of acme/tools, then `review-page config set server_bin <checkout>/server/target/release/review-site`}, error.message)
    assert_empty @calls
  end

  def test_a_download_failure_says_why
    error = assert_raises(ServerBinary::Error) { ServerBinary.new(manifest_path: manifest, state_dir: @state, target: TARGET, runner: runner(ok: false)).path }

    assert_match(/failed: not found/, error.message)
  end

  def test_a_modified_cached_binary_is_fetched_again
    path = binary.path
    File.write(path, 'corrupt')
    File.chmod(0o755, path)

    assert_equal BODY, File.read(binary.path)
    assert_equal 2, @calls.size
  end

  def test_an_unsupported_platform_points_at_server_bin
    error = assert_raises(ServerBinary::Error) { ServerBinary.new(manifest_path: manifest, state_dir: @state, target: nil, runner: runner).path }

    assert_match(/server_bin/, error.message)
  end

  def test_the_error_is_an_unreachable_site_error_so_the_cli_exits_3
    assert_operator ServerBinary::Error, :<, GenerateReviewArtifact::Site::Unreachable
  end
end
