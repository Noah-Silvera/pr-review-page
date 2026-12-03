require_relative 'repro_fixture'
require_relative '../findings_reanchor'

class FindingsReanchorTest < Minitest::Test
  Refused = GenerateReviewArtifact::Commands::Refused
  Reanchor = GenerateReviewArtifact::FindingsReanchor
  KEY = 'acme/shop/7'.freeze

  C1 = 'c1' * 20
  C2 = 'c2' * 20
  OLD = 'ee' * 20

  HEAD_TEXT = "one\nnew_top\ntwo\ntarget\nfour\n".freeze
  C1_PATCH = "@@ -0,0 +1,4 @@\n+one\n+two\n+target\n+four".freeze
  C2_PATCH = "@@ -1,2 +1,3 @@\n one\n+new_top\n two".freeze

  def setup
    @site = FakeSite.new
    @site.put_page(KEY, { 'index.html' => '<html></html>', 'review-data.json' => JSON.generate(review_data) })
  end

  def review_data(overrides = {})
    {
      'head' => { 'sha' => C2, 'files' => [{ 'path' => 'a.rb', 'blob' => 'head-a', 'patch' => nil, 'status' => 'added', 'base_blob' => nil }] },
      'commits' => [
        { 'sha' => C1, 'title' => 'one', 'files' => [{ 'path' => 'a.rb', 'blob' => 'c1-a', 'patch' => C1_PATCH, 'status' => 'added' }] },
        { 'sha' => C2, 'title' => 'two', 'files' => [{ 'path' => 'a.rb', 'blob' => 'head-a', 'patch' => C2_PATCH, 'status' => 'modified' }] }
      ],
      'rewritten_commits' => [{ 'sha' => OLD, 'title' => 'old', 'files' => [{ 'path' => 'a.rb', 'blob' => 'old-a', 'patch' => nil, 'status' => 'added' }] }],
      'blobs' => { 'head-a' => HEAD_TEXT, 'c1-a' => "one\ntwo\ntarget\nfour\n", 'old-a' => "one\ntwo\ntarget\nfour\n" }
    }.merge(overrides)
  end

  def seed(id, **data)
    base = { 'commit' => OLD, 'file' => 'a.rb', 'line' => 3, 'line_text' => 'target', 'decision' => 'open' }
    @site.touch(KEY, "findings/#{id}", base.merge(data.transform_keys(&:to_s)))
  end

  def reanchor(*args, github: nil) = capture_io { Reanchor.run(['--key', KEY, *args], site: @site, github_for: github && ->(repo) { github.repo = repo; github }) }.first

  class FakeGitHub
    attr_accessor :repo
    attr_reader :asked

    def initialize(texts = {}, error: nil)
      @texts = texts
      @error = error
      @asked = []
    end

    def text_at(path, ref)
      @asked << [path, ref]
      raise @error if @error

      @texts[[path, ref]]
    end
  end

  FIXED_HEAD = "one\nnew_top\ntwo\nfixed\nfour\n".freeze
  FIXED_PATCH = "@@ -1,4 +1,5 @@\n one\n+new_top\n two\n-target\n+fixed\n four".freeze

  def fixed_page
    data = review_data
    data['blobs']['head-a'] = FIXED_HEAD
    data['commits'][1]['files'][0]['patch'] = FIXED_PATCH
    @site.put_page(KEY, { 'index.html' => '<html></html>', 'review-data.json' => JSON.generate(data) }, replace: true)
  end

  def published = JSON.parse(@site.file(KEY, 'review-data.json'))

  def stored(id) = @site.doc(KEY, 'findings', id)['data']

  def test_a_finding_moves_to_the_commit_that_added_its_line_after_the_line_shifted
    seed('f1')
    out = reanchor

    assert_equal "f1: a.rb:3 @eeeeeeeeee → a.rb:3 @c1c1c1c1c1\nreanchored 1, left 0, skipped 0\ndropped 1 rewritten commit nothing on the page refers to\n", out
    assert_equal [C1, 3, 'target'], stored('f1').values_at('commit', 'line', 'line_text')
    assert_equal 1, @site.writes.size
  end

  def test_the_highlighter_file_the_stored_page_names_is_sent_again
    meta = '<meta name="review-highlighter" content="shiki-0123456789abcdef.js">'
    @site.put_page(KEY, { 'index.html' => "<html>#{meta}</html>", 'review-data.json' => JSON.generate(review_data), 'shiki-0123456789abcdef.js' => 'bundle' }, replace: true)
    seed('f1')
    reanchor

    assert_equal 'bundle', @site.file(KEY, 'shiki-0123456789abcdef.js')
    assert_includes @site.file(KEY, 'index.html'), meta
  end

  def test_a_stored_page_without_the_highlighter_meta_is_still_pruned
    seed('f1')
    reanchor

    assert_equal %w[index.html review-data.json], @site.pages[KEY].keys.sort
  end

  def test_a_line_no_pr_commit_added_falls_back_to_the_newest_touching_commit
    data = review_data('blobs' => { 'head-a' => "one\ntwo\ntarget\nfour\nbase_tail\n", 'old-a' => '' })
    data['commits'] = [data['commits'][0].merge('files' => [{ 'path' => 'a.rb', 'blob' => 'head-a', 'patch' => "@@ -1,1 +1,2 @@\n one\n+two", 'status' => 'modified' }])]
    @site.put_page(KEY, { 'index.html' => '<html></html>', 'review-data.json' => JSON.generate(data) }, replace: true)
    seed('f1', line: 9, line_text: 'base_tail')
    out = reanchor

    assert_includes out, 'f1: a.rb:9 @eeeeeeeeee → a.rb:5 @c1c1c1c1c1'
    assert_equal C1, stored('f1')['commit']
  end

  def test_a_commit_without_a_patch_is_picked
    data = review_data
    data['commits'][1]['files'][0]['patch'] = nil
    @site.put_page(KEY, { 'index.html' => '<html></html>', 'review-data.json' => JSON.generate(data) }, replace: true)
    seed('f1')
    reanchor

    assert_equal C2, stored('f1')['commit']
  end

  def test_found_by_and_merged_from_survive
    merged_from = [{ 'found_by' => ['b'], 'subject' => 's', 'discussion' => 'd' }]
    seed('f1', found_by: %w[a b], merged_from: merged_from)
    reanchor

    assert_equal [%w[a b], merged_from], stored('f1').values_at('found_by', 'merged_from')
  end

  def test_line_text_found_twice_is_left_in_place
    @site.put_page(KEY, { 'index.html' => '<html></html>', 'review-data.json' => JSON.generate(review_data('blobs' => { 'head-a' => "x\ntarget\nx\ntarget\n" })) }, replace: true)
    seed('f1', line: 9)
    out = reanchor

    assert_equal "f1: left at a.rb:9 @eeeeeeeeee (line text not found exactly once at head)\nreanchored 0, left 1, skipped 0\n", out
    assert_empty @site.writes
  end

  def test_file_missing_at_head_is_left
    seed('f1', file: 'gone.rb')

    assert_includes reanchor, 'f1: left at gone.rb:3 @eeeeeeeeee (file not in the PR head)'
  end

  def test_missing_line_text_is_derived_from_the_rewritten_commit_blob
    seed('f1', line_text: nil)
    reanchor

    assert_equal [C1, 3, 'target'], stored('f1').values_at('commit', 'line', 'line_text')
  end

  def test_unknown_old_line_text_is_left
    seed('f1', line_text: nil, commit: 'ff' * 20)

    assert_includes reanchor, '(old line text unknown)'
  end

  def test_skips
    seed('d1', decision: 'dropped')
    seed('fin', finalized: true)
    seed('p1')
    @site.touch(KEY, 'gh/p1', { 'state' => 'pending' })
    seed('cur', commit: C1)
    seed('n1', line: nil)
    out = reanchor

    assert_includes out, "d1: skipped (dropped)\n"
    assert_includes out, "fin: skipped (finalized)\n"
    assert_includes out, "p1: skipped (pending on GitHub)\n"
    assert_includes out, "cur: skipped (already on a current commit)\n"
    assert_includes out, 'reanchored 0, left 0, skipped 5'
    assert_empty @site.writes
  end

  def test_a_moved_finding_is_stored_in_the_commit_line_basis
    seed('f1')
    reanchor

    assert_equal [C1, 3, 'target', 'commit'], stored('f1').values_at('commit', 'line', 'line_text', 'line_basis')
  end

  def test_a_finding_moved_onto_the_head_commit_keeps_the_head_line
    fixed_page
    seed('f1')
    reanchor

    assert_equal [C2, 4, 'fixed', 'commit'], stored('f1').values_at('commit', 'line', 'line_text', 'line_basis')
  end

  def test_a_posted_finding_is_skipped
    seed('f1')
    @site.touch(KEY, 'gh/f1', { 'state' => 'posted' })

    assert_includes reanchor, "f1: skipped (posted on GitHub)\n"
    assert_empty @site.writes
  end

  def test_an_imported_github_comment_moves_on_the_page_only
    seed('gh-1', source: 'github')
    @site.touch(KEY, 'gh/gh-1', { 'state' => 'posted', 'line' => 3 })
    out = reanchor

    assert_includes out, 'gh-1: a.rb:3 @eeeeeeeeee → a.rb:3 @c1c1c1c1c1'
    assert_equal [C1, 3], stored('gh-1').values_at('commit', 'line')
    assert_equal 3, @site.doc(KEY, 'gh', 'gh-1')['data']['line']
  end

  def test_a_changed_line_moves_to_the_nearest_surviving_line
    fixed_page
    seed('f1')
    out = reanchor

    assert_includes out, 'f1: a.rb:3 @eeeeeeeeee → a.rb:4 @c2c2c2c2c2 (line changed; nearest surviving line)'
    assert_equal [C2, 4, 'fixed'], stored('f1').values_at('commit', 'line', 'line_text')
  end

  def test_an_old_file_missing_from_the_page_is_read_from_github
    fixed_page
    unknown = 'ab' * 20
    seed('gh-1', source: 'github', commit: unknown)
    github = FakeGitHub.new({ ['a.rb', unknown] => "one\ntwo\ntarget\nfour\n" })
    out = reanchor(github:)

    assert_includes out, 'gh-1: a.rb:3 @ababababab → a.rb:4 @c2c2c2c2c2 (line changed; nearest surviving line)'
    assert_equal 'acme/shop', github.repo
    assert_equal [['a.rb', unknown]], github.asked
  end

  def test_github_is_not_asked_when_the_line_text_is_found
    seed('f1', commit: 'ab' * 20)
    github = FakeGitHub.new
    reanchor(github:)

    assert_equal C1, stored('f1')['commit']
    assert_empty github.asked
  end

  def test_an_old_file_github_cannot_give_is_left
    fixed_page
    seed('f1', commit: 'ab' * 20)
    out = reanchor(github: FakeGitHub.new(error: GenerateReviewArtifact::GitHubError.new('Not Found')))

    assert_includes out, 'f1: left at a.rb:3 @ababababab (line text not found exactly once at head)'
  end

  def test_gh_state_none_does_not_skip
    seed('f1')
    @site.touch(KEY, 'gh/f1', { 'state' => 'none' })
    reanchor

    assert_equal C1, stored('f1')['commit']
  end

  def test_dry_run_prints_the_plan_and_writes_nothing
    seed('f1')
    out = reanchor('--dry-run')

    assert_includes out, 'f1: a.rb:3 @eeeeeeeeee → a.rb:3 @c1c1c1c1c1'
    assert_includes out, 'dry run: reanchored 1, left 0, skipped 0'
    assert_includes out, 'dry run: dropped 1 rewritten commit nothing on the page refers to'
    assert_empty @site.writes
    assert_equal OLD, stored('f1')['commit']
    assert_equal [OLD], published['rewritten_commits'].map { it['sha'] }
  end

  def test_a_rewritten_commit_nothing_refers_to_after_the_move_is_dropped_from_the_page
    seed('f1')
    reanchor

    assert_empty published['rewritten_commits']
    assert_equal %w[c1-a head-a], published['blobs'].keys.sort
    assert_equal '<html></html>', @site.file(KEY, 'index.html')
  end

  def test_a_rewritten_commit_something_still_refers_to_stays
    seed('f1')
    seed('fin', finalized: true)
    @site.touch(KEY, 'threads/q1', { 'anchor' => { 'kind' => 'line', 'commit' => OLD, 'path' => 'a.rb', 'end' => 3 } })
    out = reanchor

    refute_includes out, 'dropped'
    assert_equal [OLD], published['rewritten_commits'].map { it['sha'] }
    assert_equal 'old-a', published['rewritten_commits'][0]['files'][0]['blob']
    assert published['blobs'].key?('old-a')
  end

  def test_a_page_with_no_findings_left_on_old_commits_is_still_pruned
    seed('cur', commit: C1)
    out = reanchor

    assert_includes out, 'dropped 1 rewritten commit nothing on the page refers to'
    assert_empty published['rewritten_commits']
  end

  def test_version_conflict_is_refused
    seed('f1')
    @site.before_write = -> { @site.touch(KEY, 'findings/f1', stored('f1')) }
    error = assert_raises(Refused) { reanchor }

    assert_equal 'the page changed while reanchoring; run it again', error.message
  end

  def test_missing_review_data_is_refused
    @site.put_page(KEY, {}, replace: true)
    error = assert_raises(Refused) { reanchor }

    assert_equal "no review-data.json on #{KEY}; build and publish the page first", error.message
  end

  def test_key_is_required
    assert_raises(Refused) { Reanchor.run([], site: @site) }
  end
  def test_a_finding_on_a_removed_line_is_left_where_it_is
    seed('f1', side: 'LEFT')
    output = reanchor

    assert_match(/f1.*on a removed line/, output)
    assert_equal [OLD, 3], stored('f1').values_at('commit', 'line')
  end

end
