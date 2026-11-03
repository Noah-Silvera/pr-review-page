require 'minitest/autorun'
require 'tmpdir'
require 'json'
require_relative '../config_command'

class ConfigCommandTest < Minitest::Test
  CC = GenerateReviewArtifact::ConfigCommand

  def setup
    @dir = Dir.mktmpdir
    @saved = ENV.to_h.slice('XDG_CONFIG_HOME', *CC::KEYS.values.map { it[:env] })
    CC::KEYS.each_value { ENV.delete(it[:env]) }
    ENV['XDG_CONFIG_HOME'] = @dir
    @file = File.join(@dir, 'framework-review-page', 'config.json')
  end

  def teardown
    FileUtils.remove_entry(@dir)
    ENV.delete('XDG_CONFIG_HOME')
    @saved.each { |k, v| ENV[k] = v }
  end

  def run_cmd(*args) = capture_io { CC.run(args) }.first
  def stored = JSON.parse(File.read(@file))

  def test_set_creates_the_file_and_keeps_other_keys
    run_cmd('set', 'site_url', 'http://127.0.0.1:9000/')
    File.write(@file, JSON.generate(stored.merge('custom' => 1)))
    run_cmd('set', 'page_url', 'https://reviews.example.com')

    assert_equal({ 'site_url' => 'http://127.0.0.1:9000', 'custom' => 1, 'page_url' => 'https://reviews.example.com' }, stored)
  end

  def test_unset_removes_only_that_key
    run_cmd('set', 'site_url', 'http://a.test')
    run_cmd('set', 'page_url', 'http://b.test')

    assert_match(/site_url removed/, run_cmd('unset', 'site_url'))
    assert_equal({ 'page_url' => 'http://b.test' }, stored)
    assert_match(/was not set/, run_cmd('unset', 'site_url'))
  end

  def test_files_must_exist_and_are_stored_absolute
    error = assert_raises(CC::Refused) { run_cmd('set', 'terms_file', File.join(@dir, 'nope')) }
    assert_match(/is not a file/, error.message)
    refute File.exist?(@file)

    terms = File.join(@dir, 'terms.txt')
    File.write(terms, "secret\n")
    run_cmd('set', 'terms_file', terms)
    assert_equal terms, stored['terms_file']
  end

  def test_extensions_take_several_paths
    run_cmd('set', 'extensions', '/a/one.rb', '/b/two.rb')

    assert_equal %w[/a/one.rb /b/two.rb], stored['extensions']
  end

  def test_bad_input_is_refused
    assert_raises(CC::Refused) { run_cmd('set', 'site_url', 'not a url') }
    assert_raises(CC::Refused) { run_cmd('set', 'colour', 'red') }
    assert_raises(CC::Refused) { run_cmd('set', 'site_url') }
    assert_raises(CC::Refused) { run_cmd('frobnicate') }
    assert_raises(CC::Refused) { run_cmd('set', 'site_url', 'http://a.test', 'http://b.test') }
  end

  def test_show_names_where_each_value_comes_from
    run_cmd('set', 'site_url', 'http://a.test')
    ENV['REVIEW_SITE_BIN'] = '/env/bin'
    out = run_cmd('show')

    assert_includes out, 'site_url: "http://a.test" [config file]'
    assert_includes out, 'server_bin: "/env/bin" [environment REVIEW_SITE_BIN]'
    assert_includes out, 'terms_file: (not set) [default]'
    assert_includes out, "config file: #{@file}"
  end

  def test_an_invalid_existing_file_is_not_overwritten
    FileUtils.mkdir_p(File.dirname(@file))
    File.write(@file, '{not json')

    assert_raises(GenerateReviewArtifact::Config::Invalid) { run_cmd('set', 'site_url', 'http://a.test') }
    assert_equal '{not json', File.read(@file)
  end
end
