require 'minitest/autorun'
require 'open3'
require 'json'

class PageAskTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))

  def run_page(names, expression)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    functions = names.map { PAGE[/^function #{it}\(.*?^}$/m] or flunk "function #{it}( not found at the start of a line" }
    short = PAGE[/^const short = .*$/] or flunk 'const short not found'
    out, err, status = Open3.capture3('node', '-e', "#{short}\n#{functions.join("\n")}\nconsole.log(JSON.stringify(#{expression}));")
    assert status.success?, err
    JSON.parse(out)
  end

  def ask_model(threads, open_id)
    result = run_page(%w[askModel], "(() => { const m = askModel(#{threads.to_json}, #{open_id.to_json}); return { current: m.current?.id ?? null, before: m.before.map((t) => t.id) }; })()")
    [result['current'], result['before']]
  end

  THREADS = [{ id: 'q1', status: 'answered' }, { id: 'q2', status: 'resolved' }, { id: 'q3', status: 'sent' }, { id: 'q4', status: 'resolved' }].freeze

  def test_the_open_conversation_defaults_to_the_newest_unresolved_one_and_the_rest_are_listed_newest_first
    assert_equal ['q3', %w[q4 q2 q1]], ask_model(THREADS, nil)
  end

  def test_a_named_conversation_opens_even_when_resolved_and_a_missing_one_falls_back
    assert_equal ['q2', %w[q4 q3 q1]], ask_model(THREADS, 'q2')
    assert_equal ['q3', %w[q4 q2 q1]], ask_model(THREADS, 'gone')
  end

  def test_a_new_question_opens_no_conversation_and_lists_every_thread
    assert_equal [nil, %w[q4 q3 q2 q1]], ask_model(THREADS, 'new')
    assert_equal [nil, %w[q2]], ask_model([{ id: 'q2', status: 'resolved' }], nil)
  end

  def thread(id, status, text)
    { id:, status:, anchor: { kind: 'finding', finding_id: 'f1', commit: 'abcdef1234567', path: 'a.rb', start: 3, end: 3 },
      messages: [{ who: 'reviewer', text: }] }
  end

  def questions_prompt(threads, override)
    run_page(%w[questionLine questionsPrompt], "questionsPrompt({ repo: 'o/r', number: 7, url: null }, #{threads.to_json}, #{override.to_json})")
  end

  def test_the_prompt_lists_held_and_sent_questions_once_with_the_one_being_sent_replacing_its_stored_copy
    threads = [thread('q1', 'held', 'Old text'), thread('q2', 'sent', 'Waiting'), thread('q3', 'answered', 'Done'), thread('q4', 'resolved', 'Gone')]
    follow_up = thread('q1', 'sent', 'Old text').merge(messages: [{ who: 'reviewer', text: 'Old text' }, { who: 'reviewer', text: 'Follow-up' }])
    prompt = questions_prompt(threads, follow_up)
    assert_equal %w[q2 q1], prompt.scan(/^- (q\d),/).flatten
    assert_includes prompt, "- q1, a.rb:3 at abcdef1234 (finding f1):\n    Follow-up"
    refute_includes prompt, '    Old text'
  end

  def test_a_follow_up_on_an_answered_conversation_and_a_new_thread_join_the_prompt
    prompt = questions_prompt([thread('q3', 'answered', 'Done')], thread('q9', 'sent', 'New'))
    assert_equal %w[q9], prompt.scan(/^- (q\d),/).flatten
    assert_equal %w[q3], questions_prompt([thread('q3', 'sent', 'Done')], nil).scan(/^- (q\d),/).flatten
  end

  def test_the_prompt_keeps_the_skill_steps
    prompt = questions_prompt([], nil)
    assert_includes prompt, "1. List the questions: review-page threads --key o/r/7\n   Answer every \"sent\" thread and ignore \"held\" ones."
    assert_includes prompt, '3. Post each answer: review-page answer --key o/r/7 --thread <id> --text-file <file>'
  end

  def ask_next(fresh, text)
    run_page(%w[askNext], "askNext(#{fresh.to_json}, { kind: 'finding' }, #{text.to_json}, 't2', 'q9')")
  end

  def test_a_follow_up_appends_to_the_thread_as_it_is_now_and_sends_it
    fresh = { id: 'q1', status: 'answered', messages: [{ who: 'reviewer', text: 'Why?' }, { who: 'claude', text: 'Because.' }] }
    assert_equal({ 'id' => 'q1', 'status' => 'sent', 'sent_at' => 't2',
                   'messages' => [{ 'who' => 'reviewer', 'text' => 'Why?' }, { 'who' => 'claude', 'text' => 'Because.' }, { 'who' => 'reviewer', 'text' => 'And?', 'at' => 't2' }] },
                 ask_next(fresh, 'And?'))
  end

  def test_a_new_question_is_a_sent_thread_anchored_on_the_finding
    assert_equal({ 'id' => 'q9', 'anchor' => { 'kind' => 'finding' }, 'status' => 'sent', 'sent_at' => 't2', 'created_at' => 't2',
                   'messages' => [{ 'who' => 'reviewer', 'text' => 'Why?', 'at' => 't2' }] },
                 ask_next(nil, 'Why?'))
    assert PAGE.include?("const fresh = current && (threadList().find((t) => t.id === current.id) || current);"), 'Send reads the thread as it is at the click, not at the last render'
  end

  def test_a_reply_on_a_line_thread_keeps_an_answer_that_arrived_since_the_last_render
    fresh = { status: 'answered', messages: [{ who: 'reviewer', text: 'Why?' }, { who: 'claude', text: 'Because.' }] }
    assert_equal({ 'status' => 'held', 'messages' => [{ 'who' => 'reviewer', 'text' => 'Why?' }, { 'who' => 'claude', 'text' => 'Because.' }, { 'who' => 'reviewer', 'text' => 'And?', 'at' => 't2' }] },
                 run_page(%w[lineReply], "lineReply(#{fresh.to_json}, 'And?', 't2')"))
    assert_equal 'sent', run_page(%w[lineReply], "lineReply({ status: 'sent', messages: [] }, 'More', 't2')")['status']
    assert PAGE.include?('lineReply(threadList().find((x) => x.id === t.id) || t,'), 'Reply reads the thread as it is at the click'
  end

  def test_the_ask_box_sends_with_a_round_labelled_button
    assert_equal ['Send to Claude', 'Send held questions to Claude', 'Send to Claude'],
                 run_page(%w[sendLabel], "[sendLabel('Why?', 2), sendLabel('  ', 2), sendLabel('', 0)]")
    refute PAGE.include?('function findingQuestions('), 'findingQuestions is replaced by askView'
  end

  def test_the_finding_counts_its_questions_to_claude
    assert_equal ['Asked Claude · 1 question', 'Asked Claude · 3 questions'], run_page(%w[askedLabel], '[askedLabel(1), askedLabel(3)]')
    assert PAGE.include?('comment, askedRow(f), prose, rowsCard'), 'the row sits under the comment'
  end
end
