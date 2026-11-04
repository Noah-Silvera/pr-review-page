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

  def test_newer_compares_numerically
    assert Info.newer?('0.10.0', '0.9.9')
    refute Info.newer?('0.6.9', '0.6.9')
    refute Info.newer?('0.6.8', '0.6.10')
  end
end
