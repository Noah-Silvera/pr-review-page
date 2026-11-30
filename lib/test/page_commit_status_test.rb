require 'minitest/autorun'
require 'open3'
require 'json'

class PageCommitStatusTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))

  def run_page(names, expression)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    functions = names.map { PAGE[/^function #{it}\(.*?^}$/m] or flunk "function #{it}( not found at the start of a line" }
    out, err, status = Open3.capture3('timeout', '10', 'node', '-e', "#{functions.join("\n")}\nconsole.log(JSON.stringify(#{expression}));")
    assert status.success?, err
    JSON.parse(out)
  end

  def status(items, read) = run_page(%w[commitStatus], "commitStatus(#{items.to_json}, #{read.to_json})")

  FINDING = { 'kind' => 'issue', 'state' => 'open', 'lock' => false }.freeze
  QUESTION = { 'kind' => 'ask', 'ask' => 'waiting' }.freeze
  FULL = { 'seen' => 2, 'total' => 2 }.freeze
  PART = { 'seen' => 1, 'total' => 2 }.freeze

  def test_an_unsettled_finding_keeps_the_commit_open_whatever_was_read
    assert_equal 'open', status([FINDING], FULL)
    assert_equal 'open', status([FINDING, QUESTION], PART)
    assert_equal 'open', status([FINDING.merge('state' => nil)], nil)
  end

  def test_a_done_or_locked_finding_is_settled
    assert_equal 'done', status([FINDING.merge('state' => 'done')], FULL)
    assert_equal 'done', status([FINDING.merge('lock' => 'posted')], FULL)
  end

  def test_handled_findings_with_unread_files_are_unread
    assert_equal 'unread', status([FINDING.merge('state' => 'done')], PART)
    assert_equal 'unread', status([], PART)
  end

  def test_a_question_on_a_fully_read_commit_is_question_for_every_ask_status
    %w[held sent answered waiting].each { assert_equal 'question', status([QUESTION.merge('ask' => it)], FULL), it }
  end

  def test_unread_files_win_over_a_question
    assert_equal 'unread', status([QUESTION], PART)
  end

  def test_no_read_data_never_gives_unread
    assert_equal 'done', status([], nil)
    assert_equal 'done', status([], { 'seen' => 0, 'total' => 0 })
    assert_equal 'question', status([QUESTION], nil)
  end

  def test_a_to_check_item_keeps_a_read_commit_open
    assert_equal 'open', status([FINDING.merge('state' => 'waiting', 'lock' => 'posted', 'todo' => true)], FULL)
    assert_equal 'done', status([FINDING.merge('state' => 'waiting', 'lock' => 'posted', 'todo' => false)], FULL)
  end

  def test_a_comment_waiting_on_them_after_my_reply_does_not_keep_the_commit_open
    waiting = FINDING.merge('state' => 'waiting', 'todo' => false, 'unposted' => 0)
    assert_equal 'done', status([waiting], FULL)
    assert_equal 'unread', status([waiting], PART)
    assert_equal 'open', status([waiting.merge('unposted' => 1)], FULL)
  end

  def test_an_unposted_draft_keeps_a_read_commit_open
    assert_equal 'open', status([FINDING.merge('state' => 'done', 'unposted' => 1)], FULL)
    assert_equal 'open', status([FINDING.merge('lock' => 'posted', 'unposted' => 2)], FULL)
    assert_equal 'done', status([FINDING.merge('state' => 'done', 'unposted' => 0)], FULL)
  end

  def test_start_index_is_the_first_open_commit_or_minus_one
    assert_equal 2, run_page(%w[startIndex], "startIndex(['done', 'unread', 'open', 'open'])")
    assert_equal(-1, run_page(%w[startIndex], "startIndex(['done', 'question'])"))
  end
end
