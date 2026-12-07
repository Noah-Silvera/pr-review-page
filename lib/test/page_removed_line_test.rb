require 'minitest/autorun'
require 'open3'
require 'json'

class PageRemovedLineTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))
  PATCH = "@@ -3,4 +3,3 @@\n c3\n-old4\n-old5\n+new4\n c6".freeze

  def run_page(names, expression, setup: '')
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    functions = names.map { PAGE[/^function #{it}\(.*?^}$/m] || PAGE[/^const #{it} = [^\n]*$/] or flunk "#{it} not found at the start of a line" }
    short = PAGE[/^const short = .*$/] or flunk 'const short not found'
    out, err, status = Open3.capture3('node', '-e', "#{short}\n#{setup}\n#{functions.join("\n")}\nconsole.log(JSON.stringify(#{expression}));")
    assert status.success?, err
    JSON.parse(out)
  end

  def select(steps)
    setup = "const S = { sel: null }; function render() {}\nconst location = { hash: '' }; const routeOf = () => ({ params: {} }); function addressSet() {}\nconst ctx = { key: 'k', path: 'a.rb', commit: 'c1', text: 'l1\\nl2\\nl3\\nnew4\\nl6', removed: new Map([[4, 'old4'], [5, 'old5']]) };"
    calls = steps.map { |n, shift, side| "selectLine(ctx, #{n}, #{shift}, #{side.to_json});" }.join(' ')
    run_page(%w[lineKey selectLine], "(() => { #{calls} return S.sel; })()", setup:)
  end

  def test_a_removed_line_is_selected_on_the_left_with_its_removed_text
    sel = select([[4, false, 'LEFT']])
    assert_equal ['LEFT', 4, 4, 'old4'], sel.values_at('side', 'start', 'end', 'endText')
  end

  def test_a_new_file_line_is_selected_on_the_right_with_its_text
    sel = select([[4, false, 'RIGHT']])
    assert_equal ['RIGHT', 'new4'], sel.values_at('side', 'endText')
  end

  def test_shift_click_extends_a_range_on_the_same_side_and_takes_the_last_lines_text
    sel = select([[4, false, 'LEFT'], [5, true, 'LEFT']])
    assert_equal [4, 5, 'old5'], sel.values_at('start', 'end', 'endText')
  end

  def test_shift_click_on_the_other_side_starts_a_new_selection_instead_of_a_range
    sel = select([[4, false, 'LEFT'], [4, true, 'RIGHT']])
    assert_equal ['RIGHT', 4, 4], sel.values_at('side', 'start', 'end')
  end

  def test_clicking_the_selected_removed_line_again_clears_it_but_the_same_number_on_the_right_does_not
    assert_nil select([[4, false, 'LEFT'], [4, false, 'LEFT']])
    assert_equal 'RIGHT', select([[4, false, 'LEFT'], [4, false, 'RIGHT']])['side']
  end

  def cards(items, this_id = nil)
    run_page(%w[lineKey cardsByLine], "Object.fromEntries([...cardsByLine(#{items.to_json}, #{this_id.to_json}).entries()].map(([k, v]) => [String(k), v.map((c) => c.id)]))")
  end

  def test_a_finding_on_a_removed_line_does_not_share_a_slot_with_one_on_the_same_new_line_number
    assert_equal({ 'L4' => %w[a], '4' => %w[b] }, cards([{ id: 'a', line: 4, side: 'LEFT' }, { id: 'b', line: 4 }]))
  end

  def test_an_external_comment_on_the_new_line_is_not_folded_into_this_removed_line_finding
    items = [{ id: 'a', line: 4, side: 'LEFT' }, { id: 'g', line: 4, source: 'github', author: 'x' }]
    assert_equal({ 'L4' => %w[a], '4' => %w[g] }, cards(items, 'a'))
  end

  def rows_around(side, from, to)
    rows = [{ n: 3 }, { type: '-', old: 4 }, { type: '-', old: 5 }, { type: '+', n: 4 }, { n: 5 }, { skip: { from: 6, to: 9 } }]
    run_page(%w[rowsAround], "rowsAround(#{rows.to_json}, #{from}, #{to}, 1, #{side.to_json}).map((r) => r.skip ? 'skip' : r.type === '-' ? '-' + r.old : String(r.n))")
  end

  def test_the_focus_window_around_a_removed_line_counts_old_line_numbers
    assert_equal %w[3 -4 -5], rows_around('LEFT', 4, 4)
  end

  def test_the_focus_window_around_a_new_line_ignores_removed_rows_with_the_same_number
    assert_equal %w[-5 4 5], rows_around('RIGHT', 4, 4)
  end

  def test_a_question_on_a_removed_line_tells_claude_which_version_of_the_file_it_means
    thread = { id: 'q1', anchor: { path: 'a.rb', commit: 'c1c1c1c1c1c1', start: 4, end: 5, side: 'LEFT' }, messages: [{ who: 'reviewer', text: 'why?' }] }
    line = run_page(%w[questionLine], "questionLine(#{thread.to_json})")
    assert_includes line, 'a.rb:4-5 (removed lines of the file before this commit)'
  end

  def test_a_question_on_a_new_line_reads_as_before
    thread = { id: 'q1', anchor: { path: 'a.rb', commit: 'c1c1c1c1c1c1', start: 4, end: 4 }, messages: [{ who: 'reviewer', text: 'why?' }] }
    refute_includes run_page(%w[questionLine], "questionLine(#{thread.to_json})"), 'removed'
  end
end
