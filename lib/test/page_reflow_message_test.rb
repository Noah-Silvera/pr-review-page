require 'minitest/autorun'
require 'open3'
require 'json'

class PageReflowMessageTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))

  def reflow(text)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    function = PAGE[/^function reflowMessage\(.*?^}$/m] or flunk 'function reflowMessage( not found at the start of a line'
    out, err, status = Open3.capture3('node', '-e', "#{function}\nprocess.stdout.write(reflowMessage(#{text.to_json}));")
    assert status.success?, err
    out
  end

  def test_the_lines_of_a_paragraph_are_joined_with_a_space_and_blank_lines_stay
    assert_equal "one two three four\n\nfive six", reflow("one two\nthree\nfour\n\nfive\nsix")
  end

  def test_list_items_start_a_new_line_and_their_wrapped_lines_join_them
    assert_equal "Intro text here\n- first item wrapped\n* second\n+ third\n1. one\n2) two", reflow("Intro text\nhere\n- first item\nwrapped\n* second\n+ third\n1. one\n2) two")
  end

  def test_indented_lines_stay_on_their_own_lines
    assert_equal "Run this\n  code line\n\tother\nafter it", reflow("Run\nthis\n  code line\n\tother\nafter\nit")
  end

  def test_fenced_code_is_untouched
    text = "Before\ntext\n```\na\n  b\n\nc\n```\nAfter\ntext"

    assert_equal "Before text\n```\na\n  b\n\nc\n```\nAfter text", reflow(text)
  end

  def test_trailers_each_keep_their_own_line
    text = "Body one\nbody two\n\nCo-authored-by: A <a@x>\nSigned-off-by: B <b@x>\nChange-Id: I123"

    assert_equal "Body one body two\n\nCo-authored-by: A <a@x>\nSigned-off-by: B <b@x>\nChange-Id: I123", reflow(text)
  end

  def test_a_token_line_before_the_last_paragraph_is_prose
    assert_equal "Note: this continues here\n\nlast para", reflow("Note: this\ncontinues\nhere\n\nlast\npara")
  end
end
