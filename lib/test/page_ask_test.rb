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
    run_page(%w[builtBy threadMode questionLine questionsPrompt], "questionsPrompt({ repo: 'o/r', number: 7, url: null }, #{threads.to_json}, #{override.to_json})")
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

  def change_thread(id, status, text)
    thread(id, status, text).merge(messages: [{ who: 'reviewer', text:, mode: 'change' }])
  end

  def test_an_ask_only_prompt_has_no_sections
    prompt = questions_prompt([thread('q1', 'sent', 'Why?')], nil)
    assert_includes prompt, 'Answer the questions the user asked on the review page'
    refute_includes prompt, 'Make these changes'
    refute_includes prompt, 'Answer these'
  end

  def test_a_change_only_prompt_lists_the_changes_and_leaves_the_policy_to_the_session
    prompt = questions_prompt([change_thread('q1', 'sent', 'Rename it')], nil)
    assert_includes prompt, "Make these changes:\n- q1, a.rb:3 at abcdef1234 (finding f1):\n    Rename it"
    refute_includes prompt, 'Answer these'
    assert_includes prompt, 'the way this session normally develops PRs'
    refute_match(/\bpush\b|\bcommit\b/i, prompt)
  end

  def test_a_mixed_prompt_groups_ask_and_change_threads_and_follows_the_last_reviewer_message
    reopened = thread('q3', 'sent', 'Why?').merge(messages: [{ who: 'reviewer', text: 'Why?', mode: 'change' }, { who: 'claude', text: 'Because' }, { who: 'reviewer', text: 'And?' }])
    prompt = questions_prompt([thread('q1', 'sent', 'Explain'), change_thread('q2', 'held', 'Fix it'), reopened], nil)
    assert_equal %w[q1 q3], prompt[/Answer these.*?\n\n/m].scan(/^- (q\d),/).flatten
    assert_equal %w[q2], prompt[/Make these changes:.*?\n\n/m].scan(/^- (q\d),/).flatten
    assert_includes prompt, 'Do not change code for these.'
  end

  def ask_next(fresh, text, mode = nil)
    run_page(%w[askNext], "askNext(#{fresh.to_json}, { kind: 'finding' }, #{text.to_json}, 't2', 'q9', #{mode.to_json})")
  end

  def test_a_follow_up_appends_to_the_thread_as_it_is_now_and_sends_it
    fresh = { id: 'q1', status: 'answered', messages: [{ who: 'reviewer', text: 'Why?' }, { who: 'claude', text: 'Because.' }] }
    assert_equal({ 'id' => 'q1', 'status' => 'sent', 'sent_at' => 't2',
                   'messages' => [{ 'who' => 'reviewer', 'text' => 'Why?' }, { 'who' => 'claude', 'text' => 'Because.' }, { 'who' => 'reviewer', 'text' => 'And?', 'at' => 't2' }] },
                 ask_next(fresh, 'And?'))
  end

  def test_a_change_request_carries_its_mode_on_the_message_and_an_ask_carries_none
    assert_equal 'change', ask_next(nil, 'Fix it', 'change')['messages'].first['mode']
    refute ask_next(nil, 'Why?', 'ask')['messages'].first.key?('mode')
    refute ask_next(nil, 'Why?')['messages'].first.key?('mode')
  end

  def test_a_new_question_is_a_sent_thread_anchored_on_the_finding
    assert_equal({ 'id' => 'q9', 'anchor' => { 'kind' => 'finding' }, 'status' => 'sent', 'sent_at' => 't2', 'created_at' => 't2',
                   'messages' => [{ 'who' => 'reviewer', 'text' => 'Why?', 'at' => 't2' }] },
                 ask_next(nil, 'Why?'))
    assert PAGE.include?("const fresh = current && (threadList().find((t) => t.id === current.id) || current);"), 'Send reads the thread as it is at the click, not at the last render'
  end

  def test_a_line_question_is_a_conversation_sent_from_its_own_box
    view = PAGE[/^function threadView\(.*?^}$/m]
    assert_includes view, "(t.messages || []).map((m) => askMessage(m))"
    assert_includes view, "h('div', { class: 'askbox' }"
    assert_includes view, 'sendQuestion(t, t.anchor, reply.value, () => {}, mode)'
    assert_includes PAGE[/^function selectionBar\(.*?^}$/m], 'sendQuestion(null, { kind: \'line\''
    assert_includes PAGE[/^function startThread\(.*?^}$/m], "status: 'held'", 'the finding page asks that say they are held stay held'
    refute PAGE.include?('function lineReply('), 'a line reply sends like a follow-up on a finding'
  end

  def test_every_composer_sends_with_ask_and_change_buttons_and_the_round_arrow_is_gone
    refute PAGE.include?('function sendLabel('), 'the round send arrow and its label are replaced by askButtons'
    refute_match(/class: 'send'/, PAGE)
    assert_includes PAGE[/^function askView\(.*?^}$/m], "askButtons(`fq-send-${f.id}`, q, held.length, (mode) => askSend(f, current, q.value, mode))"
    assert_includes PAGE[/^function threadView\(.*?^}$/m], "askButtons(`rep-send-${t.id}`, reply, held.length, (mode) => sendQuestion(t, t.anchor, reply.value, () => {}, mode))"
    assert_includes PAGE[/^function selectionBar\(.*?^}$/m], "label.toLowerCase()"
    assert_equal ['Waiting for Claude to make the change', 'Waiting for Claude'],
                 run_page(%w[threadMode askLine], "[askLine({ status: 'sent', messages: [{ who: 'reviewer', mode: 'change' }] }), askLine({ status: 'sent', messages: [{ who: 'reviewer' }] })]")
    refute PAGE.include?('function findingQuestions('), 'findingQuestions is replaced by askView'
  end

  def test_the_finding_counts_its_questions_to_claude
    assert_equal ['Asked Claude · 1 question', 'Asked Claude · 3 questions'], run_page(%w[askedLabel], '[askedLabel(1), askedLabel(3)]')
    assert_equal 2, PAGE.scan('comment, askedRow(f)').size, 'the row sits under the comment, with or without a check'
  end
end
