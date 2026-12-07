require 'minitest/autorun'
require 'tmpdir'
require 'json'
require_relative '../config_command'

class ConfigCommandTest < Minitest::Test
  CC = GenerateReviewArtifact::ConfigCommand

  def setup
    @dir = Dir.mktmpdir
    @saved = ENV.to_h.slice('XDG_CONFIG_HOME', *CC::KEYS.values.flat_map { Array(it[:env]) })
    CC::KEYS.each_value { Array(it[:env]).each { |name| ENV.delete(name) } }
    ENV['XDG_CONFIG_HOME'] = @dir
    @file = File.join(@dir, 'pr-review-page', 'config.json')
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

  def repo_stored = stored.dig('repos', 'acme/shop', 'repro')

  def test_turning_reproductions_on_prints_the_instruction_for_the_review_skill
    out = run_cmd('set', '--repo', 'acme/shop', 'reproductions', 'yes')

    assert_match(/\Aacme\/shop reproductions set to true\n/, out)
    assert_includes out, 'When a finding of a review on acme/shop claims behaviour'
    assert_includes out, 'review-page reproduction put'
    refute_includes run_cmd('set', '--repo', 'acme/shop', 'reproductions', 'no'), 'Paste this'
  end

  def test_repo_is_taken_from_the_arguments_themselves
    run_cmd('set', '--repo', 'acme/shop', 'repro.runner', 'auto')
    run_cmd('set', 'repro.timeout', '60', '--repo', 'acme/shop')

    assert_equal({ 'runner' => 'auto', 'timeout' => 60 }, repo_stored)
    assert_match(/repro.runner: "auto"/, run_cmd('show', '--repo', 'acme/shop'))
    assert_match(/repro.runner removed/, run_cmd('unset', '--repo', 'acme/shop', 'repro.runner'))
  end

  def test_a_command_value_may_be_one_json_array
    run_cmd('set', '--repo', 'acme/shop', 'repro.command', '["bin/x","--rev","{rev}"]')

    assert_equal %w[bin/x --rev {rev}], repo_stored['command']
  end

  def test_command_values_starting_with_dashes_are_kept
    run_cmd('set', '--repo', 'acme/shop', 'repro.test_command', 'bin/x', '--json', '--repo', '{spec_path}')

    assert_equal %w[bin/x --json --repo {spec_path}], repo_stored['test_command']
  end

  def test_setup_takes_a_json_array_of_arrays
    run_cmd('set', '--repo', 'acme/shop', 'repro.setup', '[["bin/a","--x"],["bin/b"]]')

    assert_equal [%w[bin/a --x], %w[bin/b]], repo_stored['setup']
  end

  def test_json_values_of_the_wrong_shape_are_refused
    [['repro.setup', '["bin/a"]'], ['repro.setup', 'bin/a'], ['repro.command', '[1]'], ['repro.command', '[]'], ['repro.command', '[nope']].each do |key, value|
      assert_raises(CC::Refused, "#{key} #{value}") { run_cmd('set', '--repo', 'acme/shop', key, value) }
    end
    refute File.exist?(@file)
  end

  def test_repro_defaults_are_listed
    out = run_cmd('show', '--repo', 'acme/shop')

    assert_includes out, 'repro.timeout: 1800 [default built in]'
    assert_includes out, 'repro.setup: [] [default built in]'
    assert_includes out, 'repro.display_command: (not set)'
  end

  def test_server_keys_are_stored_nested_and_keep_the_other_keys
    run_cmd('set', 'site_url', 'http://a.test')
    run_cmd('set', 'server.bind', '10.0.0.5:4310')
    run_cmd('set', 'server.backup.keep', '30')
    run_cmd('set', 'server.backup.on', 'no')
    run_cmd('set', 'server.allow_hosts', 'reviews.example.test', 'localhost:4310')
    run_cmd('set', 'watch.repos', 'acme/shop')
    run_cmd('set', 'watch.interval', '120')
    run_cmd('set', 'dispatch.review_command', '["review-bot","{url}"]')
    run_cmd('set', 'dispatch.round_settle', '0')

    assert_equal({ 'site_url' => 'http://a.test',
                   'server' => { 'bind' => '10.0.0.5:4310', 'backup' => { 'keep' => 30, 'on' => false }, 'allow_hosts' => %w[reviews.example.test localhost:4310] },
                   'watch' => { 'repos' => ['acme/shop'], 'interval' => 120 },
                   'dispatch' => { 'review_command' => ['review-bot', '{url}'], 'round_settle' => 0 } }, stored)
  end

  def replacing(mod, name, value)
    original = mod.method(name)
    mod.define_singleton_method(name) { |*, **| value.respond_to?(:call) ? value.call : value }
    yield
  ensure
    mod.define_singleton_method(name, original)
  end

  def with_install(changed, applicable: true, &block)
    install = { plugins_dir: '/p', marketplace: 'acme', plugin: 'pr-review-page' }
    replacing(GenerateReviewArtifact::PluginInfo, :install, install) do
      replacing(GenerateReviewArtifact::AutoUpdate, :apply, changed) do
        replacing(GenerateReviewArtifact::AutoUpdate, :applicable?, applicable, &block)
      end
    end
  end

  def test_auto_update_is_stored_as_a_boolean_and_applied_at_once
    out = nil
    with_install(['/p/known_marketplaces.json']) { out = run_cmd('set', 'auto_update', 'yes') }

    assert_equal true, stored['auto_update']
    assert_includes out, 'auto_update set to true'
    assert_includes out, 'auto-update turned on for marketplace acme: /p/known_marketplaces.json'
  end

  def test_auto_update_already_on_says_so
    out = nil
    with_install([]) { out = run_cmd('set', 'auto_update', 'yes') }

    assert_includes out, 'auto-update was already on for this marketplace'
  end

  def test_auto_update_on_a_copy_that_is_not_installed_from_github_says_not_applicable
    out = nil
    with_install([], applicable: false) { out = run_cmd('set', 'auto_update', 'yes') }

    assert_includes out, 'not applicable'
  end

  def test_auto_update_no_is_stored_and_applies_nothing
    out = nil
    replacing(GenerateReviewArtifact::AutoUpdate, :apply, -> { flunk 'applied' }) { out = run_cmd('set', 'auto_update', 'no') }

    assert_equal false, stored['auto_update']
    assert_equal "auto_update set to false\n", out
  end

  def test_auto_update_refuses_a_value_that_is_not_yes_or_no_and_unsets
    assert_raises(CC::Refused) { run_cmd('set', 'auto_update', 'maybe') }
    run_cmd('set', 'auto_update', 'no')

    assert_match(/auto_update removed/, run_cmd('unset', 'auto_update'))
    refute stored.key?('auto_update')
  end

  def test_server_keys_are_shown_with_their_source_and_unset_prunes_empty_parents
    run_cmd('set', 'server.backup.keep', '30')

    assert_includes run_cmd('show'), 'server.backup.keep: 30 [config file]'
    assert_includes run_cmd('show'), 'server.bind: (not set) [default]'
    assert_match(/server.backup.keep removed/, run_cmd('unset', 'server.backup.keep'))
    assert_equal({}, stored)
    assert_match(/was not set/, run_cmd('unset', 'server.backup.keep'))
  end

  def test_bad_server_values_are_refused
    [['server.bind', 'localhost'], ['server.bind', '10.0.0.5:99999'], ['server.backup.keep', '0'], ['server.backup.keep', '366'],
     ['server.backup.on', 'maybe'], ['watch.interval', '30'], ['watch.repos', 'acme'], ['dispatch.review_command', '[1]'],
     ['dispatch.round_settle', '-1'], ['dispatch.round_settle', '86401']].each do |key, value|
      assert_raises(CC::Refused, "#{key} #{value}") { run_cmd('set', key, value) }
    end
    refute File.exist?(@file)
  end

  def test_a_server_path_is_stored_absolute
    run_cmd('set', 'server.db', 'data/acme.sqlite3')

    assert_equal File.expand_path('data/acme.sqlite3'), stored.dig('server', 'db')
  end
end
