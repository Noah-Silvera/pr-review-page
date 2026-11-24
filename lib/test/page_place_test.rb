require 'tmpdir'
require 'minitest/autorun'
require 'open3'
require 'json'

class PagePlaceTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))
  CURRENT = %w[aaa bbb].freeze

  def extract
    PAGE[/^function where\(.*?^}$/m] or flunk 'function where( not found at the start of a line'
  end

  def where(item, collection, places)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    script = "#{extract}\nconsole.log(JSON.stringify(where(#{JSON.generate(item)}, #{collection.to_json}, #{JSON.generate(places)}, #{JSON.generate(CURRENT)})));"
    out, err, status = Open3.capture3('node', '-e', script)
    assert status.success?, err
    JSON.parse(out)
  end

  def place(id, extra)
    { id => { 'item' => id.sub('_', '/'), 'from' => 'old', 'commit' => nil, 'line' => nil, 'outdated' => false, 'how' => 'paired' }.merge(extra) }
  end

  def test_an_item_on_a_current_commit_keeps_its_own_commit_and_line
    got = where({ 'id' => 'f1', 'commit' => 'bbb', 'line' => 7 }, 'findings', place('findings_f1', 'commit' => 'aaa', 'line' => 2))
    assert_equal({ 'commit' => 'bbb', 'line' => 7, 'outdated' => false, 'how' => 'own', 'from' => 'bbb' }, got)
  end

  def test_a_moved_item_takes_the_place_docs_commit_and_line
    got = where({ 'id' => 'f1', 'commit' => 'old', 'line' => 7 }, 'findings', place('findings_f1', 'commit' => 'aaa', 'line' => 12, 'how' => 'blame'))
    assert_equal({ 'commit' => 'aaa', 'line' => 12, 'outdated' => false, 'how' => 'blame', 'from' => 'old' }, got)
  end

  def test_an_outdated_item_stays_on_its_paired_commit
    got = where({ 'id' => 'f1', 'commit' => 'old', 'line' => 7 }, 'findings', place('findings_f1', 'commit' => 'bbb', 'outdated' => true))
    assert_equal({ 'commit' => 'bbb', 'line' => nil, 'outdated' => true, 'how' => 'paired', 'from' => 'old' }, got)
  end

  def test_an_item_with_nothing_to_pair_has_no_commit
    got = where({ 'id' => 'f1', 'commit' => 'old', 'line' => 7 }, 'findings', place('findings_f1', 'outdated' => true, 'how' => 'none'))
    assert_nil got['commit']
    assert got['outdated']
    assert_equal 'none', got['how']
  end

  def test_a_removed_commit_without_a_place_doc_is_outdated_with_nothing
    got = where({ 'id' => 'f1', 'commit' => 'old', 'line' => 7 }, 'findings', {})
    assert_equal({ 'commit' => nil, 'line' => nil, 'outdated' => true, 'how' => 'none', 'from' => 'old' }, got)
  end

  def test_a_place_doc_naming_a_commit_that_is_gone_too_counts_as_nothing
    got = where({ 'id' => 'f1', 'commit' => 'old', 'line' => 7 }, 'findings', place('findings_f1', 'commit' => 'gone', 'line' => 3))
    assert_nil got['commit']
    assert got['outdated']
  end

  def test_a_thread_reads_its_anchor_and_its_own_place_doc
    thread = { 'id' => 't9', 'anchor' => { 'kind' => 'line', 'commit' => 'old', 'path' => 'a.rb', 'start' => 4, 'end' => 5 } }
    assert_equal({ 'commit' => 'aaa', 'line' => 9, 'outdated' => false, 'how' => 'paired', 'from' => 'old' },
                 where(thread, 'threads', place('threads_t9', 'commit' => 'aaa', 'line' => 9)))
    current = thread.merge('anchor' => thread['anchor'].merge('commit' => 'aaa'))
    assert_equal({ 'commit' => 'aaa', 'line' => 5, 'outdated' => false, 'how' => 'own', 'from' => 'aaa' }, where(current, 'threads', {}))
  end

  def test_the_page_script_parses
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    script = PAGE[%r{<script>\n(.*)</script>}m, 1] or flunk 'page script not found'
    Dir.mktmpdir do |dir|
      file = File.join(dir, 'page.js')
      File.write(file, script)
      _, err, status = Open3.capture3('node', '--check', file)
      assert status.success?, err
    end
  end
end
