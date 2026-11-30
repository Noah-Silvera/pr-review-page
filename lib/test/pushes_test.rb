require 'minitest/autorun'
require_relative '../pushes'

class PushesTest < Minitest::Test
  Pushes = GenerateReviewArtifact::Pushes

  ONE = "@@ -0,0 +1,2 @@\n+one\n+two".freeze
  TWO = "@@ -1,2 +1,3 @@\n+one\n+three\n-two".freeze

  def commit(sha, title, patch = ONE) = { 'sha' => sha, 'title' => title, 'files' => patch && [{ 'path' => 'a.rb', 'patch' => patch }] }

  def kinds(list) = list.map { it.values_at('sha', 'kind', 'from', 'plus', 'minus') }

  def test_a_commit_with_the_same_sha_is_unchanged
    assert_equal [['a', 'unchanged', 'a', 0, 0]], kinds(Pushes.changes([commit('a', 'Add')], [commit('a', 'Add')]))
  end

  def test_a_new_sha_with_the_same_changed_lines_is_rebased
    assert_equal [['b', 'rebased', 'a', 0, 0]], kinds(Pushes.changes([commit('a', 'Add')], [commit('b', 'Add')]))
  end

  def test_a_paired_commit_with_other_changed_lines_is_rewritten_with_the_rows_that_differ
    changes = Pushes.changes([commit('a', 'Add')], [commit('b', 'Add', TWO)])

    assert_equal [['b', 'rewritten', 'a', 2, 1]], kinds(changes)
  end

  def test_a_commit_that_pairs_with_nothing_is_new_with_its_own_rows
    changes = Pushes.changes([commit('a', 'Add')], [commit('a', 'Add'), commit('b', 'Other', TWO)])

    assert_equal [['a', 'unchanged', 'a', 0, 0], ['b', 'new', nil, 2, 1]], kinds(changes)
  end

  def test_the_title_is_carried_so_a_renamed_commit_shows_its_new_one
    assert_equal ['Add it better'], Pushes.changes([commit('a', 'Add it')], [commit('b', 'Add it better')]).map { it['title'] }
  end

  def test_commits_without_files_compare_by_title_only
    changes = Pushes.changes([commit('a', 'Add', nil)], [commit('b', 'Add'), commit('c', 'Other')])

    assert_equal [['b', 'rewritten', 'a', nil, nil], ['c', 'new', nil, 2, 0]], kinds(changes)
  end

  def test_a_new_commit_without_files_has_no_row_counts
    assert_equal [['b', 'new', nil, nil, nil]], kinds(Pushes.changes([], [commit('b', 'Add', nil)]))
  end

  def reworded(sha, message, patch = ONE) = commit(sha, 'Add', patch).merge('message' => message)

  def test_message_changed_is_true_for_a_paired_commit_whose_message_differs_and_false_when_it_matches
    changes = Pushes.changes([reworded('a', 'Add')], [reworded('b', "Add\n\nwhy")])

    assert_equal [['b', 'rebased', 'a', true]], changes.map { it.values_at('sha', 'kind', 'from', 'message_changed') }
    assert_equal [false], Pushes.changes([reworded('a', 'Add')], [reworded('b', "Add\n")]).map { it['message_changed'] }
  end

  def test_message_changed_is_nil_when_either_message_is_unknown_or_the_commit_is_new
    assert_equal [nil], Pushes.changes([commit('a', 'Add')], [reworded('b', 'Add')]).map { it['message_changed'] }
    assert_equal [nil], Pushes.changes([reworded('a', 'Add')], [commit('b', 'Add')]).map { it['message_changed'] }
    assert_equal [nil], Pushes.changes([], [reworded('a', 'Add')]).map { it['message_changed'] }
  end

  def test_message_changed_is_false_for_the_same_sha_with_the_same_message
    assert_equal [false], Pushes.changes([reworded('a', 'Add')], [reworded('a', 'Add')]).map { it['message_changed'] }
  end

  def test_the_log_keeps_each_commits_message
    log = Pushes.merge(nil, events: [], head: 'h1', at: 't', commits: { 'h1' => [reworded('a', "Add\n\nwhy")] })

    assert_equal [{ 'sha' => 'a', 'title' => 'Add', 'message' => "Add\n\nwhy" }], log['pushes'].first['commits']
  end

  def test_the_first_merge_records_the_head_as_opened
    log = Pushes.merge(nil, events: [], head: 'h1', at: 't', commits: { 'h1' => [commit('a', 'Add')] })

    assert_equal [{ 'n' => 1, 'head' => 'h1', 'before' => nil, 'at' => 't', 'kind' => 'opened', 'source' => 'seen', 'commits' => [{ 'sha' => 'a', 'title' => 'Add' }], 'changes' => [] }], log['pushes']
  end

  def test_the_opened_push_takes_the_time_the_pull_request_was_opened
    log = Pushes.merge(nil, events: [{ 'before' => 'h1', 'after' => 'h2', 'at' => 't2' }], head: 'h2', at: 't', commits: {}, opened_at: 't0')

    assert_equal ['t0', 't2'], log['pushes'].map { it['at'] }
  end

  def test_an_unknown_head_records_no_commits
    assert_equal [], Pushes.merge(nil, events: [], head: 'h1', at: 't', commits: {})['pushes'].first['commits']
  end

  def test_the_first_event_names_the_opened_head_and_each_event_is_a_force_push
    events = [{ 'before' => 'h1', 'after' => 'h2', 'at' => 't2' }, { 'before' => 'h2', 'after' => 'h3', 'at' => 't3' }]
    log = Pushes.merge(nil, events:, head: 'h3', at: 't', commits: { 'h1' => [commit('a', 'Add')], 'h2' => [commit('b', 'Add')], 'h3' => [commit('c', 'Add')] })

    assert_equal [[1, 'h1', nil, 'opened', 'seen'], [2, 'h2', 'h1', 'force_push', 'timeline'], [3, 'h3', 'h2', 'force_push', 'timeline']],
                 log['pushes'].map { it.values_at('n', 'head', 'before', 'kind', 'source') }
    assert_equal ['t', 't2', 't3'], log['pushes'].map { it['at'] }
    assert_equal [[], [['b', 'rebased', 'a', 0, 0]], [['c', 'rebased', 'b', 0, 0]]], log['pushes'].map { kinds(it['changes']) }
  end

  def test_a_head_no_event_explains_is_a_seen_push_at_the_given_time
    first = Pushes.merge(nil, events: [], head: 'h1', at: 't1', commits: { 'h1' => [commit('a', 'Add')] })
    log = Pushes.merge(first, events: [], head: 'h2', at: 't2', commits: { 'h2' => [commit('a', 'Add'), commit('b', 'More')] })

    assert_equal [2, 'h2', 'h1', 't2', 'push', 'seen'], log['pushes'].last.values_at('n', 'head', 'before', 'at', 'kind', 'source')
    assert_equal [['a', 'unchanged', 'a', 0, 0], ['b', 'new', nil, 2, 0]], kinds(log['pushes'].last['changes'])
  end

  def test_a_force_push_after_a_seen_push_follows_it
    first = Pushes.merge(nil, events: [], head: 'h1', at: 't1', commits: { 'h1' => [commit('a', 'Add')] })
    log = Pushes.merge(first, events: [{ 'before' => 'h1', 'after' => 'h2', 'at' => 't2' }], head: 'h2', at: 't3', commits: { 'h1' => [commit('a', 'Add')], 'h2' => [commit('b', 'Add', TWO)] })

    assert_equal [['h1', 'opened'], ['h2', 'force_push']], log['pushes'].map { it.values_at('head', 'kind') }
    assert_equal [['b', 'rewritten', 'a', 2, 1]], kinds(log['pushes'].last['changes'])
  end

  def test_merging_the_same_input_again_returns_the_log_unchanged
    events = [{ 'before' => 'h1', 'after' => 'h2', 'at' => 't2' }]
    commits = { 'h1' => [commit('a', 'Add')], 'h2' => [commit('b', 'Add')] }
    log = Pushes.merge(nil, events:, head: 'h2', at: 't', commits:)

    assert_same log, Pushes.merge(log, events:, head: 'h2', at: 'later', commits:)
  end

  def test_the_previous_push_falls_back_to_its_stored_titles
    log = { 'pushes' => [{ 'n' => 1, 'head' => 'h1', 'before' => nil, 'at' => 't', 'kind' => 'opened', 'source' => 'seen', 'commits' => [{ 'sha' => 'a', 'title' => 'Add' }], 'changes' => [] }] }
    merged = Pushes.merge(log, events: [], head: 'h2', at: 't2', commits: { 'h2' => [commit('b', 'Add')] })

    assert_equal [['b', 'rewritten', 'a', nil, nil]], kinds(merged['pushes'].last['changes'])
  end

  def test_appends_names_only_the_pushes_not_yet_recorded
    log = Pushes.merge(nil, events: [], head: 'h1', at: 't', commits: {})

    assert_empty Pushes.appends(log, events: [], head: 'h1')
    assert_equal ['h2'], Pushes.appends(log, events: [], head: 'h2').map { it['head'] }
  end
end
