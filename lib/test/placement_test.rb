require_relative 'placement_fixture'

class PlacementTest < Minitest::Test
  include PlacementFixture

  Placement = GenerateReviewArtifact::Placement

  def place(docs, page = data) = Placement.compute(page, docs)

  def test_a_line_found_in_the_paired_commit_is_placed_there
    placed, lines = place([finding('f1', line: 5, line_text: 'two')])

    assert_equal({ 'place/findings_f1' => { 'item' => 'findings/f1', 'from' => OLD, 'commit' => C1, 'line' => 2, 'outdated' => false, 'how' => 'paired' } }, placed)
    assert_equal ["f1: #{OLD[0, 10]} → #{C1[0, 10]} line 2 (paired)"], lines
  end

  def test_the_line_text_comes_from_the_old_commit_when_the_finding_has_none
    placed, = place([finding('f1', line: 2, line_text: nil)])

    assert_equal [C1, 2], placed['place/findings_f1'].values_at('commit', 'line')
  end

  def test_a_paired_commit_that_lost_the_line_sends_it_to_the_head_commit_that_holds_it
    placed, = place([finding('f1')])

    assert_equal [C2, 3, false, 'blame'], placed['place/findings_f1'].values_at('commit', 'line', 'outdated', 'how')
  end

  def test_nothing_pairs_and_the_line_is_gone_is_outdated
    placed, lines = place([finding('f1', line_text: 'zzz')], data(old_title: 'Unrelated'))

    assert_equal({ 'item' => 'findings/f1', 'from' => OLD, 'commit' => nil, 'line' => nil, 'outdated' => true, 'how' => 'none' }, placed['place/findings_f1'])
    assert_equal ["f1: #{OLD[0, 10]} outdated, nothing pairs"], lines
  end

  def test_paired_and_gone_everywhere_is_outdated_on_the_paired_commit
    placed, lines = place([finding('f1', line_text: 'zzz')])

    assert_equal [C1, nil, true, 'paired'], placed['place/findings_f1'].values_at('commit', 'line', 'outdated', 'how')
    assert_equal ["f1: #{OLD[0, 10]} outdated, #{C1[0, 10]} no longer holds it"], lines
  end

  def test_a_line_found_twice_at_the_head_is_not_blamed
    page = data(old_title: 'Unrelated')
    page['blobs']['head-a'] = "target\ntarget\n"
    placed, = place([finding('f1')], page)

    assert_equal [true, 'none'], placed['place/findings_f1'].values_at('outdated', 'how')
  end

  def test_dropped_findings_and_findings_without_a_line_are_skipped
    placed, lines = place([finding('f1', decision: 'dropped'), finding('f2', line: nil), finding('f3', file: nil)])

    assert_empty placed
    assert_empty lines
  end

  def test_an_item_on_a_current_commit_gets_no_doc
    placed, = place([finding('f1', commit: C1), thread('q1', commit: C2)])

    assert_empty placed
  end

  def test_an_open_thread_is_placed_by_the_text_of_its_start_line
    placed, lines = place([thread('q1'), thread('q2', status: 'resolved')])

    assert_equal({ 'place/threads_q1' => { 'item' => 'threads/q1', 'from' => OLD, 'commit' => C1, 'line' => 2, 'outdated' => false, 'how' => 'paired' } }, placed)
    assert_equal ["thread q1: #{OLD[0, 10]} → #{C1[0, 10]} line 2 (paired)"], lines
  end

  def test_a_thread_without_a_line_anchor_is_skipped
    placed, = place([thread('q1', path: nil), thread('q2', start: nil)])

    assert_empty placed
  end

  def test_a_page_without_commits_places_nothing
    assert_equal [{}, []], place([finding('f1')], data.except('commits'))
  end

  def test_an_item_keeps_its_own_commit_and_line
    docs = [finding('f1', line: 5, line_text: 'two')]
    place(docs)

    assert_equal [OLD, 5], docs.first['data'].values_at('commit', 'line')
  end

  def test_the_head_line_is_converted_to_the_blamed_commits_line
    page = data
    page['commits'][0]['files'][0]['patch'] = "@@ -0,0 +1,2 @@\n+one\n+two"
    page['blobs']['head-a'] = "one\nnew\ntwo\ntarget\n"
    page['commits'][1]['files'][0]['patch'] = "@@ -1,2 +1,4 @@\n one\n+new\n two\n+target"
    page['commits'].insert(1, commit('c3' * 20, 'Mid', 'mid-a', "@@ -1,2 +1,3 @@\n one\n+new\n two"))
    page['blobs']['mid-a'] = "one\nnew\ntwo\n"
    placed, = place([finding('f1', line: 9)], page)

    assert_equal [C2, 4], placed['place/findings_f1'].values_at('commit', 'line')
  end
  def test_a_finding_on_a_removed_line_is_not_placed_by_its_text
    placed, lines = place([finding('f1', line: 3, line_text: 'target', side: 'LEFT')])

    assert_empty placed
    assert_empty lines
  end

  def test_a_question_on_a_removed_line_is_not_placed_by_its_text
    placed, = place([thread('q1', side: 'LEFT')])

    assert_empty placed
  end

end
