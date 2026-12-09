require 'minitest/autorun'
require 'open3'
require 'json'

class PageSendPromptTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))
  PR = { 'repo' => 'acme/shop', 'number' => 11_466, 'url' => 'https://github.com/acme/shop/pull/11466' }.freeze
  KEY = 'acme/shop/11466'.freeze

  def extract
    functions = %w[builtBy postPrompt pendingPrompt rebuildPrompt].map do |name|
      PAGE[/^function #{name}\(.*?^}$/m] or flunk "function #{name}( not found at the start of a line"
    end
    consts = %w[EVENT_WORDS].map { |name| PAGE[/^const #{name} = .*$/] or flunk "const #{name} not found" }
    [*consts, *functions].join("\n")
  end

  def node(expression)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    out, err, status = Open3.capture3('node', '-e', "#{extract}\nconsole.log(JSON.stringify(#{expression}));")
    assert status.success?, err
    JSON.parse(out)
  end

  def post(event: 'APPROVE', comments: 2, replies: 1, alone: 0, unproven: [], pr: PR, top: 0, empty: false)
    node("postPrompt(#{JSON.generate(pr)}, #{JSON.generate(event)}, #{JSON.generate('comments' => comments, 'replies' => replies, 'alone' => alone, 'top' => top, 'empty' => empty)}, #{JSON.generate(unproven)})")
  end

  def pending(pr: PR)
    node("pendingPrompt(#{JSON.generate(pr)})")
  end

  def test_post_prompt_opens_with_the_go_sentence_naming_event_and_counts
    first = post.lines.first.chomp
    assert_equal "This is my go: post my review of acme/shop PR #11466 (#{PR['url']}) on GitHub as an approval with 2 comments and 1 reply.", first
  end

  def test_post_prompt_names_each_event_in_words
    assert_includes post(event: 'COMMENT').lines.first, 'as a comment with'
    assert_includes post(event: 'REQUEST_CHANGES').lines.first, 'as a change request with'
  end

  def test_post_prompt_mentions_findings_posted_on_their_own
    assert_includes post(alone: 2).lines.first, 'with 2 comments and 1 reply, plus 2 posted on their own.'
  end

  def test_post_prompt_names_top_level_replies_in_the_go_and_the_comparison
    text = post(top: 2)

    assert_includes text.lines.first, 'with 2 comments and 1 reply, and post 2 top-level replies on the pull request.'
    assert_includes text.lines[4], '0 on their own, 2 top-level replies (post_comment), and the findings'
    refute_includes post.lines.first, 'top-level'
  end

  def test_post_prompt_with_no_review_names_only_what_posts_on_its_own
    text = post(event: 'COMMENT', comments: 0, replies: 0, alone: 1, top: 2, empty: true, unproven: ['f4'])

    assert_equal "This is my go: post 1 finding on its own and 2 top-level replies on acme/shop PR #11466 (#{PR['url']}) on GitHub; there is no review to submit, including these findings without a reproduction: f4.", text.lines.first.chomp
    assert_includes text.lines[4], 'compare its public actions with this prompt: no submit_review, 1 on their own, 2 top-level replies (post_comment), and the findings'
  end

  def test_post_prompt_names_unproven_findings_and_allows_them_in_step_three
    text = post(unproven: %w[f3 f5])
    assert_includes text.lines.first, ', including these findings without a reproduction: f3, f5.'
    assert_includes text, "3. If they match, post without asking me again: review-page sync --key #{KEY} --apply public --confirm <hash> --allow-unproven f3,f5"
  end

  def test_post_prompt_without_unproven_says_none_and_allows_nothing
    text = post
    assert_includes text, 'and the findings without a reproduction (none).'
    refute_includes text, '--allow-unproven'
    refute_includes text.lines.first, 'without a reproduction'
  end

  def test_post_prompt_ends_with_the_match_or_stop_step
    steps = post.lines.map(&:chomp)
    assert_equal "1. review-page sync --key #{KEY} --apply private", steps.find { |l| l.start_with?('1. ') }
    assert_equal '4. If anything differs, post nothing: show me the preview, name the difference and wait for my go.', steps.last
  end

  def test_post_prompt_without_a_url_leaves_out_the_parentheses
    assert_includes post(pr: PR.merge('url' => '')).lines.first, 'PR #11466 on GitHub as'
  end

  def test_the_prompts_name_the_plugin_and_repository_the_page_was_built_with
    built = PR.merge('plugin' => { 'name' => 'pr-review-page', 'repository' => 'https://github.com/someone/pr-review-page' })

    assert_includes pending(pr: built), 'the pr-review-page Claude Code plugin (someone/pr-review-page). Load'
    assert_includes post(pr: built), 'the pr-review-page Claude Code plugin (someone/pr-review-page). Load'
  end

  def test_a_page_built_before_the_plugin_was_recorded_keeps_the_old_wording
    assert_includes pending, 'the framework-review-page Claude Code plugin (Noah-Silvera/pr-review-page). Load'
  end

  def test_pending_prompt_runs_only_the_private_apply
    text = pending
    assert_includes text, "1. review-page sync --key #{KEY} --apply private"
    assert_includes text, '2. Tell me what changed. Do not run --apply public.'
    assert_equal 1, text.scan('--apply private').size
    refute_includes text, '--confirm'
  end

  def test_pending_prompt_posts_nothing
    assert_equal "Sync my review of acme/shop PR #11466 (#{PR['url']}) into my pending review on GitHub; post nothing.", pending.lines.first.chomp
  end

  def rebuild(review)
    node("rebuildPrompt(#{JSON.generate(PR)}, 'ed88eaab9f', #{review})")
  end

  def test_rebuild_prompt_is_the_go_to_replace_the_page_and_reviews_nothing
    text = rebuild(false)
    assert_equal "This is my go: rebuild my review page for acme/shop PR #11466 (#{PR['url']}) so it shows the new head ed88eaab9f. Review nothing new.", text.lines.first.chomp
    assert_includes text, '"Replacing a page after the author pushes" paragraph'
    assert_includes text, "review-page status #{KEY}"
    refute_includes text, 'round status'
  end

  def test_rebuild_and_review_prompt_runs_a_round_even_when_not_due
    text = rebuild(true)
    assert_equal "Run a round on my review of acme/shop PR #11466 (#{PR['url']}): review what was pushed since the page was built (head is now ed88eaab9f) and rebuild the page.", text.lines.first.chomp
    assert_includes text, '"Run a round" section'
    assert_includes text, "1. review-page round status #{KEY} --json. I am asking for this round, so run it even when status says it is not due"
  end

  def test_both_rebuild_prompts_post_nothing
    assert_includes rebuild(false), 'start no round and post nothing on GitHub'
    assert_includes rebuild(true), '3. Post nothing on GitHub.'
  end
end
