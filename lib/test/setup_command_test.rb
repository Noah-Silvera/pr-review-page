require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'json'
require 'stringio'
require 'open3'
require 'rbconfig'
require_relative '../setup_command'

class SetupCommandTest < Minitest::Test
  Setup = GenerateReviewArtifact::SetupCommand
  Info = GenerateReviewArtifact::PluginInfo

  def setup
    @tmp = Dir.mktmpdir
    @saved = ENV.to_h.slice('XDG_CONFIG_HOME', 'XDG_STATE_HOME')
    ENV['XDG_CONFIG_HOME'] = File.join(@tmp, 'config')
    ENV['XDG_STATE_HOME'] = File.join(@tmp, 'state')
    @upgrades = File.join(@tmp, 'upgrades.json')
    File.write(@upgrades, JSON.generate([
      { 'version' => '0.2.0', 'keys' => ['watch.repos', 'dispatch.round_settle'], 'note' => 'watching' },
      { 'version' => '0.3.0', 'settings' => ['dispatch_on'], 'note' => 'dispatch' },
      { 'version' => '0.4.0', 'keys' => ['server.bind'], 'note' => 'later' }
    ]))
  end

  def teardown
    %w[XDG_CONFIG_HOME XDG_STATE_HOME].each { ENV[it] = @saved[it] }
    FileUtils.remove_entry(@tmp)
  end

  def config(values)
    FileUtils.mkdir_p(File.dirname(GenerateReviewArtifact::Config.path))
    File.write(GenerateReviewArtifact::Config.path, JSON.generate(values))
  end

  def setup_cli(*arguments, version: '0.3.0', update: nil)
    out = StringIO.new
    code = Setup.run(arguments, out:, version:, upgrades: @upgrades, update: -> { update }, now: Time.utc(2026, 11, 4, 12))
    [code, out.string]
  end

  def report(version: '0.3.0') = JSON.parse(setup_cli('status', '--json', version:).last)

  def test_no_record_and_no_config_file_is_setup_due
    code, text = setup_cli('status')

    assert_equal 0, code
    assert_match(/\Asetup due: .*Guided setup.*`review-page setup done`/, text)
    assert report['setup_due']
    assert_empty report['upgrade']
  end

  def test_a_config_file_set_before_setup_still_leaves_setup_due
    config('repos' => { 'acme/shop' => { 'local_dir' => '/src/shop' } })

    assert report['setup_due']
    assert_empty report['upgrade']
    assert_match(/\Asetup due: /, setup_cli('status').last)
  end

  def test_keys_the_user_already_set_are_not_asked_again
    config('watch' => { 'repos' => ['acme/shop'] }, 'dispatch' => { 'round_settle' => 0 })
    setup_cli('done', version: '0.1.0')

    assert_equal(['0.3.0'], report['upgrade'].map { it['version'] })
  end

  def test_after_done_only_newer_entries_are_due
    config({})
    setup_cli('done', version: '0.2.0')

    upgrade = report(version: '0.4.0')['upgrade']
    assert_equal(%w[0.3.0 0.4.0], upgrade.map { it['version'] })
    _, text = setup_cli('status', version: '0.4.0')
    assert_match(/\Aupgrade due: set up at 0\.2\.0, now 0\.4\.0\./, text)
    assert_includes text, '  - 0.3.0: setting dispatch_on: dispatch'
    assert_includes text, '  - 0.4.0: key server.bind: later'
  end

  def test_done_at_this_version_leaves_nothing_due
    code, text = setup_cli('done')

    assert_equal 0, code
    assert_equal "setup recorded at 0.3.0\n", text
    assert_equal({ 'version' => '0.3.0', 'at' => '2026-11-04T12:00:00Z' }, JSON.parse(File.read(Setup.record_path)))
    assert_equal "nothing due (0.3.0)\n", setup_cli('status').last
  end

  def test_an_update_is_reported_with_the_commands_to_run
    setup_cli('done')
    update = { 'latest' => '0.4.0', 'version' => '0.3.0', 'commands' => ['/plugin marketplace update acme', '/plugin update pr-review-page@acme'] }

    _, text = setup_cli('status', update:)
    assert_equal "update available: 0.4.0 (this is 0.3.0). Tell the user to run `/plugin marketplace update acme`, " \
                 "then `/plugin update pr-review-page@acme`, and to start a new session.\n", text
    assert_equal update, JSON.parse(setup_cli('status', '--json', update:).last)['update']
  end

  def test_an_update_is_reported_alongside_setup_due
    _, text = setup_cli('status', update: { 'latest' => '0.4.0', 'version' => '0.3.0', 'commands' => ['/a', '/b'] })

    assert_match(/\Asetup due: .*\nupdate available: 0\.4\.0/, text)
  end

  def test_done_without_a_version_is_a_usage_error
    assert_raises(GenerateReviewArtifact::ReproUsage) { setup_cli('done', version: nil) }
  end

  def test_anything_else_is_a_usage_error
    assert_raises(GenerateReviewArtifact::ReproUsage) { setup_cli('start') }
  end

  def gate(env: {}, version: '0.3.0')
    err = StringIO.new
    [Setup.gate(env:, out: err, version:, upgrades: @upgrades), err.string]
  end

  def test_the_gate_blocks_while_setup_is_due
    code, text = gate

    assert_equal 4, code
    assert_match(/\Areview-page: blocked: .*`review-page setup done`.*\nsetup due: /, text)
  end

  def test_the_gate_blocks_while_an_upgrade_is_due_and_lists_it
    config({})
    setup_cli('done', version: '0.2.0')

    code, text = gate
    assert_equal 4, code
    assert_includes text, '  - 0.3.0: setting dispatch_on: dispatch'
  end

  def test_the_gate_opens_once_setup_is_done
    setup_cli('done')

    assert_equal [0, ''], gate
  end

  def test_the_gate_never_blocks_an_unattended_run
    assert_equal [0, ''], gate(env: { 'REVIEW_PAGE_UNATTENDED' => '1' })
  end

  def cli(*arguments, env: {})
    Open3.capture3({ 'XDG_CONFIG_HOME' => ENV['XDG_CONFIG_HOME'], 'XDG_STATE_HOME' => ENV['XDG_STATE_HOME'], 'XDG_CACHE_HOME' => File.join(@tmp, 'cache'), 'REVIEW_PAGE_UNATTENDED' => nil }.merge(env),
                   RbConfig.ruby, File.expand_path('../main.rb', __dir__), *arguments)
  end

  def test_the_cli_refuses_review_commands_until_setup_is_done
    _, err, status = cli('list')

    assert_equal 4, status.exitstatus
    assert_match(/\Areview-page: blocked: /, err)
    assert_equal 0, cli('list', env: { 'REVIEW_PAGE_UNATTENDED' => '1' }).last.exitstatus
  end

  def test_the_cli_leaves_the_commands_needed_to_answer_open
    assert_equal 0, cli('config', 'show').last.exitstatus
    assert_equal 0, cli('setup', 'status').last.exitstatus
    assert_equal 0, cli('setup', 'done').last.exitstatus
    assert_equal 0, cli('list').last.exitstatus
  end

  def test_the_shipped_release_notes_are_ordered_up_to_this_version_and_explain_themselves
    entries = JSON.parse(File.read(Setup::UPGRADES))
    versions = entries.map { it['version'] }

    assert_equal versions.sort_by { Info.parts(it) }, versions
    assert(versions.none? { Info.newer?(it, Info.version) })
    assert(entries.all? { it['note'].to_s.size > 20 && (Array(it['keys']) + Array(it['settings'])).any? })
  end
end
