require 'minitest/autorun'
require_relative '../rewritten'

class RewrittenPairsTest < Minitest::Test
  Rewritten = GenerateReviewArtifact::Rewritten

  def commit(sha, title, patch) = { 'sha' => sha, 'title' => title, 'files' => [{ 'path' => 'a.rb', 'patch' => patch }] }

  PATCH = "@@ -1,2 +1,6 @@\n one\n+a\n+b\n+c\n+d\n two\n-gone".freeze

  def test_the_one_current_commit_with_the_same_title_is_the_pair
    pairs = Rewritten.pairs([commit('old', 'Add it', nil)], [commit('n1', 'Add it', "@@ -1 +1 @@\n+x"), commit('n2', 'Other', PATCH)])

    assert_equal({ 'old' => 'n1' }, pairs)
  end

  def test_a_rebased_commit_with_an_identical_diff_is_paired_by_overlap
    pairs = Rewritten.pairs([commit('old', 'Add it', PATCH)], [commit('n1', 'Add it please', PATCH), commit('n2', 'Other', "@@ -1 +1 @@\n+x")])

    assert_equal({ 'old' => 'n1' }, pairs)
  end

  def test_an_amended_diff_still_at_half_overlap_is_paired
    amended = "@@ -1,2 +1,4 @@\n one\n+a\n+b\n+extra\n two\n-gone"
    pairs = Rewritten.pairs([commit('old', 'Add it', PATCH)], [commit('n1', 'Renamed', amended), commit('n2', 'Other', "@@ -1 +1 @@\n+x")])

    assert_equal({ 'old' => 'n1' }, pairs)
  end

  def test_two_candidates_that_tie_leave_the_commit_unpaired
    pairs = Rewritten.pairs([commit('old', 'Add it', PATCH)], [commit('n1', 'One', PATCH), commit('n2', 'Two', PATCH)])

    assert_empty pairs
  end

  def test_two_current_commits_with_the_title_fall_back_to_overlap
    pairs = Rewritten.pairs([commit('old', 'Add it', PATCH)], [commit('n1', 'Add it', "@@ -1 +1 @@\n+x"), commit('n2', 'Add it', PATCH)])

    assert_equal({ 'old' => 'n2' }, pairs)
  end

  def test_nothing_that_overlaps_enough_leaves_the_commit_unpaired
    pairs = Rewritten.pairs([commit('old', 'Add it', PATCH)], [commit('n1', 'Other', "@@ -1 +1 @@\n+x\n+y")])

    assert_empty pairs
  end

  def test_a_commit_with_no_changed_lines_pairs_only_by_title
    assert_empty Rewritten.pairs([commit('old', 'Add it', nil)], [commit('n1', 'Other', nil)])
  end

  def test_no_rewritten_commits_pair_nothing
    assert_empty Rewritten.pairs(nil, [commit('n1', 'Other', PATCH)])
  end

  PINNED = { 'commits' => [{ 'sha' => 'c1', 'files' => [] }], 'head' => { 'files' => [] },
             'rewritten_commits' => [{ 'sha' => 'aaaaaaa1', 'files' => [] }, { 'sha' => 'bbbbbbb2', 'files' => [] }],
             'blobs' => { 'c1:a.rb' => 'now', 'aaaaaaa1:a.rb' => 'old', 'bbbbbbb2:a.rb' => 'older' } }.freeze

  def test_prune_keeps_a_pinned_file_text_only_for_commits_still_on_the_page
    pruned = Rewritten.prune(PINNED, [{ 'commit' => 'aaaaaaa1' }])

    assert_equal({ 'c1:a.rb' => 'now', 'aaaaaaa1:a.rb' => 'old' }, pruned['blobs'])
  end

  def test_known_text_falls_back_to_a_pinned_file_text
    assert_equal ['old', nil], [Rewritten.known_text(PINNED, 'aaaaaaa1', 'a.rb'), Rewritten.known_text(PINNED, 'aaaaaaa1', 'b.rb')]
  end
end
