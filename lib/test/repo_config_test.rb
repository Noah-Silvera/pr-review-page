require 'minitest/autorun'
require 'tmpdir'
require 'json'
require_relative '../config_command'

class RepoConfigTest < Minitest::Test
  RC = GenerateReviewArtifact::RepoConfig
  CC = GenerateReviewArtifact::ConfigCommand
  KEYS = {
    'a.b' => { kind: :string, default: 'base', about: 'first' },
    'a.c' => { kind: :int, default: 1, about: 'second' },
    'list' => { kind: :strings, default: %w[x], about: 'third' },
    'none' => { kind: :string, default: nil, about: 'fourth' }
  }.freeze

  def setup
    @dir = Dir.mktmpdir
    @saved = ENV.to_h.slice('XDG_CONFIG_HOME')
    ENV['XDG_CONFIG_HOME'] = File.join(@dir, 'cfg')
    @user_file = File.join(@dir, 'cfg', 'pr-review-page', 'config.json')
    @root = File.join(@dir, 'checkout')
    FileUtils.mkdir_p(File.join(@root, 'lib', 'deep'))
  end

  def teardown
    FileUtils.remove_entry(@dir)
    ENV.delete('XDG_CONFIG_HOME')
    @saved.each { |k, v| ENV[k] = v }
  end

  def git_root(origin = nil)
    system('git', 'init', '-q', @root, exception: true)
    system('git', '-C', @root, 'remote', 'add', 'origin', origin, exception: true) if origin
  end

  def team(hash) = File.write(File.join(@root, '.review-page.json'), JSON.generate(hash))

  def user(hash)
    FileUtils.mkdir_p(File.dirname(@user_file))
    File.write(@user_file, JSON.generate(hash))
  end

  def stored = JSON.parse(File.read(@user_file))
  def config(repo = 'acme/shop', checkout: @root, keys: KEYS) = RC.new(repo, checkout:, keys:)

  def test_defaults_are_the_lowest_layer
    git_root

    assert_equal 'base', config.value('a.b')
    assert_equal %w[x], config.value('list')
    assert_nil config.value('none')
  end

  def test_repro_publish_auto_is_a_bool_that_defaults_to_off
    git_root

    assert_equal false, config(keys: RC::KEYS).value('repro.publish.auto')
    assert_equal :bool, RC::KEYS.dig('repro.publish.auto', :kind)
  end

  def test_layers_apply_in_order_and_objects_deep_merge
    git_root
    team('a' => { 'b' => 'team' }, 'list' => %w[y z])
    user('repos' => { 'acme/shop' => { 'a' => { 'c' => 5 }, 'list' => %w[w] } })
    subject = config

    assert_equal 'team', subject.value('a.b')
    assert_equal 5, subject.value('a.c')
    assert_equal %w[w], subject.value('list')
    assert_equal ['default', 'repo file', 'user config'], subject.layers.map { it[:name] }
  end

  def test_team_file_is_found_from_a_subdirectory
    git_root
    team('a' => { 'b' => 'team' })

    assert_equal 'team', config(checkout: File.join(@root, 'lib', 'deep')).value('a.b')
  end

  def test_a_jj_marker_also_marks_the_root
    FileUtils.mkdir_p(File.join(@root, '.jj'))
    team('a' => { 'b' => 'team' })

    assert_equal 'team', config(checkout: File.join(@root, 'lib')).value('a.b')
  end

  def test_team_file_is_skipped_for_a_different_origin
    git_root('git@github.com:Other/Repo.git')
    team('a' => { 'b' => 'team' })
    subject = config

    assert_equal 'base', subject.value('a.b')
    layer = subject.layers.find { it[:name] == 'repo file' }
    assert_equal 'checkout is Other/Repo', layer[:skipped]
    assert_match(/skipped: checkout is Other\/Repo/, subject.team_note)
  end

  def test_team_file_is_used_when_origin_names_the_same_repo_in_any_case
    git_root('https://github.com/ACME/Shop.git')
    team('a' => { 'b' => 'team' })

    assert_equal 'team', config.value('a.b')
  end

  def test_team_file_is_matched_against_the_configured_remote
    git_root('git@github.com:Fork/Shop.git')
    system('git', '-C', @root, 'remote', 'add', 'upstream', 'git@github.com:acme/shop.git', exception: true)
    user('repos' => { 'acme/shop' => { 'remote' => 'upstream' } })
    team('a' => { 'b' => 'team' })

    assert_equal 'team', config.value('a.b')
  end

  def test_remote_defaults_to_origin
    assert_equal 'origin', RC.new('acme/shop', checkout: @root).value('remote')
  end

  def test_team_file_is_used_when_git_has_no_origin
    git_root
    team('a' => { 'b' => 'team' })

    assert_equal 'team', config.value('a.b')
  end

  def test_no_team_layer_without_a_file_or_a_root
    git_root

    assert_equal ['default', 'user config'], config.layers.map { it[:name] }
    assert_equal ['default', 'user config'], config(checkout: @dir).layers.map { it[:name] }
  end

  def test_an_invalid_team_file_raises_with_its_path
    git_root
    File.write(File.join(@root, '.review-page.json'), '{nope')
    error = assert_raises(GenerateReviewArtifact::Config::Invalid) { config.layers }

    assert_includes error.message, '.review-page.json'
  end

  def test_unknown_keys_are_reported_as_ignored
    git_root
    team('a' => { 'b' => 'team' }, 'mystery' => { 'deep' => 1 })
    explained = config.explain

    assert_equal [{ key: 'mystery.deep', layer: 'repo file', source: File.join(@root, '.review-page.json') }], explained[:unknown]
    assert_equal %w[a.b a.c list none], explained[:known].map { it[:key] }
    assert_equal 'repo file', explained[:known].first[:layer]
  end

  def test_set_writes_under_repos_and_unset_prunes_empty_hashes
    capture_io { CC.run(%w[set repro.guidance docs/specs.md], repo: 'acme/shop') }
    capture_io { CC.run(%w[set repro.runner command], repo: 'acme/shop') }
    assert_equal({ 'repos' => { 'acme/shop' => { 'repro' => { 'guidance' => 'docs/specs.md', 'runner' => 'command' } } } }, stored)

    capture_io { CC.run(%w[unset repro.guidance], repo: 'acme/shop') }
    capture_io { CC.run(%w[unset repro.runner], repo: 'acme/shop') }
    assert_equal({}, stored)
  end

  def test_set_validates_keys_and_values
    %w[nope\ x repro.runner\ bogus repro.guidance\ a\ b].each do |text|
      assert_raises(CC::Refused) { capture_io { CC.run(['set', *text.split], repo: 'acme/shop') } }
    end
    assert_raises(CC::Refused) { capture_io { CC.run(%w[show], repo: 'nonsense') } }
    refute File.exist?(@user_file)
  end

  def test_value_kinds_convert
    assert_equal true, CC.repo_value('k', { kind: :bool }, %w[yes])
    assert_equal false, CC.repo_value('k', { kind: :bool }, %w[false])
    assert_equal 12, CC.repo_value('k', { kind: :int }, %w[12])
    assert_equal %w[a b], CC.repo_value('k', { kind: :command }, %w[a b])
    assert_raises(CC::Refused) { CC.repo_value('k', { kind: :int }, %w[1.5]) }
    assert_raises(CC::Refused) { CC.repo_value('k', { kind: :bool }, %w[maybe]) }
  end

  def test_show_names_the_layer_of_each_value
    git_root
    team('repro' => { 'runner' => 'auto' }, 'mystery' => 1)
    capture_io { CC.run(%w[set repro.guidance g.md], repo: 'acme/shop') }
    out = Dir.chdir(@root) { capture_io { CC.run(%w[show], repo: 'acme/shop') }.first }

    assert_includes out, %(repro.runner: "auto" [repo file #{File.join(File.realpath(@root), '.review-page.json')}])
    assert_includes out, %(repro.classifier: "exit_code" [default built in])
    assert_includes out, %(repro.guidance: "g.md" [user config repos.acme/shop in #{@user_file}])
    assert_includes out, 'mystery: ignored, not a known key (repo file)'
    assert_includes out, "team file: #{File.join(File.realpath(@root), '.review-page.json')}"
  end
end
