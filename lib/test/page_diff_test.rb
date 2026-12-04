require 'minitest/autorun'
require 'open3'
require 'json'

class PageDiffTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))
  PATCH = "@@ -3,3 +3,3 @@ def a\n c3\n-old4\n+new4\n c5\n@@ -9,2 +9,3 @@\n c9\n+new10\n c11".freeze
  TEXT = (1..14).map { "line #{it}" }.join("\n")

  def diff_rows(patch, text, open = [])
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    function = PAGE[/^function diffRows\(.*?^}$/m] or flunk 'function diffRows( not found at the start of a line'
    script = "#{function}\nconsole.log(JSON.stringify(diffRows(#{patch.to_json}, #{text.to_json}, new Set(#{open.to_json}))));"
    out, err, status = Open3.capture3('node', '-e', script)
    assert status.success?, err
    JSON.parse(out)
  end

  def range_rows(patch, text, marked, open = [], whole = false)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    functions = %w[diffRows rangeDiffRows].map { |name| PAGE[/^function #{name}\(.*?^}$/m] or flunk "function #{name}( not found at the start of a line" }
    script = "#{functions.join("\n")}\nconsole.log(JSON.stringify(rangeDiffRows(#{patch.to_json}, #{text.to_json}, new Set(#{marked.to_json}), new Set(#{open.to_json}), #{whole})));"
    out, err, status = Open3.capture3('node', '-e', script)
    assert status.success?, err
    JSON.parse(out)
  end

  def shape(rows)
    rows.map { it['skip'] ? "#{it['skip']['from']}-#{it['skip']['to']}" : "#{it['type']}#{it['type'] == '-' ? it['old'] : it['n']}" }
  end

  def test_a_range_keeps_only_the_versions_differing_lines_and_three_lines_around_them
    rows = range_rows(PATCH, TEXT, ['+new10'])
    assert_equal %w[1-6 7 8 9 +10 11 12 13 14-14], shape(rows)
    assert_equal ['new4', 'line 7'], [range_rows(PATCH, TEXT, ['+new10'], [1])[3]['text'], rows[1]['text']]
  end

  def test_a_line_only_the_old_version_removed_keeps_its_place_and_the_rest_of_the_patch_is_context
    assert_equal %w[1 2 3 -4 4 5 6 7-14], shape(range_rows(PATCH, TEXT, ['-old4']))
  end

  def test_an_opened_range_stretch_and_the_whole_file_show_every_line
    assert_equal %w[1 2 3 -4 4 5 6 7 8 9 10 11 12 13 14], shape(range_rows(PATCH, TEXT, ['-old4'], [7]))
    assert_equal %w[1 2 3 -4 4 5 6 7 8 9 10 11 12 13 14], shape(range_rows(PATCH, TEXT, ['-old4'], [], true))
  end

  def test_without_the_files_text_a_range_keeps_the_patch_rows_near_the_change
    assert_equal %w[1-2 3 -4 4 5 6-11], shape(range_rows(PATCH, nil, ['-old4'], [6], true))
  end

  def test_unchanged_stretches_before_between_and_after_the_hunks_become_skips
    assert_equal %w[1-2 3 -4 +4 5 6-8 9 +10 11 12-14], shape(diff_rows(PATCH, TEXT))
  end

  def test_an_opened_stretch_gives_its_lines_from_the_file
    rows = diff_rows(PATCH, TEXT, [6])
    assert_equal %w[1-2 3 -4 +4 5 6 7 8 9 +10 11 12-14], shape(rows)
    assert_equal 'line 7', rows[6]['text']
  end

  def test_without_the_files_text_there_is_no_trailing_skip_and_no_stretch_opens
    assert_equal %w[1-2 3 -4 +4 5 6-8 9 +10 11], shape(diff_rows(PATCH, nil, [1, 6]))
  end

  def test_a_trailing_newline_is_not_a_line
    assert_equal %w[1-2 3 -4 +4 5 6-8 9 +10 11 12-14], shape(diff_rows(PATCH, "#{TEXT}\n"))
  end

  def test_the_phone_cut_keeps_a_few_rows_around_the_finding_inside_its_stretch
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    functions = %w[diffRows rowsAround].map { PAGE[/^function #{it}\(.*?^}$/m] or flunk "function #{it}( not found at the start of a line" }
    long = (1..2000).map { "line #{it}" }.join("\n")
    patch = "@@ -9,3 +9,3 @@\n c9\n-old10\n+new10\n c11\n@@ -1989,3 +1989,3 @@\n c1989\n-o\n+n\n c1991"
    script = "#{functions.join("\n")}\nconst rows = diffRows(#{patch.to_json}, #{long.to_json}, new Set([12]));\n" \
             'console.log(JSON.stringify([rowsAround(rows, 1000, 1001, 3).map((r) => r.n), rowsAround(rows, 10, 10, 3).map((r) => r.skip ? "skip" : r.n)]));'
    out, err, status = Open3.capture3('node', '-e', script)
    assert status.success?, err
    far, near = JSON.parse(out)
    assert_equal (997..1004).to_a, far
    assert_equal [9, nil, 10, 11, 12, 13], near
  end

  def cards(findings, this_id)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    function = PAGE[/^function cardsByLine\(.*?^}$/m] or flunk 'function cardsByLine( not found at the start of a line'
    line_key = PAGE[/^const lineKey = [^\n]*$/] or flunk 'const lineKey not found at the start of a line'
    out, err, status = Open3.capture3('node', '-e', "#{line_key}\n#{function}\nconsole.log(JSON.stringify([...cardsByLine(#{findings.to_json}, #{this_id.to_json})]));")
    assert status.success?, err
    JSON.parse(out).to_h
  end

  def test_this_finding_takes_the_external_findings_on_its_line_and_the_rest_get_their_own_cards
    findings = [{ id: 'f1', line: 59 }, { id: 'g1', line: 59, source: 'github', author: 'coderabbitai' },
                { id: 'f2', line: 71 }, { id: 'g2', line: 71, source: 'github', author: 'coderabbitai' }]
    assert_equal({ 59 => [{ 'id' => 'f1', 'kind' => 'this', 'also' => ['coderabbitai'] }],
                   71 => [{ 'id' => 'f2', 'kind' => 'own' }, { 'id' => 'g2', 'kind' => 'ext' }] }, cards(findings, 'f1'))
  end

  def test_without_this_finding_every_finding_gets_its_card
    assert_equal({ 3 => [{ 'id' => 'g1', 'kind' => 'ext' }, { 'id' => 'f1', 'kind' => 'own' }] },
                 cards([{ id: 'g1', line: 3, source: 'github', author: 'x' }, { id: 'f1', line: 3 }], nil))
  end

  def test_the_diff_switch_is_a_pressed_button_group_and_show_more_is_gone
    assert PAGE.include?("h('div', { class: 'tabs', role: 'group', 'aria-label': 'Diff view' }, pick('changes'), pick('whole'))"), 'Diff view group'
    refute PAGE.include?('Show more above'), 'Show more above'
    refute PAGE.include?('S.expand'), 'S.expand'
  end

  def commit_file_default(paths, with_findings)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    function = PAGE[/^function commitFileDefault\(.*?^}$/m] or flunk 'function commitFileDefault( not found at the start of a line'
    script = "#{function}\nconsole.log(JSON.stringify(commitFileDefault({ files: #{paths.map { { path: it } }.to_json} }, new Map(#{with_findings.map { [it, []] }.to_json}))));"
    out, err, status = Open3.capture3('node', '-e', script)
    assert status.success?, err
    JSON.parse(out)
  end

  def test_the_commit_page_opens_the_first_file_with_a_finding_else_the_first_file
    assert_equal 'b.rb', commit_file_default(%w[a.rb b.rb c.rb], %w[c.rb b.rb])
    assert_equal 'a.rb', commit_file_default(%w[a.rb b.rb], [])
    assert_nil commit_file_default([], [])
  end

  def test_the_open_file_row_is_marked_current_and_the_stacked_file_cards_are_gone
    assert PAGE.include?("'aria-current': !outFull && file.path === open?.path ? 'true' : null"), 'aria-current on the open file row'
    refute PAGE.include?('S.wholeFile'), 'S.wholeFile'
    refute PAGE.include?('fileTarget'), 'fileTarget'
  end

  def split_file(route)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    function = PAGE[/^function splitFile\(.*?^}$/m] or flunk 'function splitFile( not found at the start of a line'
    out, err, status = Open3.capture3('node', '-e', "#{function}\nconsole.log(JSON.stringify(splitFile(#{route.to_json})));")
    assert status.success?, err
    JSON.parse(out)
  end

  def test_a_file_route_splits_into_its_commit_route_and_a_zero_based_file
    assert_equal({ 'route' => 'commit-3', 'file' => 1 }, split_file('commit-3/file-2'))
    assert_equal({ 'route' => 'rewritten-abc123', 'file' => 0 }, split_file('rewritten-abc123/file-1'))
    assert_equal({ 'route' => 'commit-3', 'file' => nil }, split_file('commit-3'))
  end

  def test_phones_read_the_diff_from_a_bottom_bar
    assert PAGE.include?("h('a', { class: 'btn primary cp-read'"), 'Read the diff bar'
    assert PAGE.include?("'Read the whole diff'"), 'Read the whole diff link'
  end

  def test_context_rows_and_opened_stretches_carry_their_old_numbers
    patch = "@@ -2,2 +2,4 @@\n c2\n+a\n+b\n c3\n@@ -8,2 +10,2 @@\n c8\n-x\n+y"
    rows = diff_rows(patch, TEXT, [1, 6, 12])
    context = rows.select { it['type'] == '' }.map { [it['n'], it['old']] }
    assert_equal [[1, 1], [2, 2], [5, 3], [6, 4], [7, 5], [8, 6], [9, 7], [10, 8], [12, 10], [13, 11], [14, 12]], context
  end

  def test_a_new_file_has_no_stretch_and_a_removed_file_keeps_its_old_numbers
    assert_equal %w[+1 +2], shape(diff_rows("@@ -0,0 +1,2 @@\n+a\n+b", "a\nb"))
    assert_equal %w[-1 -2], shape(diff_rows("@@ -1,2 +0,0 @@\n-a\n-b", nil))
  end

  def card_actions(expression)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    functions = %w[written cardActions].map { |name| PAGE[/^function #{name}\(.*?^}$/m] or flunk "function #{name}( not found at the start of a line" }
    out, err, status = Open3.capture3('node', '-e', "#{functions.join("\n")}\nconsole.log(JSON.stringify(#{expression}));")
    assert status.success?, err
    JSON.parse(out)
  end

  def test_my_open_finding_card_offers_dismiss_park_and_write
    assert_equal %w[dismiss park write], card_actions("cardActions({ id: 'f', decision: 'open' }, 'open', false, false)")
    assert_equal %w[dismiss park edit], card_actions("cardActions({ id: 'f', decision: 'approved', body: 'Rename it' }, 'queued', false, false)")
    assert_equal %w[dismiss unpark edit], card_actions("cardActions({ id: 'f', decision: 'approved', parked: true, body: 'x' }, 'parked', false, false)")
    assert_equal %w[restore], card_actions("cardActions({ id: 'f', decision: 'dropped' }, 'dropped', false, false)")
  end

  def test_a_github_card_offers_reply_resolve_and_ask
    assert_equal %w[reply resolve ask], card_actions("cardActions({ id: 'g', source: 'github' }, 'external', false, true)")
    assert_equal %w[reply ask], card_actions("cardActions({ id: 'g', source: 'github', resolved: true }, 'external', false, true)")
    assert_equal %w[reply ask], card_actions("cardActions({ id: 'g', source: 'github' }, 'external', true, true)")
    assert_equal %w[reply ask], card_actions("cardActions({ id: 'p', decision: 'approved' }, 'posted', false, false)")
  end

  def test_diff_cards_carry_the_actions_and_the_finding_page_finishes_a_write_reply_or_ask
    card = PAGE[/^function diffCard\(.*?^}$/m]
    assert_includes card, 'cardActions(x, status(x).key, !!S.gh[x.id]?.resolved, theirs(x))'
    assert_includes PAGE[/^function cardAct\(.*?^}$/m], 'S.then = { id: x.id, act: k };'
    assert_match(/addEventListener\('hashchange'.*const then = S\.then; S\.then = null; if \(then\) runThen\(then\);/, PAGE)
  end
end
