require 'minitest/autorun'
require 'open3'
require 'json'

class PageHighlightTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))
  OLD = %w[a b c d e f g h i j].join("\n")
  PATCH = "@@ -1,3 +1,3 @@\n a\n-b\n+B\n c\n@@ -7,3 +7,4 @@\n g\n-h\n+H\n+H2\n i".freeze
  NEW = %w[a B c d e f g H H2 i j].join("\n")

  def run_js(call)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    source = [PAGE[/^const LANG_BY_EXT = .*$/], *%w[langOf oldText colourCell].map { |name| PAGE[/^function #{name}\(.*?^}$/m] or flunk "function #{name}( not found at the start of a line" }].join("\n")
    out, err, status = Open3.capture3('node', '-e', "#{source}\nconsole.log(JSON.stringify(#{call}));")
    assert status.success?, err
    JSON.parse(out)
  end

  def old_text(patch, text) = run_js("oldText(#{patch.to_json}, #{text.to_json})")

  def test_a_ruby_file_is_ruby
    assert_equal 'ruby', run_js('langOf("app/models/user.rb")')
  end

  def test_an_html_erb_view_is_erb
    assert_equal 'erb', run_js('langOf("app/views/home/index.html.erb")')
  end

  def test_the_gemfile_is_ruby
    assert_equal 'ruby', run_js('langOf("Gemfile")')
  end

  def test_an_upper_case_extension_still_counts
    assert_equal 'javascript', run_js('langOf("lib/App.JS")')
  end

  def test_an_unknown_extension_has_no_language
    assert_nil run_js('langOf("script.py")')
  end

  def test_undoing_a_two_hunk_patch_gives_the_old_file
    assert_equal OLD, old_text(PATCH, NEW)
  end

  def test_a_patch_that_does_not_fit_the_text_gives_nothing
    assert_nil old_text(PATCH, NEW.sub('H2', 'other'))
  end

  def test_a_hunk_past_the_end_of_the_text_gives_nothing
    assert_nil old_text(PATCH, "a\nB\nc")
  end

  def test_a_removed_file_gives_its_removed_lines
    assert_equal "x\ny", old_text("@@ -1,2 +0,0 @@\n-x\n-y", nil)
  end

  def test_without_the_text_a_file_that_still_has_lines_gives_nothing
    assert_nil old_text(PATCH, nil)
  end

  def test_a_no_newline_marker_is_ignored
    assert_equal "a\nb", old_text("@@ -1,2 +1,2 @@\n a\n-b\n\\ No newline at end of file\n+B\n\\ No newline at end of file", "a\nB")
  end

  def test_a_new_file_was_empty_before
    assert_equal '', old_text("@@ -0,0 +1,3 @@\n+one\n+two\n+three", "one\ntwo\nthree\n")
  end

  def test_runs_that_spell_the_text_are_kept
    runs = [['def ', '#d73a49', '#ff7b72'], ['x', nil, nil]]
    assert_equal runs, run_js("colourCell(#{runs.to_json}, 'def x')")
  end

  def test_runs_that_differ_from_the_text_are_refused
    assert_nil run_js("colourCell(#{[['def y', nil, nil]].to_json}, 'def x')")
  end
end
