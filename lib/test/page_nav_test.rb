require 'minitest/autorun'
require 'open3'
require 'json'

class PageNavTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))

  def run_page(names, expression)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    functions = names.map { PAGE[/^function #{it}\(.*?^}$/m] or flunk "function #{it}( not found at the start of a line" }
    out, err, status = Open3.capture3('node', '-e', "#{functions.join("\n")}\nconsole.log(JSON.stringify(#{expression}));")
    assert status.success?, err
    JSON.parse(out)
  end

  ITEMS = [{ id: 'a1', slot: 'c1' }, { id: 'x1', slot: 'c1', ext: true }, { id: 'a2', slot: 'c1' },
           { id: 'b1', slot: 'c3' }, { id: 'r1', slot: 'gone' }, { id: 'n1', slot: nil }].freeze
  ORDER = %w[c1 c2 c3].freeze

  def walk(id, items = ITEMS)
    run_page(%w[commitWalk], "commitWalk(#{items.to_json}, #{id.to_json}, #{ORDER.to_json})")
  end

  def test_findings_count_inside_their_commit_with_their_own_before_external_ones
    assert_equal({ 'n' => 1, 'of' => 2, 'prev' => { 'slot' => 'c1' }, 'next' => { 'id' => 'a2' } }, walk('a1'))
    assert_equal({ 'n' => 2, 'of' => 2, 'prev' => { 'id' => 'a1' }, 'next' => { 'id' => 'x1' } }, walk('a2'))
  end

  def test_the_last_finding_leads_on_to_the_next_commit_first_finding_or_its_page
    assert_equal({ 'n' => 1, 'of' => 1, 'prev' => { 'id' => 'a2' }, 'next' => { 'slot' => 'c2' } }, walk('x1'))
    assert_equal({ 'n' => 1, 'of' => 1, 'prev' => { 'slot' => 'c1' }, 'next' => { 'id' => 'a1' } },
                 walk('a0', [{ id: 'a0', slot: 'c1' }, { id: 'a1', slot: 'c2' }]))
  end

  def test_the_finding_on_screen_keeps_its_place_once_dismissed
    assert_includes PAGE[/^function walkOf\(.*?^}$/m], "f.id === id || (f.file && f.decision !== 'dropped' && !resolvedOnGitHub(f))"
  end

  def test_the_last_commit_ends_the_walk_and_removed_or_unplaced_findings_walk_alone
    assert_equal({ 'n' => 1, 'of' => 1, 'prev' => { 'slot' => 'c3' }, 'next' => nil }, walk('b1'))
    assert_equal({ 'n' => 1, 'of' => 1, 'prev' => { 'slot' => 'gone' }, 'next' => nil }, walk('r1'))
    assert_nil walk('n1')
    assert_nil walk('dropped')
  end

  def test_rounds_and_questions_to_claude_are_rows_on_the_pr_page
    assert_equal ['Round 2 · static', 'Round 1 · specs ran', 'Round 3', 'Round 4 · specs not checked', 'Round 5 · no spec applied'],
                 run_page(%w[roundLabel], "[roundLabel({ round: 2, static: true }), roundLabel({ round: 1, specs: 'ran' }), roundLabel({ round: 3 }), roundLabel({ round: 4, specs: 'unchecked', unchecked: true, stack: 'up' }), roundLabel({ round: 5, specs: 'ran', spec_count: 0 })]")
    assert_equal ['Questions to Claude · 1 waiting', 'Questions to Claude', 'Questions to Claude'],
                 run_page(%w[questionsLabel], '[questionsLabel(2, 1), questionsLabel(0, 1), questionsLabel(2, 0)]')
    review = PAGE[/^function reviewView\(.*?^}$/m]
    assert_operator review.index('roundList().map((r) => linkRow('), :>, review.index("`Pushes · ${"), 'round rows sit after Pushes'
    assert_includes review, 'sendButton(false)'
    assert_includes PAGE[/^function threadView\(.*?^}$/m], 'askButtons(`rep-send-${t.id}`, reply, held.length'

  end

  def test_every_page_draws_one_bar_whose_arrows_sit_in_the_phone_top_bar_or_the_page_bar
    refute PAGE.include?('function crumbs('), 'the crumb row is replaced by the page bar'
    %w[findingView commitView fileView reviewView roundView toCheckView changesView].each do |view|
      assert_includes PAGE[/^function #{view}\(.*?^}$/m], 'pageBar(', "#{view} draws a page bar"
    end
    bar = PAGE[/^function pageBar\(.*?^}$/m]
    assert_includes bar, "head.desk === false || panelMode() === 'phone'"
    assert_includes PAGE[/^function topBar\(.*?^}$/m], "panelMode() === 'phone' ? barArrows(ph) : null"
    assert_includes PAGE[/^function barArrows\(.*?^}$/m], "'aria-disabled': 'true'"
    assert_includes PAGE[/^function render\(.*?^}$/m], "rightPanel = null;\n  pageHead = null;"
    assert_includes bar, "h(moves ? 'nav' : 'div'", 'a bar with nothing to move to is not a landmark'
    assert_includes PAGE[/^function findingView\(.*?^}$/m], "`${ext ? 'External finding' : 'Finding'}${walk ? ` ${walk.n} of ${walk.of}` : ''}`"
    refute PAGE.include?('function pushesLink('), 'only the crumb row used it'
  end

  def test_the_top_bar_progress_draws_a_segment_per_finding_with_decided_ones_first
    assert_equal %w[review review posted parked dropped open open],
                 run_page(%w[progressSegments], "progressSegments(['open', 'dropped', 'review', 'open', 'parked', 'posted', 'review'])")
    assert_includes PAGE[/^function topBar\(.*?^}$/m], "progressSegments(mine.map((f) => outcomeBucket(f))).map((k) => h('span', { class: `pr-seg ${k}` }))"
  end

  def test_outcome_colours_tell_posted_queued_dismissed_and_undecided_apart
    colour = ->(bucket) { PAGE[/^\.pr-seg\.#{bucket}, \.pr-sq\.#{bucket} \{ background: (.*?); \}$/, 1] }
    assert_equal 'var(--ok)', colour.('posted')
    assert_equal 'color-mix(in srgb, var(--ok) 45%, var(--surface))', colour.('review')
    assert_equal 'var(--accent)', colour.('dropped')
    assert_equal 'var(--line)', colour.('open')
  end

  def test_every_copy_prompt_button_shows_the_copy_icon_until_it_shows_the_check
    assert_equal 2, PAGE[/^function sendButton\(.*?^}$/m].scan("svgIcon('copy', 14)").size
    assert_includes PAGE, "svgIcon(copiedPost ? 'check' : 'copy', 16)"
    assert_includes PAGE, "svgIcon(copiedPend ? 'check' : 'copy', 16)"
  end
end
