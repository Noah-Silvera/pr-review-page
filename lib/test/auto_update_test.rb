require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'json'
require_relative '../auto_update'

class AutoUpdateTest < Minitest::Test
  AU = GenerateReviewArtifact::AutoUpdate
  NAME = GenerateReviewArtifact::PluginInfo::NAME

  def setup
    @tmp = Dir.mktmpdir
    @claude = File.join(@tmp, '.claude')
    @plugins = File.join(@claude, 'plugins')
    @lib = File.join(@plugins, 'cache', 'acme', NAME, '1.0.0', 'lib')
    FileUtils.mkdir_p(@lib)
    @known = File.join(@plugins, 'known_marketplaces.json')
    @settings = File.join(@claude, 'settings.json')
  end

  def teardown
    File.chmod(0o700, @plugins)
    FileUtils.remove_entry(@tmp)
  end

  def github(extra = {}) = { 'source' => { 'source' => 'github', 'repo' => 'acme/tools' }, 'lastUpdated' => 'yesterday' }.merge(extra)

  def write(path, data) = File.write(path, data.is_a?(String) ? data : JSON.pretty_generate(data))

  def read(path) = JSON.parse(File.read(path))

  def apply(enabled: true) = AU.apply(lib: @lib, enabled:)

  def test_a_github_entry_gets_auto_update_and_keeps_everything_else
    other = { 'source' => { 'source' => 'github', 'repo' => 'o/p' } }
    write(@known, { 'acme' => github('installLocation' => '/x'), 'other' => other })

    assert_equal [@known], apply
    assert_equal({ 'acme' => github('installLocation' => '/x', 'autoUpdate' => true), 'other' => other }, read(@known))
    assert_equal "#{JSON.pretty_generate(read(@known))}\n", File.read(@known)
  end

  def test_a_git_entry_is_also_updated
    write(@known, { 'acme' => { 'source' => { 'source' => 'git', 'url' => 'https://example.test/a.git' } } })

    assert_equal [@known], apply
    assert_equal true, read(@known).dig('acme', 'autoUpdate')
  end

  def test_a_second_run_changes_nothing
    write(@known, { 'acme' => github })
    apply
    before = File.read(@known)

    assert_equal [], apply
    assert_equal before, File.read(@known)
  end

  def test_a_directory_source_is_left_alone
    write(@known, { 'acme' => { 'source' => { 'source' => 'directory', 'path' => '/src' } } })
    write(@settings, { 'extraKnownMarketplaces' => { 'acme' => { 'source' => { 'source' => 'directory' } } } })

    assert_equal [], apply
    refute read(@known)['acme'].key?('autoUpdate')
    refute read(@settings)['extraKnownMarketplaces']['acme'].key?('autoUpdate')
  end

  def test_an_unknown_marketplace_or_a_malformed_entry_is_left_alone
    write(@known, { 'someone-else' => github })

    assert_equal [], apply
    write(@known, { 'acme' => 'github' })

    assert_equal [], apply
    assert_equal({ 'acme' => 'github' }, read(@known))
  end

  def test_a_declared_settings_entry_gets_auto_update_and_keeps_other_keys
    declared = { 'source' => { 'source' => 'github', 'repo' => 'acme/tools' } }
    write(@known, { 'acme' => github })
    write(@settings, { 'theme' => 'dark', 'extraKnownMarketplaces' => { 'acme' => declared, 'x' => { 'a' => 1 } } })

    assert_equal [@known, @settings], apply
    assert_equal({ 'theme' => 'dark', 'extraKnownMarketplaces' => { 'acme' => declared.merge('autoUpdate' => true), 'x' => { 'a' => 1 } } }, read(@settings))
  end

  def test_settings_without_the_marketplace_are_not_touched
    write(@known, { 'acme' => github })
    write(@settings, { 'theme' => 'dark', 'extraKnownMarketplaces' => { 'x' => { 'a' => 1 } } })
    before = File.read(@settings)

    assert_equal [@known], apply
    assert_equal before, File.read(@settings)
    write(@settings, { 'theme' => 'dark' })
    before = File.read(@settings)
    apply

    assert_equal before, File.read(@settings)
  end

  def test_settings_alone_are_updated_when_the_known_entry_is_already_on
    write(@known, { 'acme' => github('autoUpdate' => true) })
    write(@settings, { 'extraKnownMarketplaces' => { 'acme' => {} } })

    assert_equal [@settings], apply
  end

  def test_missing_files_are_never_created
    assert_equal [], apply
    refute File.exist?(@known)
    refute File.exist?(@settings)
    write(@known, { 'acme' => github })
    apply

    refute File.exist?(@settings)
    assert_equal %w[cache known_marketplaces.json], Dir.children(@plugins).sort
  end

  def test_malformed_json_changes_nothing_and_does_not_raise
    write(@known, '{ not json')
    write(@settings, '[')

    assert_equal [], apply
    assert_equal '{ not json', File.read(@known)
    assert_equal '[', File.read(@settings)
  end

  def test_malformed_settings_leave_the_known_entry_updated
    write(@known, { 'acme' => github })
    write(@settings, '[')

    assert_equal [@known], apply
    assert_equal '[', File.read(@settings)
  end

  def test_a_file_that_cannot_be_replaced_is_left_as_it_was
    write(@known, { 'acme' => github })
    before = File.read(@known)
    File.chmod(0o500, @plugins)
    skip 'permissions are not enforced for this user' if File.writable?(@plugins)

    assert_equal [], apply
    assert_equal before, File.read(@known)
  end

  def test_a_disabled_setting_changes_nothing
    write(@known, { 'acme' => github })
    before = File.read(@known)

    assert_equal [], apply(enabled: false)
    assert_equal [], apply(enabled: nil)
    assert_equal before, File.read(@known)
  end

  def test_a_copy_that_is_not_a_cached_install_is_a_no_op
    write(@known, { 'acme' => github })
    before = File.read(@known)
    checkout = File.join(@tmp, 'checkout', 'lib')

    assert_equal [], AU.apply(lib: checkout, enabled: true)
    assert_equal before, File.read(@known)
    refute AU.applicable?(lib: checkout)
  end

  def test_applicable_follows_the_source_kind
    write(@known, { 'acme' => github })

    assert AU.applicable?(lib: @lib)
    write(@known, { 'acme' => { 'source' => { 'source' => 'directory' } } })

    refute AU.applicable?(lib: @lib)
  end

  def test_the_setting_comes_from_the_config_file
    saved = ENV['XDG_CONFIG_HOME']
    ENV['XDG_CONFIG_HOME'] = File.join(@tmp, 'cfg')
    refute AU.enabled?
    FileUtils.mkdir_p(File.dirname(GenerateReviewArtifact::Config.path))
    File.write(GenerateReviewArtifact::Config.path, JSON.generate('auto_update' => true))

    assert AU.enabled?
    File.write(GenerateReviewArtifact::Config.path, JSON.generate('auto_update' => false))

    refute AU.enabled?
    File.write(GenerateReviewArtifact::Config.path, '{')

    refute AU.enabled?
  ensure
    saved ? ENV['XDG_CONFIG_HOME'] = saved : ENV.delete('XDG_CONFIG_HOME')
  end
end
