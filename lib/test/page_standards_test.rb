require 'minitest/autorun'

class PageStandardsTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))

  def test_the_page_says_it_is_in_english
    assert_includes PAGE, "document.documentElement.lang = 'en';"
  end

  def test_line_number_buttons_are_24px_tall_and_show_keyboard_focus
    assert_includes PAGE, 'font: 400 13px/24px var(--font-code);'
    assert_includes PAGE, '.ln button:focus-visible {'
  end
end
