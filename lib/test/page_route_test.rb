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
               PAGE[/^const isFullHash = .*;$/], PAGE[/^const commitRouteOf = .*;$/]]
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
  end

  def test_with_params_orders_keys_drops_empty_values_and_adds_no_question_mark_for_none
    assert_equal '#commit-2?side=a&tab=b&view=c&scope=d&rel=e&alpha=2&zeta=1',
                 run_node("withParams('commit-2', { alpha: '2', rel: 'e', zeta: '1', scope: 'd', view: 'c', tab: 'b', side: 'a' })")
    assert_equal '#commit-2?view=graph', run_node("withParams('commit-2', { side: null, tab: undefined, view: 'graph', scope: '' })")
    assert_equal '#commit-2', run_node("withParams('commit-2', { side: '', tab: null })")
    assert_equal '#commit-2', run_node("withParams('commit-2', {})")
    assert_equal '#commit-2', run_node("withParams('commit-2')")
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
end
