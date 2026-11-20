require_relative 'code_links_fixture'
require_relative '../code_links'

class CodeLinksReproTest < Minitest::Test
  Repo = Struct.new(:dir, :git_dir, :base, :head, :r1, :r2, :other)

  def self.repo = @repo ||= build

  def self.build
    dir = File.realpath(Dir.mktmpdir)
    Minitest.after_run { FileUtils.rm_rf(dir) }
    fixture = CodeLinksFixture
    fixture.git(dir, 'init', '-q', '-b', 'trunk')
    base = fixture.commit(dir, { 'app/models/a.rb' => fixture.numbered(3), 'spec/present_spec.rb' => fixture.numbered(4) }, 'base')
    fixture.git(dir, 'checkout', '-q', '-b', 'feature')
    head = fixture.commit(dir, { 'app/models/b.rb' => fixture.numbered(3) }, 'pr')
    fixture.git(dir, 'checkout', '-q', '-b', 'repro-a', base)
    r1 = fixture.commit(dir, { 'spec/repro/total_spec.rb' => fixture.numbered(5) }, 'repro one')
    r2 = fixture.commit(dir, { 'spec/repro/total_spec.rb' => fixture.numbered(8), 'spec/repro/unique_spec.rb' => fixture.numbered(6) }, 'repro one again')
    fixture.git(dir, 'checkout', '-q', '-b', 'repro-b', base)
    other = fixture.commit(dir, { 'spec/repro/total_spec.rb' => fixture.numbered(4) }, 'repro two')
    Repo.new(dir, File.join(dir, '.git'), base, head, r1, r2, other)
  end

  def repo = self.class.repo

  def data(published = nil, unpublished = [])
    published ||= [{ 'id' => 'f1', 'sha' => repo.r1, 'files' => ['spec/repro/total_spec.rb'] }, { 'id' => 'f1', 'sha' => repo.r2, 'files' => ['spec/repro/total_spec.rb', 'spec/repro/unique_spec.rb'] }]
    { 'published' => published, 'unpublished' => unpublished }
  end

  def links(repro: data, check: nil) = GenerateReviewArtifact::CodeLinks.new(git_dir: repo.git_dir, repo: 'acme/shop', head: repo.head, base: repo.base, check:, repro:)

  def blob(sha, path, anchor = '') = "https://github.com/acme/shop/blob/#{sha}/#{path}#{anchor}"

  def rewrite(text, **) = links(**).rewrite(text, at: repo.head)

  def test_a_published_path_links_at_the_repro_commit
    result = rewrite('see spec/repro/unique_spec.rb here')

    assert_equal [{ 'ref' => 'spec/repro/unique_spec.rb', 'url' => blob(repo.r2, 'spec/repro/unique_spec.rb') }], result['links']
    assert_equal "see [spec/repro/unique_spec.rb](#{blob(repo.r2, 'spec/repro/unique_spec.rb')}) here", result['text']
  end

  def test_a_unique_suffix_links
    assert_equal [blob(repo.r2, 'spec/repro/unique_spec.rb')], rewrite('see repro/unique_spec.rb').fetch('links').map { it['url'] }
  end

  def test_a_bare_file_name_links
    assert_equal [blob(repo.r2, 'spec/repro/unique_spec.rb')], rewrite('see unique_spec.rb').fetch('links').map { it['url'] }
  end

  def test_an_ellipsis_suffix_links
    assert_equal [blob(repo.r2, 'spec/repro/unique_spec.rb')], rewrite('see spec/.../unique_spec.rb').fetch('links').map { it['url'] }
  end

  def test_a_line_number_anchors_when_the_lines_exist_in_the_repro_blob
    assert_equal [blob(repo.r2, 'spec/repro/total_spec.rb', '#L7')], rewrite('see spec/repro/total_spec.rb:7').fetch('links').map { it['url'] }
  end

  def test_a_line_range_anchors
    assert_equal [blob(repo.r2, 'spec/repro/total_spec.rb', '#L3-L6')], rewrite('see `spec/repro/total_spec.rb:3-6`').fetch('links').map { it['url'] }
  end

  def test_lines_past_the_end_of_the_repro_blob_are_left_unlinked
    result = rewrite('see spec/repro/total_spec.rb:9')

    assert_empty result['links']
    assert_equal [{ 'ref' => 'spec/repro/total_spec.rb:9', 'reason' => 'lines outside the file' }], result['unlinked']
  end

  def test_the_latest_entry_of_one_record_wins
    assert_equal [blob(repo.r2, 'spec/repro/total_spec.rb')], rewrite('see spec/repro/total_spec.rb').fetch('links').map { it['url'] }
  end

  def test_entries_of_two_records_are_ambiguous
    published = [{ 'id' => 'f1', 'sha' => repo.r1, 'files' => ['spec/repro/total_spec.rb'] }, { 'id' => 'f1', 'sha' => repo.r2, 'files' => ['spec/repro/total_spec.rb'] },
                 { 'id' => 'f2', 'sha' => repo.other, 'files' => ['spec/repro/total_spec.rb'] }]
    result = rewrite('see spec/repro/total_spec.rb', repro: data(published))

    assert_empty result['links']
    assert_equal [{ 'ref' => 'spec/repro/total_spec.rb', 'reason' => 'ambiguous: 2 candidates' }], result['unlinked']
  end

  def test_an_exact_path_beats_a_suffix_in_another_record
    published = [{ 'id' => 'f1', 'sha' => repo.r2, 'files' => ['spec/repro/total_spec.rb'] }, { 'id' => 'f2', 'sha' => repo.other, 'files' => ['spec/deeper/spec/repro/total_spec.rb'] }]

    assert_equal [blob(repo.r2, 'spec/repro/total_spec.rb')], rewrite('see spec/repro/total_spec.rb', repro: data(published)).fetch('links').map { it['url'] }
  end

  def test_an_unpublished_spec_path_is_reported
    result = rewrite('see spec/repro/draft_spec.rb', repro: data(nil, ['spec/repro/draft_spec.rb']))

    assert_empty result['links']
    assert_equal [{ 'ref' => 'spec/repro/draft_spec.rb', 'reason' => 'unpublished repro' }], result['unlinked']
  end

  def test_an_unpublished_spec_path_matches_by_unique_suffix
    assert_equal [{ 'ref' => 'repro/draft_spec.rb', 'reason' => 'unpublished repro' }], rewrite('see repro/draft_spec.rb', repro: data(nil, ['spec/repro/draft_spec.rb']))['unlinked']
  end

  def test_a_path_in_no_repro_stays_not_found
    assert_equal [{ 'ref' => 'spec/repro/other_spec.rb', 'reason' => 'not found' }], rewrite('see spec/repro/other_spec.rb', repro: data(nil, ['spec/repro/draft_spec.rb']))['unlinked']
  end

  def test_an_entry_whose_commit_is_not_in_the_git_dir_is_missing
    published = [{ 'id' => 'f1', 'sha' => 'a' * 40, 'files' => ['spec/repro/total_spec.rb'] }]
    result = rewrite('see spec/repro/total_spec.rb', repro: data(published))

    assert_empty result['links']
    assert_equal [{ 'ref' => 'spec/repro/total_spec.rb', 'reason' => 'repro commit missing' }], result['unlinked']
  end

  def test_an_entry_sha_that_is_not_a_sha_is_missing
    published = [{ 'id' => 'f1', 'sha' => '--all', 'files' => ['spec/repro/total_spec.rb'] }]

    assert_equal [{ 'ref' => 'spec/repro/total_spec.rb', 'reason' => 'repro commit missing' }], rewrite('see spec/repro/total_spec.rb', repro: data(published))['unlinked']
  end

  def test_without_repro_data_the_path_is_not_found
    result = rewrite('see spec/repro/total_spec.rb', repro: nil)

    assert_empty result['links']
    assert_equal [{ 'ref' => 'spec/repro/total_spec.rb', 'reason' => 'not found' }], result['unlinked']
  end

  def test_a_path_in_the_finding_tree_is_never_looked_up_in_the_repro_data
    published = [{ 'id' => 'f1', 'sha' => repo.r2, 'files' => ['spec/present_spec.rb'] }]
    result = rewrite('see spec/present_spec.rb:2', repro: data(published))

    assert_equal [blob(repo.head, 'spec/present_spec.rb', '#L2')], result['links'].map { it['url'] }
  end

  def test_the_check_receives_the_repro_sha_and_blob
    asked = []
    check = ->(repo_name, sha, path, blob) { asked << [repo_name, sha, path, blob] && nil }
    rewrite('see spec/repro/total_spec.rb:2', check:)
    blob_sha = CodeLinksFixture.git(repo.dir, 'rev-parse', "#{repo.r2}:spec/repro/total_spec.rb")

    assert_equal [['acme/shop', repo.r2, 'spec/repro/total_spec.rb', blob_sha]], asked
  end

  def test_a_failing_check_leaves_the_repro_path_unlinked
    result = rewrite('see spec/repro/total_spec.rb:2', check: ->(*) { 'not on GitHub' })

    assert_empty result['links']
    assert_equal [{ 'ref' => 'spec/repro/total_spec.rb:2', 'reason' => 'not on GitHub' }], result['unlinked']
  end

  def test_a_second_run_changes_nothing
    once = rewrite('see spec/repro/total_spec.rb:2 and unique_spec.rb')['text']
    again = rewrite(once)

    assert_equal once, again['text']
    assert_empty again['links']
  end

  def test_a_short_reference_after_a_repro_path_does_not_crash_and_stays_unlinked
    result = rewrite('see spec/repro/total_spec.rb and then :3')

    assert_equal [blob(repo.r2, 'spec/repro/total_spec.rb')], result['links'].map { it['url'] }
    assert_equal [{ 'ref' => ':3', 'reason' => 'no file named' }], result['unlinked']
  end
end
