require 'minitest/autorun'
require 'open3'
require 'json'

class PageCommentTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))

  def extract(names)
    names.map do |name|
      PAGE[/^function #{name}\(.*?^}$/m] || PAGE[/^const #{name} = .*$/] or flunk "#{name} not found at the start of a line"
    end.join("\n")
  end

  def node(script)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    out, err, status = Open3.capture3('node', '-e', script)
    assert status.success?, err
    JSON.parse(out)
  end

  def comment_state(finding, key = 'queued')
    node("#{extract(%w[commentState])}\nconsole.log(JSON.stringify(commentState(#{JSON.generate(finding)}, { key: #{key.to_json} })));")
  end

  def test_the_card_state_follows_the_finding
    assert_equal 'draft', comment_state({ 'body' => 'Mine', 'claude_body' => 'Mine' })
    assert_equal 'edited', comment_state({ 'body' => 'Mine, changed', 'claude_body' => 'Mine' })
    assert_equal 'finalized', comment_state({ 'body' => 'Mine', 'finalized' => true, 'decision' => 'approved' })
    assert_equal 'post_now', comment_state({ 'body' => 'Mine', 'finalized' => true, 'decision' => 'post_now' })
    assert_equal 'draft', comment_state({ 'body' => 'Mine', 'claude_body' => 'Mine', 'decision' => 'post_now' })
    assert_equal 'posted', comment_state({ 'body' => 'Mine', 'finalized' => true }, 'posted')
  end

  def test_cancel_restores_the_opening_text_through_the_save_path
    saved = node(<<~JS)
      const S = { findings: { f1: { id: 'f1', body: 'Opening' } } };
      const writes = [];
      const write = (path, data) => { writes.push(data); return Promise.resolve(); };
      #{extract(%w[overlay saveSoon saveDraft settle cancelComment])}
      const debounced = {};
      const drafts = {};
      saveSoon('findings/f1', { body: 'Opening, then typed' }, write);
      cancelComment('findings/f1', 'Opening', true);
      const body = settle('findings/f1', { body: writes.at(-1).body }).body;
      console.log(JSON.stringify({ body, writes: writes.length, local: S.findings.f1.body }));
    JS
    assert_equal({ 'body' => 'Opening', 'writes' => 1, 'local' => 'Opening' }, saved)
  end

  def test_cancel_with_nothing_typed_writes_nothing
    writes = node(<<~JS)
      const S = { findings: { f1: { id: 'f1', body: 'Changed by Claude meanwhile' } } };
      #{extract(%w[overlay saveSoon saveDraft cancelComment])}
      const debounced = {};
      const drafts = {};
      const writes = [];
      const write = (path, data) => { writes.push(data); return Promise.resolve(); };
      cancelComment('findings/f1', 'Opening', false);
      saveDraft('findings/f1');
      console.log(JSON.stringify({ writes: writes.length, local: S.findings.f1.body }));
    JS
    assert_equal({ 'writes' => 0, 'local' => 'Changed by Claude meanwhile' }, writes)
  end

  def test_the_card_carries_the_mocks_words
    ['Edit your comment', 'Post on its own instead', 'Your comment · finalized, in your review', "'Next finding'"].each do |text|
      assert PAGE.include?(text), text
    end
  end

  def test_the_old_comment_tabs_are_gone
    refute PAGE.include?('bodyTab'), 'bodyTab'
  end

  def test_the_changes_view_and_the_draft_line_are_gone
    ['lineDiff', 'Changes vs Claude', 'Saving keeps it as a draft'].each { |text| refute PAGE.include?(text), text }
  end
end
