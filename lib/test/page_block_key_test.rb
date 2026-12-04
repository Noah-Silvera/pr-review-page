require 'minitest/autorun'
require 'open3'
require 'json'

class PageBlockKeyTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))

  def keys(ctx_a, rows_a, ctx_b = ctx_a, rows_b = rows_a, hl_a: 1, hl_b: 1)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    source = PAGE[/^function blockKey\(.*?^}$/m] or flunk 'function blockKey( not found at the start of a line'
    call = "[blockKey(#{ctx_a.to_json}, #{rows_a.to_json}, #{hl_a.to_json}), blockKey(#{ctx_b.to_json}, #{rows_b.to_json}, #{hl_b.to_json})]"
    out, err, status = Open3.capture3('node', '-e', "#{source}\nconsole.log(JSON.stringify(#{call}));")
    assert status.success?, err
    JSON.parse(out)
  end

  CTX = { key: 'cc1-app.rb', split: false, still: false, openSkip: true }.freeze

  def unified
    [{ hunk: '@@ -1 +1 @@' }, { type: ' ', n: 1, text: 'a' }, { type: '-', old: 2, text: 'b' }, { type: '+', n: 2, text: 'c' }, { skip: { from: 3, to: 9 } }]
  end

  def split
    [{ left: { type: '-', old: 2, text: 'b' }, right: { type: '+', n: 2, text: 'c' } }, { left: { type: ' ', old: 3, n: 3, text: 'd' }, right: { type: ' ', n: 3, text: 'd' } }]
  end

  def test_identical_rows_give_the_same_key
    a, b = keys(CTX, unified, CTX, unified.map(&:dup))
    assert_equal a, b
  end

  def test_a_changed_text_gives_a_new_key
    changed = unified.tap { it[1][:text] = 'x' }
    a, b = keys(CTX, unified, CTX, changed)
    refute_equal a, b
  end

  def test_a_changed_line_number_gives_a_new_key
    changed = unified.tap { it[1][:n] = 5 }
    a, b = keys(CTX, unified, CTX, changed)
    refute_equal a, b
  end

  def test_a_changed_old_line_number_gives_a_new_key
    changed = unified.tap { it[2][:old] = 7 }
    a, b = keys(CTX, unified, CTX, changed)
    refute_equal a, b
  end

  def test_a_changed_row_type_gives_a_new_key
    changed = unified.tap { it[1][:type] = '+' }
    a, b = keys(CTX, unified, CTX, changed)
    refute_equal a, b
  end

  def test_a_changed_skip_range_gives_a_new_key
    changed = unified.tap { it[4][:skip] = { from: 3, to: 10 } }
    a, b = keys(CTX, unified, CTX, changed)
    refute_equal a, b
  end

  def test_a_changed_hunk_text_gives_a_new_key
    changed = unified.tap { it[0][:hunk] = '@@ -2 +2 @@' }
    a, b = keys(CTX, unified, CTX, changed)
    refute_equal a, b
  end

  def test_a_still_context_gives_a_new_key
    a, b = keys(CTX, unified, CTX.merge(still: true))
    refute_equal a, b
  end

  def test_a_context_without_fold_buttons_gives_a_new_key
    a, b = keys(CTX, unified, CTX.merge(openSkip: nil))
    refute_equal a, b
  end

  def test_a_different_file_or_layout_or_colour_entry_gives_a_new_key
    refute_equal(*keys(CTX, unified, CTX.merge(key: 'cc2-app.rb')))
    refute_equal(*keys(CTX, unified, CTX.merge(split: true)))
    refute_equal(*keys(CTX, unified, CTX, unified, hl_a: 1, hl_b: 2))
    refute_equal(*keys(CTX, unified, CTX, unified, hl_a: nil, hl_b: 0))
  end

  def test_split_rows_differ_by_either_side
    ctx = CTX.merge(split: true)
    left = split.tap { it[0][:left][:text] = 'x' }
    right = split.tap { it[1][:right][:n] = 4 }
    refute_equal(*keys(ctx, split, ctx, left))
    refute_equal(*keys(ctx, split, ctx, right))
    assert_equal(*keys(ctx, split, ctx, split))
  end

  def test_a_different_split_width_gives_a_new_key
    ctx = CTX.merge(split: true, splitCh: 120)
    refute_equal(*keys(ctx, split, ctx.merge(splitCh: 130), split))
    assert_equal(*keys(ctx, split, ctx.dup, split))
  end
end
