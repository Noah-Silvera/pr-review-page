require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'json'
require_relative '../plugin_info'

class PluginInfoTest < Minitest::Test
  Info = GenerateReviewArtifact::PluginInfo

  def setup = @tmp = Dir.mktmpdir

  def teardown = FileUtils.remove_entry(@tmp)

  def manifest(dir, version)
    FileUtils.mkdir_p(File.join(dir, '.claude-plugin'))
    File.write(File.join(dir, '.claude-plugin', 'plugin.json'), JSON.generate('name' => Info::NAME, 'version' => version))
  end

  def test_the_version_of_this_checkout_is_its_plugin_manifest
    manifest_file = File.expand_path("../../../plugins/#{Info::NAME}/.claude-plugin/plugin.json", __dir__)

    assert_equal JSON.parse(File.read(manifest_file))['version'], Info.version
  end

  def test_an_installed_copy_reads_the_manifest_beside_its_lib
    root = File.join(@tmp, '.claude', 'plugins', 'cache', 'acme', Info::NAME, '1.2.3')
    FileUtils.mkdir_p(File.join(root, 'lib'))
    manifest(root, '1.2.3')

    assert_equal '1.2.3', Info.version(lib: File.join(root, 'lib'))
  end

  def test_no_manifest_is_no_version
    assert_nil Info.version(lib: File.join(@tmp, 'lib'))
  end

  def test_an_installed_copy_knows_its_marketplace
    lib = File.join(@tmp, '.claude', 'plugins', 'cache', 'acme', Info::NAME, '1.2.3', 'lib')

    assert_equal({ plugins_dir: File.join(@tmp, '.claude', 'plugins'), marketplace: 'acme', plugin: Info::NAME }, Info.install(lib:))
  end

  def test_a_checkout_is_not_an_install
    assert_nil Info.install(lib: File.join(@tmp, 'fw-ai', 'lib', 'review-page'))
  end

  def cached_copy(marketplace: 'acme', version: '1.2.3')
    @plugins = File.join(@tmp, '.claude', 'plugins')
    root = File.join(@plugins, 'cache', marketplace, Info::NAME, version)
    FileUtils.mkdir_p(File.join(root, 'lib'))
    manifest(root, version)
    File.join(root, 'lib')
  end

  def known(source) = File.write(File.join(@plugins, 'known_marketplaces.json'), JSON.generate('acme' => { 'source' => source }))

  def marketplace(dir, latest)
    FileUtils.mkdir_p(File.join(dir, '.claude-plugin'))
    File.write(File.join(dir, '.claude-plugin', 'marketplace.json'), JSON.generate('plugins' => [{ 'name' => Info::NAME, 'source' => "./plugins/#{Info::NAME}" }]))
    manifest(File.join(dir, 'plugins', Info::NAME), latest)
  end

  def fake_gh(latest, fail: false)
    @gh_calls = []
    lambda do |args, _input|
      @gh_calls << args
      raise GenerateReviewArtifact::GitHubError, 'gh api: offline' if fail

      body = if args[1].include?('marketplace.json')
               { 'plugins' => [{ 'name' => Info::NAME, 'source' => "./plugins/#{Info::NAME}" }] }
             else
               { 'name' => Info::NAME, 'version' => latest }
             end
      JSON.generate('content' => [JSON.generate(body)].pack('m'))
    end
  end

  def update(lib, gh: fake_gh('9.9.9'), now: Time.at(1_000_000)) = Info.update(lib:, gh:, cache: File.join(@tmp, 'update-check.json'), now:)

  def test_a_directory_marketplace_with_a_newer_version_is_an_update
    lib = cached_copy
    known('source' => 'directory', 'path' => File.join(@tmp, 'market'))
    marketplace(File.join(@tmp, 'market'), '1.3.0')

    assert_equal({ 'latest' => '1.3.0', 'version' => '1.2.3',
                   'commands' => ['/plugin marketplace update acme', "/plugin update #{Info::NAME}@acme"] }, update(lib))
  end

  def test_the_same_version_is_no_update
    lib = cached_copy
    known('source' => 'directory', 'path' => File.join(@tmp, 'market'))
    marketplace(File.join(@tmp, 'market'), '1.2.3')

    assert_nil update(lib)
  end

  def test_a_github_marketplace_is_asked_once_a_day
    lib = cached_copy
    known('source' => 'github', 'repo' => 'acme/tools', 'ref' => 'stable')
    gh = fake_gh('1.4.0')

    assert_equal '1.4.0', update(lib, gh:)['latest']
    assert_equal ['api', 'repos/acme/tools/contents/.claude-plugin/marketplace.json?ref=stable'], @gh_calls.first
    assert_equal ['api', "repos/acme/tools/contents/plugins/#{Info::NAME}/.claude-plugin/plugin.json?ref=stable"], @gh_calls.last
    assert_equal '1.4.0', update(lib, gh:, now: Time.at(1_000_000 + 86_399))['latest']
    assert_equal 2, @gh_calls.size
    update(lib, gh:, now: Time.at(1_000_000 + 86_400))
    assert_equal 4, @gh_calls.size
  end

  def test_github_failing_is_no_update_and_waits_a_day
    lib = cached_copy
    known('source' => 'github', 'repo' => 'acme/tools')
    gh = fake_gh(nil, fail: true)

    assert_nil update(lib, gh:)
    assert_nil update(lib, gh:, now: Time.at(1_000_000 + 60))
    assert_equal 1, @gh_calls.size
  end

  def test_a_checkout_an_unknown_source_or_unreadable_files_are_no_update
    assert_nil update(File.join(@tmp, 'fw-ai', 'lib', 'review-page'))
    lib = cached_copy
    assert_nil update(lib)
    known('source' => 'git', 'url' => 'https://example.com/tools.git')
    assert_nil update(lib)
    File.write(File.join(@plugins, 'known_marketplaces.json'), '{not json')
    assert_nil update(lib)
  end

  def test_newer_compares_numerically
    assert Info.newer?('0.10.0', '0.9.9')
    refute Info.newer?('0.6.9', '0.6.9')
    refute Info.newer?('0.6.8', '0.6.10')
  end
end
