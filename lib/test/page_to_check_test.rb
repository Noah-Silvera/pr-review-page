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
    consts = %w[EPOCH later latest TO_CHECK_SECTION].map { |name| PAGE[/^const #{name} = .*$/] or flunk "const #{name} not found" }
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
       ['spec red→green', 'walked', 'reading']],
      [{ 'verdict' => 'checked_in_diff', 'rungs' => { 'spec' => { 'status' => 'none' }, 'walk' => { 'status' => 'none' }, 'reading' => { 'status' => 'checked_in_diff' } } }, ['diff only']],
      [{ 'verdict' => 'partly', 'rungs' => { 'spec' => { 'status' => 'partly' }, 'walk' => { 'status' => 'not_needed' } } }, ['spec partly green']],
      [{ 'verdict' => 'checked_in_diff' }, ['diff only']],
      [{ 'verdict' => 'cant_tell', 'rungs' => {} }, []]
    ]
    got = node("#{JSON.generate(cases.map(&:first))}.map((c) => evidenceChips(c))")
    assert_equal cases.map(&:last), got
  end

  def test_the_page_routes_and_links_the_view
    assert_includes PAGE, "hash === 'to-check'"
    assert_includes PAGE, "href: '#to-check'"
    assert_includes PAGE, '@media (max-width: 640px)'
  end
end
