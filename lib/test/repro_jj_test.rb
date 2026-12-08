require_relative 'repro_fixture'

class ReproJjTest < Minitest::Test
  include ReproFixture

  def setup
    setup_repro
    @root = make_jj_repo
    link_review(@root)
    auto_config
  end

  def teardown = teardown_repro

  def jj(*args) = sh('jj', '-R', @root, '--color', 'never', *args)

  def commits = jj('log', '--no-graph', '-r', 'all()', '-T', 'commit_id ++ " " ++ empty ++ "\n"').lines.sort

  def test_the_auto_runner_on_a_non_colocated_jj_repo_leaves_the_repository_as_it_was
    new_repro
    before = [commits, jj('workspace', 'list'), jj('diff', '--git', '-r', '@')]
    rcommand('run', KEY, 'alpha', '--on', @shas[1])

    assert_equal 0, @exit
    assert_equal({ 'subject' => 'failed', 'parent' => 'passed', 'head' => 'failed' }, record['runs'].except('x').transform_values { it['status'] })
    assert_equal before, [commits, jj('workspace', 'list'), jj('diff', '--git', '-r', '@')]
  end

  def test_no_directory_is_left_under_the_state_dir
    new_repro
    rcommand('run', KEY, 'alpha', '--on', 'head')

    assert_empty Dir.children(File.join(@state.dir, 'repro')).grep(/\A\.alpha/)
  end

  def test_removal_patches_apply_in_a_jj_workspace
    new_repro('alpha', spec: "want lib.txt=v2\n", extra: ['--without-patch', patch_file('w.patch', removal_patch('legacy.txt', 'old', 'gone'))])
    rcommand('run', KEY, 'alpha', '--on', @shas[1], '--without')

    assert_equal %w[reproduced held], record.values_at('verdict', 'sanity')
  end

  def test_the_fingerprint_changes_with_the_working_copy
    vcs = GenerateReviewArtifact::ReproVcs.locate('acme/shop', start: @root)
    before = vcs.fingerprint

    assert_equal before, vcs.fingerprint
    File.write(File.join(@root, 'lib.txt'), "edited\n")
    refute_equal before, vcs.fingerprint
  end

  def test_jj_reads_a_commit_title_and_nil_for_an_unknown_commit
    vcs = GenerateReviewArtifact::ReproVcs.locate('acme/shop', start: @root)

    assert_equal 'c2', vcs.title(@shas[1])
    assert_nil vcs.title('e' * 40)
  end

  def test_jj_resolves_parents_and_merge_bases
    vcs = GenerateReviewArtifact::ReproVcs.locate('acme/shop', start: @root)

    assert_equal @shas[1], vcs.resolve(@shas[1])
    assert_equal [@shas[0]], vcs.parents(@shas[1])
    assert_equal @shas[0], vcs.merge_base(@shas[0], @shas[2])
    assert_equal @shas[2], vcs.resolve(vcs.head_rev)
  end

  def test_jj_reads_a_file_as_of_a_commit
    vcs = GenerateReviewArtifact::ReproVcs.locate('acme/shop', start: @root)

    assert_equal ["v1\n", "v2\n", nil], [vcs.file_at(@shas[0], 'lib.txt'), vcs.file_at(@shas[1], 'lib.txt'), vcs.file_at(@shas[0], 'other.txt')]
  end

  def test_jj_file_at_refuses_an_unknown_commit
    vcs = GenerateReviewArtifact::ReproVcs.locate('acme/shop', start: @root)

    assert_raises(GenerateReviewArtifact::Commands::Refused) { vcs.file_at('f' * 40, 'lib.txt') }
  end
end
