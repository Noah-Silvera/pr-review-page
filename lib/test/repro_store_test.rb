require_relative 'repro_fixture'

class ReproStoreTest < Minitest::Test
  include ReproFixture

  Refused = GenerateReviewArtifact::Commands::Refused
  Usage = GenerateReviewArtifact::ReproUsage

  def setup = setup_repro

  def teardown = teardown_repro

  def dir(id = 'alpha') = File.join(@state.dir, 'repro', id)

  def meta(id = 'alpha') = JSON.parse(File.read(File.join(dir(id), 'meta.json')))

  def test_new_stores_meta_spec_and_claim
    claim = spec_file("It breaks.\n", 'claim.txt')
    out = new_repro(extra: ['--claim-file', claim])

    assert_match(/alpha: spec\/alpha_spec.rb saved/, out)
    assert_equal({ 'finding' => 'alpha', 'spec_path' => 'spec/alpha_spec.rb', 'claim' => 'It breaks.', 'removal_title' => nil, 'breaks_title' => nil }, meta)
    assert_equal "want lib.txt=v1\n", File.read(File.join(dir, 'spec.rb'))
  end

  def test_new_takes_a_path_file_and_command
    out = rcommand('new', KEY, 'alpha', '--path', 'script/probe.sh', '--file', spec_file("echo hi\n"), '--command', '["sh", "{path}"]')

    assert_match(%r{alpha: script/probe.sh saved}, out)
    assert_equal [['sh', '{path}'], 'script/probe.sh'], meta.values_at('command', 'spec_path')
    rcommand('edit', KEY, 'alpha', '--title', 'Probe')
    assert_equal ['sh', '{path}'], meta['command']
  end

  def test_a_command_must_be_a_json_list_of_strings
    ['sh {path}', '[]', '["sh", 1]', '"sh"'].each do |command|
      error = assert_raises(Refused, command) { rcommand('new', KEY, 'alpha', '--path', 'a.sh', '--file', spec_file("x\n"), '--command', command) }
      assert_match(/JSON list of strings/, error.message)
    end
  end

  def test_new_refuses_a_duplicate
    new_repro

    error = assert_raises(Refused) { new_repro }
    assert_match(/exists/, error.message)
  end

  def test_new_needs_a_spec_path_and_file
    assert_raises(Usage) { rcommand('new', KEY, 'alpha', '--spec-path', 'spec/a_spec.rb') }
  end

  def test_finding_ids_are_validated
    ['Alpha', 'a_b', 'x-without', 'x-breaks', 'x-copy', ''].each do |id|
      assert_raises(Refused, id) { new_repro(id) }
    end
  end

  def test_spec_path_must_be_relative_without_parent_segments
    ['/etc/spec.rb', '../spec.rb', 'a/../b.rb', ''].each do |path|
      assert_raises(Refused, path) { new_repro('alpha', spec_path: path) }
    end
  end

  def test_unreadable_spec_file_is_refused
    assert_raises(Refused) { rcommand('new', KEY, 'alpha', '--spec-path', 'spec/a_spec.rb', '--spec-file', File.join(@tmp, 'missing')) }
  end

  def test_patches_are_stored_and_a_breaks_patch_needs_a_without_patch
    without = patch_file('w.patch', removal_patch('legacy.txt', 'old', 'gone'))
    breaks = patch_file('b.patch', removal_patch('lib.txt', 'v2', 'broken'))

    assert_raises(Refused) { new_repro('alpha', extra: ['--breaks-patch', breaks]) }
    new_repro('alpha', extra: ['--without-patch', without, '--removal-title', 'Drop legacy', '--breaks-patch', breaks, '--breaks-title', 'Break lib'])

    assert_equal removal_patch('legacy.txt', 'old', 'gone'), File.read(File.join(dir, 'without.patch'))
    assert_equal %w[Drop\ legacy Break\ lib], meta.values_at('removal_title', 'breaks_title')
  end

  def test_patches_may_not_add_files_or_be_empty
    adding = patch_file('a.patch', "diff --git a/new.txt b/new.txt\nnew file mode 100644\n--- /dev/null\n+++ b/new.txt\n@@ -0,0 +1 @@\n+x\n")

    assert_raises(Refused) { new_repro('alpha', extra: ['--without-patch', adding]) }
    assert_raises(Refused) { new_repro('alpha', extra: ['--without-patch', patch_file('e.patch', "\n")]) }
  end

  def test_titles_need_their_patch
    assert_raises(Refused) { new_repro('alpha', extra: ['--removal-title', 'T']) }
  end

  def test_edit_replaces_only_what_is_given
    claim = spec_file("First.\n", 'claim.txt')
    new_repro('alpha', extra: ['--claim-file', claim])

    rcommand('edit', KEY, 'alpha', '--spec-file', spec_file("want lib.txt=v2\n"))

    assert_equal "want lib.txt=v2\n", File.read(File.join(dir, 'spec.rb'))
    assert_equal %w[spec/alpha_spec.rb First.], meta.values_at('spec_path', 'claim')
  end

  def test_edit_of_the_spec_path_alone_renames_the_stored_spec
    new_repro('alpha')

    rcommand('edit', KEY, 'alpha', '--spec-path', 'test/alpha_test.py')

    assert_equal ['spec.py'], Dir.children(dir).grep(/\Aspec/)
    assert_equal "want lib.txt=v1\n", File.read(File.join(dir, 'spec.py'))
  end

  def test_edit_of_an_unknown_finding_is_refused
    assert_raises(Refused) { rcommand('edit', KEY, 'ghost', '--claim-file', spec_file('c')) }
  end

  def test_list_shows_not_run_verdicts_and_skipped_findings
    new_repro('alpha')
    new_repro('beta', spec_path: 'spec/beta_spec.rb')
    rcommand('skip', KEY, 'gamma', '--reason', 'needs production data')
    File.write(File.join(@state.dir, 'repro', 'beta.json'), JSON.generate('finding' => 'beta', 'verdict' => 'reproduced'))

    out = rcommand('list', KEY)

    assert_equal ["alpha  spec/alpha_spec.rb  not run", "beta  spec/beta_spec.rb  reproduced", "gamma  -  not_attempted"], out.lines.map(&:chomp)
  end

  def test_skip_writes_a_not_attempted_record
    rcommand('skip', KEY, 'alpha', '--reason', ' naming claim ')

    assert_equal %w[alpha not_attempted], record.values_at('finding', 'verdict')
    assert_equal 'naming claim', record['reason']
    assert_match(/\A\d{4}-\d\d-\d\dT.*Z\z/, record['at'])
  end

  def test_skip_needs_a_reason
    assert_raises(Refused) { rcommand('skip', KEY, 'alpha', '--reason', ' ') }
  end

  def test_unknown_verb_and_options_are_usage_errors
    assert_raises(Usage) { rcommand('nope') }
    assert_raises(Usage) { rcommand('list', KEY, '--bogus') }
    assert_raises(Usage) { rcommand('list') }
  end
end
