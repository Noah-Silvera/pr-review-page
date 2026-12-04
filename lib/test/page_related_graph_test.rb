require 'minitest/autorun'
require 'open3'
require 'json'

class PageRelatedGraphTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))

  def row(other, dir: 'out', kind: 'constant', sure: true, count: 1, in_pr: true)
    { 'dir' => dir, 'kind' => kind, 'other' => other, 'sure' => sure, 'count' => count, 'inPr' => in_pr }
  end

  def layout(rows, width: 600, **opts)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    function = PAGE[/^function relGraphLayout\(.*?^}$/m] or flunk 'function relGraphLayout( not found at the start of a line'
    boxes = PAGE[/^function relBoxes\(.*?^}$/m] or flunk 'function relBoxes( not found at the start of a line'
    script = "#{boxes}\n#{function}\nconst measure = (t, f) => t.length * (f.includes('12px') ? 7 : 6);\n" \
             "console.log(JSON.stringify(relGraphLayout(#{rows.to_json}, 'app/me.rb', Object.assign({ width: #{width}, measure }, #{opts.to_json}))));"
    out, err, status = Open3.capture3('node', '-e', script)
    assert status.success?, err
    JSON.parse(out)
  end

  def node(out, path) = out['nodes'].find { it['path'] == path }

  def test_files_pointing_here_go_above_files_pointed_at_and_a_both_ways_file_goes_below_with_two_arrowheads
    out = layout([row('app/a.rb', dir: 'in'), row('app/b.rb'), row('app/c.rb', dir: 'in'), row('app/c.rb')])

    assert_equal %w[in focus out out], out['nodes'].sort_by { it['y'] }.map { it['band'] }
    assert_equal 'app/me.rb', out['nodes'].find { it['band'] == 'focus' }['path']
    assert_equal 'out', node(out, 'app/c.rb')['band']
    assert_equal({ 'app/a.rb' => false, 'app/b.rb' => false, 'app/c.rb' => true }, out['edges'].to_h { [it['other'], it['both']] })
    assert_operator node(out, 'app/a.rb')['y'], :<, node(out, 'app/me.rb')['y']
  end

  def test_one_edge_per_file_with_one_word_per_kind_and_counts
    out = layout([row('app/a.rb', kind: 'constant', count: 2), row('app/a.rb', kind: 'method'), row('app/a.rb', dir: 'in', kind: 'tests'), row('app/a.rb', kind: 'constant')])

    assert_equal 1, out['edges'].size
    assert_equal 'uses ×3 · calls · tests', node(out, 'app/a.rb')['words']
  end

  def test_a_pair_with_a_verified_row_shows_only_verified_words_and_a_possible_only_pair_is_dashed_and_prefixed
    out = layout([row('app/a.rb', kind: 'constant'), row('app/a.rb', kind: 'method', sure: false), row('app/p.rb', kind: 'method', sure: false, count: 2), row('app/p.rb', kind: 'i18n', sure: false)])

    assert_equal 'uses', node(out, 'app/a.rb')['words']
    assert_equal 'possible · calls ×2 · text', node(out, 'app/p.rb')['words']
    assert_equal({ 'app/a.rb' => false, 'app/p.rb' => true }, out['edges'].to_h { [it['other'], it['maybe']] })
  end

  def test_a_band_wraps_into_lines_that_fit_the_width_and_every_box_stays_inside_it
    rows = (1..6).map { row("app/models/file_#{it}.rb") }
    narrow = layout(rows, width: 260)
    wide = layout(rows, width: 1400)

    assert_operator narrow['nodes'].map { it['y'] }.uniq.size, :>, wide['nodes'].map { it['y'] }.uniq.size
    assert narrow['nodes'].all? { it['x'] >= 10 && it['x'] + it['w'] <= 250.001 }, 'a box is outside the width'
    assert_equal 2, wide['nodes'].map { it['y'] }.uniq.size
  end

  def test_a_long_name_is_cut_with_an_ellipsis_at_the_available_width
    out = layout([row('app/a/very_long_file_name_that_does_not_fit_anywhere.rb')], width: 160)
    box = node(out, 'app/a/very_long_file_name_that_does_not_fit_anywhere.rb')

    assert_operator box['w'], :<=, 140
    assert box['nameText'].end_with?('…')
  end

  def test_at_most_forty_files_are_shown_verified_then_in_the_pr_then_busier_then_by_path
    rows = (1..45).map { row(format('app/f%02d.rb', it), sure: it > 3, in_pr: it.odd?, count: it % 4 + 1) }
    out = layout(rows, width: 900)

    assert_equal 40, out['shown']
    assert_equal 45, out['total']
    assert_equal 40, out['edges'].size
    shown = out['nodes'].reject { it['band'] == 'focus' }.map { it['path'] }
    assert_empty %w[app/f01.rb app/f02.rb app/f03.rb] & shown, 'a possible file was shown while a verified one was dropped'
    best = layout([row('app/z.rb', count: 1), row('app/y.rb', count: 3), row('app/x.rb', count: 3, in_pr: false), row('app/w.rb', count: 9, sure: false)], max: 3)
    assert_equal %w[app/y.rb app/z.rb app/x.rb], best['nodes'].reject { it['band'] == 'focus' }.map { it['path'] }
  end

  def points(d)
    nums = ->(t) { t.scan(/-?\d+(?:\.\d+)?/).map(&:to_f) }
    cur = nil
    pts = []
    d.scan(/([MLC])([^MLC]*)/).each do |cmd, rest|
      v = nums.(rest)
      case cmd
      when 'M' then cur = v; pts << cur
      when 'L'
        20.times { |k| t = (k + 1) / 20.0; pts << [cur[0] + (v[0] - cur[0]) * t, cur[1] + (v[1] - cur[1]) * t] }
        cur = v
      else
        20.times do |k|
          t = (k + 1) / 20.0
          m = 1 - t
          pts << [m**3 * cur[0] + 3 * m * m * t * v[0] + 3 * m * t * t * v[2] + t**3 * v[4], m**3 * cur[1] + 3 * m * m * t * v[1] + 3 * m * t * t * v[3] + t**3 * v[5]]
        end
        cur = v[4, 2]
      end
    end
    pts
  end

  def test_an_edge_from_a_far_line_runs_through_the_gaps_and_never_under_a_box
    %w[in out].each do |dir|
      rows = (1..14).map { row("app/models/file_#{it}.rb", dir: dir) }
      out = layout(rows, width: 330)
      boxes = out['nodes']
      assert_operator boxes.reject { it['band'] == 'focus' }.map { it['y'] }.uniq.size, :>=, 3
      out['edges'].each do |e|
        ends = boxes.select { it['path'] == e['other'] || it['band'] == 'focus' }
        pts = points(e['d'])
        (boxes - ends).each do |b|
          hit = pts.find { |x, y| x > b['x'] && x < b['x'] + b['w'] && y > b['y'] && y < b['y'] + b['h'] }
          assert_nil hit, "#{dir} edge to #{e['other']} runs under #{b['path']} at #{hit.inspect}"
        end
      end
    end
  end

  def test_an_edge_from_the_line_nearest_the_focus_is_a_single_curve
    rows = (1..14).map { row("app/models/file_#{it}.rb") }
    out = layout(rows, width: 330)
    near = out['nodes'].select { it['band'] == 'out' }.min_by { it['y'] }
    far = out['nodes'].select { it['band'] == 'out' }.max_by { it['y'] }
    edge = ->(n) { out['edges'].find { it['other'] == n['path'] }['d'] }

    assert_equal 1, edge.(near).scan('C').size
    assert_operator edge.(far).scan('C').size, :>=, 3
  end

  def test_a_band_with_several_lines_gets_wider_gaps_between_boxes
    one = layout([row('app/a.rb'), row('app/b.rb')], width: 600)
    many = layout((1..14).map { row("app/models/file_#{it}.rb") }, width: 330)
    gap = ->(out) { a, b = out['nodes'].select { it['band'] == 'out' }.sort_by { [it['y'], it['x']] }.first(2); b['x'] - a['x'] - a['w'] }

    assert_equal 10, gap.(one)
    assert_equal 18, gap.(many)
  end

  def test_a_long_folder_is_cut_to_the_first_and_last_segment_and_the_box_gets_narrower
    long = 'app/components/containers/profiles/order/order_component/card.rb'
    out = layout([row(long), row('app/components/containers/profiles/order/order_component/other_card.rb')], width: 900)
    box = node(out, long)
    uncut = 'app/components/containers/profiles/order/order_component/'.length * 6 + 22

    assert_equal 'app/…/order_component/', box['dirText']
    assert_operator box['w'], :<, uncut
    assert_equal long, box['path']
  end

  def test_a_short_folder_is_untouched
    out = layout([row('app/models/user.rb')], width: 900)

    assert_equal 'app/models/', node(out, 'app/models/user.rb')['dirText']
  end

  def test_an_overlong_last_segment_drops_the_first_segment_then_falls_back_to_the_end_cut
    first = layout([row('app/components/containers/profiles_and_orders_component_here/x.rb')], width: 900)
    last = layout([row('app/components/a_very_long_folder_name_that_goes_on_and_on/x.rb')], width: 900)
    third = layout([row('app/b/c/an_extremely_long_last_folder_segment_name_that_never_fits_here/x.rb')], width: 200)

    assert_equal '…/profiles_and_orders_component_here/', node(first, 'app/components/containers/profiles_and_orders_component_here/x.rb')['dirText']
    assert_equal '…/a_very_long_folder_name_that_goes_on_and_on/', node(last, 'app/components/a_very_long_folder_name_that_goes_on_and_on/x.rb')['dirText']
    assert node(third, 'app/b/c/an_extremely_long_last_folder_segment_name_that_never_fits_here/x.rb')['dirText'].end_with?('…')
  end
end
