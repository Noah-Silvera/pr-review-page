require 'minitest/autorun'
require 'open3'
require 'json'

class PageSplitTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))

  def run_js(call, with_diff_rows: false, names: nil)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    names ||= with_diff_rows ? %w[diffRows splitRows] : %w[splitRows]
    source = names.map { |name| PAGE[/^function #{name}\(.*?^}$/m] or flunk "function #{name}( not found at the start of a line" }.join("\n")
    out, err, status = Open3.capture3('node', '-e', "#{source}\nconsole.log(JSON.stringify(#{call}));")
    assert status.success?, err
    JSON.parse(out)
  end

  def split(rows) = run_js("splitRows(#{rows.to_json})")

  def del(old, text = "o#{old}") = { 'type' => '-', 'old' => old, 'text' => text }
  def add(num, text = "n#{num}") = { 'type' => '+', 'n' => num, 'text' => text }
  def ctx(num, old) = { 'type' => '', 'n' => num, 'old' => old, 'text' => "c#{num}" }

  def test_more_removed_than_added_pads_the_right
    assert_equal [{ 'left' => del(1), 'right' => add(1) }, { 'left' => del(2), 'right' => nil }, { 'left' => del(3), 'right' => nil }],
                 split([del(1), del(2), del(3), add(1)])
  end

  def test_more_added_than_removed_pads_the_left
    assert_equal [{ 'left' => del(1), 'right' => add(1) }, { 'left' => nil, 'right' => add(2) }, { 'left' => nil, 'right' => add(3) }],
                 split([del(1), add(1), add(2), add(3)])
  end

  def test_a_pure_add_and_a_pure_remove_run_pair_with_nothing
    assert_equal [{ 'left' => nil, 'right' => add(1) }, { 'left' => nil, 'right' => add(2) }], split([add(1), add(2)])
    assert_equal [{ 'left' => del(1), 'right' => nil }, { 'left' => del(2), 'right' => nil }], split([del(1), del(2)])
  end

  def test_a_context_row_lands_on_both_sides
    row = ctx(4, 3)
    assert_equal [{ 'left' => row, 'right' => row }], split([row])
  end

  def test_a_note_in_a_run_moves_after_the_last_pair_and_a_note_after_context_stays
    note = { 'note' => 'card-a' }
    after_context = { 'note' => 'card-b' }
    rows = [ctx(1, 1), after_context, del(2), note, del(3), add(2), ctx(3, 4)]
    assert_equal [{ 'left' => ctx(1, 1), 'right' => ctx(1, 1) }, after_context,
                  { 'left' => del(2), 'right' => add(2) }, { 'left' => del(3), 'right' => nil }, note,
                  { 'left' => ctx(3, 4), 'right' => ctx(3, 4) }], split(rows)
  end

  def test_a_note_right_after_the_last_change_row_is_held_too
    note = { 'note' => 'card-a' }
    assert_equal [{ 'left' => nil, 'right' => add(1) }, { 'left' => nil, 'right' => add(2) }, note],
                 split([add(1), note, add(2)])
  end

  def test_hunk_and_skip_rows_pass_through_and_a_removal_after_an_add_starts_a_new_block
    hunk = { 'hunk' => '@@ -1 +1 @@' }
    skip = { 'skip' => { 'from' => 1, 'to' => 3 } }
    assert_equal [skip, hunk, { 'left' => del(1), 'right' => add(1) }, { 'left' => del(2), 'right' => add(2) }, skip],
                 split([skip, hunk, del(1), add(1), del(2), add(2), skip])
  end

  def test_diff_rows_feed_pairs_with_old_and_new_numbers
    patch = "@@ -2,2 +2,3 @@\n c2\n-x\n+y\n+z\n@@ -8,2 +9,2 @@\n c8\n-p\n+q"
    text = (1..12).map { "line #{it}" }.join("\n")
    out = run_js("splitRows(diffRows(#{patch.to_json}, #{text.to_json}, new Set([5])))", with_diff_rows: true)
    pairs = out.map { |r| r['skip'] ? 'skip' : [r['left']&.values_at('old', 'n') || [nil, nil], r['right']&.values_at('old', 'n') || [nil, nil]] }
    expected = ['skip', [[2, 2], [2, 2]], [[3, nil], [nil, 3]], [[nil, nil], [nil, 4]]]
    expected += [[4, 5], [5, 6], [6, 7], [7, 8], [8, 9]].map { |o, n| [[o, n], [o, n]] }
    expected += [[[9, nil], [nil, 10]], 'skip']
    assert_equal expected, pairs
  end

  def test_text_columns_counts_tab_stops
    columns = ['abc', "\tx", "ab\tc", "\t\t", ''].map { |text| run_js("textColumns(#{text.to_json})", names: %w[textColumns]) }
    assert_equal [3, 9, 9, 16, 0], columns
  end
end
