require 'minitest/autorun'
require 'open3'
require 'json'

class PageToCheckTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))
  VIEWER = 'noah'.freeze
  T0 = '2026-11-20T10:00:00Z'.freeze
  T1 = '2026-11-21T10:00:00Z'.freeze

  def extract
    functions = %w[doneMoment reopenMoment needsCall lifecycle ruledOut toCheckGroups evidenceChips].map do |name|
      PAGE[/^function #{name}\(.*?^}$/m] or flunk "function #{name}( not found at the start of a line"
    end
    consts = %w[EPOCH later latest myLatest TO_CHECK_SECTION].map { |name| PAGE[/^const #{name} = .*$/] or flunk "const #{name} not found" }
    [*consts, *functions].join("\n")
  end

  def node(expression)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    out, err, status = Open3.capture3('node', '-e', "#{extract}\nconsole.log(JSON.stringify(#{expression}));")
    assert status.success?, err
    JSON.parse(out)
  end

  def own(id, extra = {})
    { 'id' => id, 'source' => 'claude' }.merge(extra)
  end

  def sample
    findings = [
      own('f-check'),
      own('f-wait'),
      own('f-draft'),
      own('f-done', 'done_at' => T1),
      own('f-reopened', 'done_at' => T0, 'reopened_at' => T1),
      { 'id' => 'g-theirs', 'source' => 'github', 'author' => 'davide' },
      { 'id' => 'g-mine', 'source' => 'github', 'author' => VIEWER }
    ]
    gh = {
      'f-check' => { 'state' => 'posted', 'created_at' => T0 },
      'f-wait' => { 'state' => 'posted', 'created_at' => T0 },
      'f-done' => { 'state' => 'posted', 'created_at' => T0 },
      'f-reopened' => { 'state' => 'posted', 'created_at' => T0 },
      'g-theirs' => { 'state' => 'posted', 'created_at' => T0 },
      'g-mine' => { 'state' => 'posted', 'author' => VIEWER, 'created_at' => T0 }
    }
    checks = { 'f-check' => { 'head' => 'abc', 'verdict' => 'fixed' } }
    [findings, gh, checks]
  end

  def groups(findings, gh, checks)
    node("(() => { const g = toCheckGroups(#{JSON.generate(findings)}, #{JSON.generate(gh)}, #{JSON.generate(checks)}, #{JSON.generate(VIEWER)}, () => []);" \
         'return Object.fromEntries(Object.entries(g).map(([k, v]) => [k, v.map((f) => f.id)])); })()')
  end

  def test_each_finding_lands_in_one_section
    got = groups(*sample)
    assert_equal %w[f-check f-reopened], got['mine']
    assert_equal ['g-theirs'], got['others']
    assert_equal %w[f-wait g-mine], got['waiting']
    assert_equal ['f-draft'], got['draft']
    assert_equal ['f-done'], got['done']
  end

  def test_an_own_finding_with_no_check_and_no_reply_is_never_to_check
    findings, gh, = sample
    got = groups(findings.reject { |f| f['id'] == 'f-reopened' }, gh, {})
    assert_equal [], got['mine']
  end

  def test_someone_elses_comment_is_listed_only_when_it_is_to_check
    findings = [{ 'id' => 'g-theirs', 'source' => 'github', 'author' => 'davide', 'done_at' => T1 }]
    got = groups(findings, { 'g-theirs' => { 'state' => 'posted', 'created_at' => T0 } }, {})
    assert_equal [], got['others']
    assert_equal [], got['done']
  end

  def test_a_candidate_claude_ruled_out_is_in_no_section
    findings = [own('dropped-1', 'decision' => 'dropped', 'reason' => 'The guard already covers it', 'commit' => nil)]
    got = groups(findings, {}, {})
    assert_equal [], got.values.flatten
  end

  def test_a_disagreement_keeps_the_finding_to_check
    findings = [own('f-check', 'call' => { 'verdict' => 'disagree', 'at' => T1, 'head' => 'abc' })]
    got = groups(findings, { 'f-check' => { 'state' => 'posted', 'created_at' => T0 } }, { 'f-check' => { 'head' => 'abc', 'verdict' => 'fixed' } })
    assert_equal ['f-check'], got['mine']
  end

  def test_chips_name_the_evidence_the_check_holds
    cases = [
      [{ 'verdict' => 'fixed', 'rungs' => { 'spec' => { 'status' => 'fixed' }, 'walk' => { 'status' => 'fixed' }, 'reading' => { 'status' => 'looks_fixed' } } },
       ['repro red→green', 'walked', 'reading']],
      [{ 'verdict' => 'checked_in_diff', 'rungs' => { 'spec' => { 'status' => 'none' }, 'walk' => { 'status' => 'none' }, 'reading' => { 'status' => 'checked_in_diff' } } }, ['diff only']],
      [{ 'verdict' => 'partly', 'rungs' => { 'spec' => { 'status' => 'partly' }, 'walk' => { 'status' => 'not_needed' } } }, ['repro partly green']],
      [{ 'verdict' => 'checked_in_diff' }, ['diff only']],
      [{ 'verdict' => 'cant_tell', 'rungs' => {} }, []]
    ]
    got = node("#{JSON.generate(cases.map(&:first))}.map((c) => evidenceChips(c))")
    assert_equal cases.map(&:last), got
  end

  def state_node(state, expression)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    names = %w[allCommits findingForThread repliesFor replyText supersededDraft unpostedReplies missingCommit]
    code = names.map { PAGE[/^const #{it} = .*?;$/m] || PAGE[/^function #{it}\(.*?^}$/m] or flunk "#{it} not found" }.join("\n")
    out, err, status = Open3.capture3('node', '-e', "const S = #{JSON.generate(state)};\n#{code}\nconsole.log(JSON.stringify(#{expression}));")
    assert status.success?, err
    JSON.parse(out)
  end

  def reply(id, extra = {})
    { id => { 'thread' => 'f1', 'reply_decision' => 'open', 'draft_reply' => 'Fixed in abc.' }.merge(extra) }
  end

  def unposted(assess, ghreply = {})
    state = { 'findings' => { 'f1' => {} }, 'gh' => {}, 'assess' => assess, 'ghReply' => ghreply }
    state_node(state, "unpostedReplies({ id: 'f1' }).map((a) => a.id)")
  end

  def test_an_open_draft_reply_with_text_is_unposted
    assert_equal ['reply-f1-1'], unposted(reply('reply-f1-1'))
  end

  def test_a_posted_reply_is_not_unposted
    assert_equal [], unposted(reply('reply-f1-1'), 'reply-f1-1' => { 'state' => 'posted', 'created_at' => T1 })
  end

  def test_a_reply_in_the_pending_review_is_still_unposted
    assert_equal ['reply-f1-1'], unposted(reply('reply-f1-1'), 'reply-f1-1' => { 'state' => 'pending' })
  end

  def test_a_dropped_reply_is_not_unposted
    assert_equal [], unposted(reply('reply-f1-1', 'reply_decision' => 'dropped'))
  end

  def test_a_superseded_draft_is_not_unposted
    assess = reply('reply-f1-1', 'round' => 1).merge(reply('reply-f1-2', 'round' => 2, 'draft_reply' => 'Newer.'))
    assert_equal ['reply-f1-2'], unposted(assess)
  end

  def test_a_reply_with_no_text_is_not_unposted
    assert_equal [], unposted(reply('reply-f1-1', 'draft_reply' => ''))
    assert_equal [], unposted(reply('reply-f1-1', 'draft_reply' => nil))
  end

  def test_a_commit_is_missing_only_when_neither_current_nor_rewritten
    state = { 'data' => { 'commits' => [{ 'sha' => 'aaa' }], 'rewritten_commits' => [{ 'sha' => 'rrr' }] } }
    got = state_node(state, "['aaa', 'rrr', 'zzz', '', null].map((s) => missingCommit(s))")
    assert_equal [false, false, true, false, false], got
  end

  def settled_state(assess, gh)
    names = %w[doneMoment reopenMoment needsCall lifecycle ruledOut toCheckGroups myLatest later latest EPOCH TO_CHECK_SECTION allCommits findingForThread repliesFor replyText supersededDraft unpostedReplies mySettledReplies stateOf]
    code = names.map { PAGE[/^const #{it} = .*?;$/m] || PAGE[/^function #{it}\(.*?^}$/m] or flunk "#{it} not found" }.join("\n")
    state = { 'findings' => { 'g1' => { 'id' => 'g1', 'source' => 'github', 'author' => 'davide' } }, 'gh' => gh, 'assess' => assess, 'ghReply' => {}, 'check' => {}, 'snapshot' => { 'viewer' => VIEWER } }
    expr = "(() => { const f = S.findings.g1; const g = toCheckGroups([f], S.gh, S.check, '#{VIEWER}', mySettledReplies); return { state: stateOf(f), others: g.others.map((x) => x.id), unposted: unpostedReplies(f).length }; })()"
    out, err, status = Open3.capture3('node', '-e', "const S = #{JSON.generate(state)};\n#{code}\nconsole.log(JSON.stringify(#{expr}));")
    assert status.success?, err
    JSON.parse(out)
  end

  def theirs_gh(replies = [])
    { 'g1' => { 'state' => 'posted', 'author' => 'davide', 'created_at' => T0, 'replies' => replies } }
  end

  def finalized(extra = {})
    reply('reply-g1-1', { 'thread' => 'g1', 'reply_body' => 'Done', 'reply_decision' => 'approved', 'reply_finalized' => true, 'reply_finalized_at' => T1 }.merge(extra))
  end

  def test_a_finalized_unposted_reply_settles_the_comment_it_answers
    got = settled_state(finalized, theirs_gh)
    refute_equal 'to_check', got['state']
    assert_equal [], got['others']
    assert_equal 0, got['unposted']
  end

  def test_an_approved_but_unfinalized_reply_does_not_settle_the_comment
    got = settled_state(finalized('reply_finalized' => false, 'reply_finalized_at' => nil), theirs_gh)
    assert_equal 'to_check', got['state']
    assert_equal ['g1'], got['others']
    assert_equal 1, got['unposted']
  end

  def test_a_later_github_reply_from_them_brings_a_finalized_comment_back_to_check
    got = settled_state(finalized, theirs_gh([{ 'author' => 'davide', 'created_at' => '2026-11-22T10:00:00Z' }]))
    assert_equal 'to_check', got['state']
    assert_equal ['g1'], got['others']
  end

  def test_a_dropped_finalized_reply_settles_nothing
    got = settled_state(finalized('reply_decision' => 'dropped'), theirs_gh)
    assert_equal 'to_check', got['state']
  end

  def test_the_page_routes_and_links_the_view
    assert_includes PAGE, "hash === 'to-check'"
    assert_includes PAGE, "href: '#to-check'"
    assert_includes PAGE, '@media (max-width: 640px)'
  end
end
