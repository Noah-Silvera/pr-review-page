require 'minitest/autorun'
require 'open3'
require 'json'

class PageRouteTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))
  ROUTES = ['', '#review', '#to-check', '#finding-f1', '#finding-f1/ask', '#commit-2', '#commit-2/file-1', '#commit-2/file-1/full',
            '#commit-2/outside-app%2Fmodels%2Fa.rb:6', '#commit-2/outside-gem%3Arails%2Flib%2Fx.rb', '#changes-1..3',
            '#commit-2~1..3', '#rewritten-abc~2..5', '#rewritten-abc', '#round-2'].freeze

  def run_node(expression)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    sources = [PAGE[/^function routeOf\(.*?^}$/m], PAGE[/^function withParams\(.*?^}$/m],
               PAGE[/^const isFullHash = .*;$/], PAGE[/^const commitRouteOf = .*;$/],
               PAGE[/^function splitOutside\(.*?^}$/m], PAGE[/^function splitFull\(.*?^}$/m], PAGE[/^function outsideFullHref\(.*?^}$/m]]
    flunk 'a route function was not found at the start of a line' if sources.any?(&:nil?)
    out, err, status = Open3.capture3('node', '-e', "#{sources.join("\n")}\nconsole.log(JSON.stringify(#{expression}));")
    assert status.success?, err
    JSON.parse(out)
  end

  def test_route_of_keeps_every_route_the_page_has_today_and_has_no_params
    ROUTES.each do |hash|
      assert_equal({ 'path' => hash.delete_prefix('#'), 'params' => {} }, run_node("routeOf(#{hash.to_json})"), hash)
    end
  end

  def test_route_of_accepts_a_hash_without_the_leading_hash_sign
    assert_equal({ 'path' => 'commit-2/file-1', 'params' => { 'side' => 'related' } }, run_node('routeOf("commit-2/file-1?side=related")'))
  end

  def test_route_of_splits_at_the_first_question_mark_and_reads_params
    assert_equal({ 'path' => 'commit-2~1..3', 'params' => { 'side' => 'related', 'view' => 'graph' } }, run_node('routeOf("#commit-2~1..3?side=related&view=graph")'))
    assert_equal({ 'path' => 'commit-2', 'params' => {} }, run_node('routeOf("#commit-2?")'))
    assert_equal({ 'path' => 'commit-2', 'params' => { 'rel' => 'a?b' } }, run_node('routeOf("#commit-2?rel=a%3Fb")'))
  end

  def test_with_params_round_trips_awkward_values
    values = ['a/b', 'a:b', 'a,b', 'a?b', 'a&b', 'a#b', 'a~b', 'a=b', '50%', 'a b', 'app/models/a.rb:6,7?x=1&y=2#z~3 %']
    values.each do |v|
      out = run_node("routeOf(withParams('commit-2/file-1/full', { rel: #{v.to_json}, side: 'related' }))")
      assert_equal({ 'path' => 'commit-2/file-1/full', 'params' => { 'side' => 'related', 'rel' => v } }, out, v)
    end
    out = run_node("routeOf(withParams('commit-2/file-1/full', { rel: 'a b', drawer: 'open', side: 'related' }))")
    assert_equal({ 'path' => 'commit-2/file-1/full', 'params' => { 'side' => 'related', 'drawer' => 'open', 'rel' => 'a b' } }, out)
  end

  def test_with_params_orders_keys_drops_empty_values_and_adds_no_question_mark_for_none
    assert_equal '#commit-2?side=a&drawer=open&tab=b&view=c&scope=d&rel=e&alpha=2&zeta=1',
                 run_node("withParams('commit-2', { alpha: '2', rel: 'e', zeta: '1', scope: 'd', view: 'c', tab: 'b', drawer: 'open', side: 'a' })")
    assert_equal '#commit-2?side=related&view=graph', run_node("withParams('commit-2', { view: 'graph', drawer: null, side: 'related' })")
    assert_equal '#commit-2?view=graph', run_node("withParams('commit-2', { side: null, tab: undefined, view: 'graph', scope: '' })")
    assert_equal '#commit-2', run_node("withParams('commit-2', { side: '', tab: null })")
    assert_equal '#commit-2', run_node("withParams('commit-2', {})")
    assert_equal '#commit-2', run_node("withParams('commit-2')")
  end

  def test_with_params_orders_the_finding_page_keys_after_the_files_view_keys
    keys = %w[side drawer tab view scope rel push panel code ask compose preview sel diff layout open shut main q]
    params = keys.reverse.to_h { [it, 'x'] }
    assert_equal "#finding-f1?#{keys.map { "#{it}=x" }.join('&')}", run_node("withParams('finding-f1', #{params.to_json})")
  end

  def test_with_params_leaves_slash_colon_and_comma_unescaped_and_still_escapes_the_rest
    assert_equal '#finding-f1?panel=code&code=abc/app/a.rb:3-5&preview=a1,a2',
                 run_node("withParams('finding-f1', { code: 'abc/app/a.rb:3-5', preview: 'a1,a2', panel: 'code' })")
    assert_equal '#commit-2?rel=a%3Fb%26c%23d%25+%7E',
                 run_node("withParams('commit-2', { rel: 'a?b&c#d% ~' })")
  end

  def test_route_of_reads_both_the_escaped_and_the_unescaped_form_of_slash_colon_and_comma
    expected = { 'path' => 'finding-f1', 'params' => { 'code' => 'abc/app/a.rb:3-5', 'preview' => 'a1,a2' } }
    assert_equal expected, run_node('routeOf("#finding-f1?code=abc/app/a.rb:3-5&preview=a1,a2")')
    assert_equal expected, run_node('routeOf("#finding-f1?code=abc%2Fapp%2Fa.rb%3A3-5&preview=a1%2Ca2")')
    assert_equal({ 'path' => 'commit-2/file-1/full', 'params' => { 'rel' => 'app/models/a.rb' } }, run_node('routeOf("#commit-2/file-1/full?rel=app%2Fmodels%2Fa.rb")'))
  end

  def test_is_full_hash_and_commit_route_of_behave_as_before_without_params
    assert_equal true, run_node('isFullHash("#commit-2/file-1/full")')
    assert_equal false, run_node('isFullHash("#commit-2/file-1")')
    assert_equal false, run_node('isFullHash("#finding-f1")')
    assert_equal '#commit-2', run_node('commitRouteOf("#commit-2/file-1/full")')
    assert_equal '#commit-2/file-1', run_node('commitRouteOf("#commit-2/file-1")')
    assert_equal '#review', run_node('commitRouteOf("#review")')
  end

  def test_is_full_hash_and_commit_route_of_accept_the_same_route_with_params
    assert_equal true, run_node('isFullHash("#commit-2/file-1/full?side=related")')
    assert_equal false, run_node('isFullHash("#commit-2/file-1?side=related")')
    assert_equal '#commit-2', run_node('commitRouteOf("#commit-2/file-1/full?side=related")')
    assert_equal '#commit-2/file-1', run_node('commitRouteOf("#commit-2/file-1?side=related&view=graph")')
  end

  def test_an_outside_file_route_with_full_parses_to_its_path_and_line_with_and_without_params
    now = ->(hash) { run_node("(() => { const f = splitFull(routeOf(#{hash.to_json}).path); return { full: f.full, ...splitOutside(f.route) }; })()") }
    assert_equal({ 'full' => true, 'route' => 'commit-2', 'path' => 'lib/x.rb', 'line' => 12 }, now.call('#commit-2/outside-lib%2Fx.rb:12/full'))
    assert_equal({ 'full' => true, 'route' => 'commit-2', 'path' => 'lib/x.rb', 'line' => 12 }, now.call('#commit-2/outside-lib%2Fx.rb:12/full?side=files'))
    assert_equal({ 'full' => true, 'route' => 'commit-2', 'path' => 'lib/x.rb', 'line' => nil }, now.call('#commit-2/outside-lib%2Fx.rb/full'))
    assert_equal({ 'full' => true, 'route' => 'commit-2', 'path' => 'gem:rails-7.1/lib/y.rb', 'line' => 3 }, now.call('#commit-2/outside-gem%3Arails-7.1%2Flib%2Fy.rb:3/full?side=files'))
    assert_equal({ 'full' => false, 'route' => 'commit-2', 'path' => 'lib/x.rb', 'line' => 12 }, now.call('#commit-2/outside-lib%2Fx.rb:12'))
  end

  def test_outside_full_href_builds_the_route_the_parser_reads
    assert_equal '#commit-2/outside-lib%2Fx.rb:12/full', run_node('outsideFullHref(2, "lib/x.rb", 12)')
    assert_equal '#commit-2/outside-gem%3Arails-7.1%2Flib%2Fy.rb/full', run_node('outsideFullHref(2, "gem:rails-7.1/lib/y.rb", null)')
  end

  def test_is_full_hash_and_commit_route_of_accept_an_outside_file_route
    assert_equal true, run_node('isFullHash("#commit-2/outside-lib%2Fx.rb:12/full")')
    assert_equal true, run_node('isFullHash("#commit-2/outside-gem%3Aa%2Fb.rb/full?side=files")')
    assert_equal false, run_node('isFullHash("#commit-2/outside-lib%2Fx.rb:12")')
    assert_equal '#commit-2', run_node('commitRouteOf("#commit-2/outside-lib%2Fx.rb:12/full?side=files")')
    assert_equal '#commit-2/outside-lib%2Fx.rb:12', run_node('commitRouteOf("#commit-2/outside-lib%2Fx.rb:12")')
  end
end
