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

  def test_a_code_table_without_buttons_can_be_scrolled_by_keyboard
    assert_equal 3, PAGE.scan("h('div', { class: 'code-scroll', tabindex: '0', role: 'region', 'aria-label':").size
    assert_includes PAGE, '.code-scroll:focus-visible {'
  end

  def test_a_rung_that_was_not_needed_keeps_its_text_contrast
    refute PAGE.include?("r.status === 'not_needed' ? ' opacity"), 'not-needed rung dimmed with opacity'
    assert PAGE.include?("r.status === 'not_needed' ? ' border-style: dashed;'"), 'not-needed rung marked with a dashed border'
  end

  def test_a_fold_summary_holds_no_link
    refute PAGE.match?(/h\('summary', \{\}, [^\n]*h\('a'/), 'a fold summary holds a link'
  end

  def hsl(hue, sat, light)
    c = (1 - (2 * light - 1).abs) * sat
    x = c * (1 - ((hue / 60.0) % 2 - 1).abs)
    m = light - c / 2
    [[c, x, 0], [x, c, 0], [0, c, x], [0, x, c], [x, 0, c], [c, 0, x]][(hue / 60) % 6].map { |v| v + m }
  end

  def luminance(rgb)
    r, g, b = rgb.map { |v| v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055)**2.4 }
    0.2126 * r + 0.7152 * g + 0.0722 * b
  end

  def contrast(a, b)
    hi, lo = [luminance(a), luminance(b)].sort.reverse
    (hi + 0.05) / (lo + 0.05)
  end

  def hex(value) = value.scan(/\h\h/).map { |v| v.to_i(16) / 255.0 }

  def test_author_names_pass_aa_contrast_at_every_hue_in_both_themes
    light, dark = PAGE.scan(/--who-l: (\d+)%/).flatten.first(2).map { |v| v.to_i / 100.0 }
    grounds = PAGE.scan(/--bg: (#\h{6}); --surface: (#\h{6}); --surface-2: (#\h{6})/).first(2)
    [[light, grounds[0]], [dark, grounds[1]]].each do |lightness, colours|
      worst = (0...360).flat_map { |hue| colours.map { |c| contrast(hsl(hue, 0.55, lightness), hex(c)) } }.min
      assert_operator worst, :>=, 4.5, "--who-l #{(lightness * 100).round}% on #{colours.join(', ')}"
    end
  end
end
