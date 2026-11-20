require_relative 'code_links_definitions_fixture'
require_relative '../code_links'

class CodeLinksDefinitionsTest < Minitest::Test
  def repo = CodeLinksDefinitionsFixture.repo

  def links = GenerateReviewArtifact::CodeLinks.new(git_dir: repo.git_dir, repo: 'acme/shop', head: repo.head, base: repo.base, main: repo.main)

  def rewrite(text, file: nil) = links.rewrite(text, at: repo.head, file:)

  def blob(path, anchor = '', sha: repo.main) = "https://github.com/acme/shop/blob/#{sha}/#{path}#{anchor}"

  def urls(text, file: nil) = rewrite(text, file:)['links'].map { it['url'] }

  def unlinked(text, file: nil) = rewrite(text, file:)['unlinked']

  def test_an_instance_method_links_to_its_def_line
    result = rewrite('Then `Widget#render` runs.')

    assert_equal "Then [`Widget#render`](#{blob('app/models/widget.rb', '#L11')}) runs.", result['text']
    assert_empty result['unlinked']
  end

  def test_a_bare_instance_method_links_and_leaves_the_punctuation
    assert_equal "[Widget#render](#{blob('app/models/widget.rb', '#L11')}),", rewrite('Widget#render,')['text']
  end

  def test_a_class_method_links_to_its_def_self_line
    assert_equal [blob('app/models/widget.rb', '#L8')], urls('`Widget.build` and Widget.build')[0, 1]
  end

  def test_a_class_method_in_a_singleton_class_block_links
    assert_equal [blob('app/models/widget.rb', '#L27')], urls('`Widget.lookup`')
  end

  def test_a_singleton_method_is_not_an_instance_method
    assert_equal [{ 'ref' => '`Widget#lookup`', 'reason' => 'not found' }, { 'ref' => '`Widget#build`', 'reason' => 'not found' }], unlinked('`Widget#lookup` and `Widget#build`')
  end

  def test_an_instance_method_is_not_a_class_method
    assert_equal [{ 'ref' => '`Widget.render`', 'reason' => 'not found' }], unlinked('`Widget.render`')
  end

  def test_a_predicate_links
    assert_equal [blob('app/models/widget.rb', '#L14')], urls('`Widget#ready?`')
  end

  def test_a_bare_predicate_links_with_its_question_mark
    assert_equal "Is it [Widget#ready?](#{blob('app/models/widget.rb', '#L14')})", rewrite('Is it Widget#ready?')['text']
  end

  def test_a_bare_method_without_its_predicate_mark_trims_the_sentence_punctuation
    result = rewrite('Does Widget#render? Not sure.')

    assert_equal "Does [Widget#render](#{blob('app/models/widget.rb', '#L11')})? Not sure.", result['text']
  end

  def test_a_setter_links_when_backticked
    assert_equal [blob('app/models/widget.rb', '#L17')], urls('`Widget#name=`')
  end

  def test_a_namespaced_class_method_links
    assert_equal [blob('app/services/billing/invoice_service.rb', '#L5')], urls('`Billing::InvoiceService#charge` and Billing::InvoiceService#charge')[0, 1]
  end

  def test_a_bare_method_with_a_namespace_links_in_prose
    result = rewrite('Calls Billing::InvoiceService#charge now.')

    assert_equal "Calls [Billing::InvoiceService#charge](#{blob('app/services/billing/invoice_service.rb', '#L5')}) now.", result['text']
  end

  def test_two_defs_of_the_same_name_are_ambiguous
    assert_equal [{ 'ref' => '`Widget#duplicated`', 'reason' => 'ambiguous: 2 candidates' }], unlinked('`Widget#duplicated`')
  end

  def test_a_method_on_an_unknown_class_is_not_found
    result = rewrite('Spree::Order.find and `Nothing#here`')

    assert_empty result['links']
    assert_equal [{ 'ref' => 'Spree::Order', 'reason' => 'not found' }, { 'ref' => '`Nothing#here`', 'reason' => 'not found' }], result['unlinked']
  end

  def test_a_missing_method_on_a_known_class_is_not_found
    assert_equal [{ 'ref' => 'Widget.nothing', 'reason' => 'not found' }], unlinked('Widget.nothing')
  end

  def test_unknown_single_word_prose_methods_are_silent
    result = rewrite('Rails.logger, Time.now and Dockerfile.dev and GitHub.com')

    assert_empty result['links']
    assert_empty result['unlinked']
  end

  def test_a_file_name_is_not_a_method
    text = 'See Gemfile.lock and README.md and Widget.rb'
    result = rewrite(text)

    assert_empty result['links']
    assert_equal text, result['text']
  end

  def test_a_bare_method_names_its_class_in_the_sentence
    result = rewrite('`Widget` is slow because `#render` loops.')

    assert_equal "[`Widget`](#{blob('app/models/widget.rb', '#L1')}) is slow because [`#render`](#{blob('app/models/widget.rb', '#L11')}) loops.", result['text']
  end

  def test_a_bare_method_takes_a_namespaced_class_from_prose
    assert_equal [blob('app/services/billing/invoice_service.rb', '#L5')], urls('In Billing::InvoiceService the `#charge` call fails.')[1, 1]
  end

  def test_a_bare_method_with_two_classes_in_the_sentence_is_ambiguous
    assert_equal [{ 'ref' => '`#render`', 'reason' => 'ambiguous: 2 candidates' }], unlinked('`Widget` and `Gadget` both define `#render`.')
  end

  def test_a_bare_method_without_a_class_in_the_sentence_is_not_found
    assert_equal [{ 'ref' => '`#render`', 'reason' => 'not found' }], unlinked('`#render` is slow.')
  end

  def test_a_bare_method_ignores_a_class_in_another_sentence
    assert_equal [{ 'ref' => '`#render`', 'reason' => 'not found' }], unlinked('`Widget` is slow. `#render` is the cause.')
  end

  def test_a_namespaced_constant_links_to_its_assignment
    assert_equal [blob('app/services/billing/invoice_service.rb', '#L3')], urls('`Billing::InvoiceService::DEFAULT_CURRENCY`')
    assert_equal [blob('app/models/widget.rb', '#L2')], urls('Widget::MAX_RETRIES')
  end

  def test_a_constant_with_two_assignments_in_its_class_is_ambiguous
    assert_equal [{ 'ref' => 'Widget::SAME', 'reason' => 'ambiguous: 2 candidates' }], unlinked('Widget::SAME')
  end

  def test_a_comparison_is_not_an_assignment
    assert_equal [{ 'ref' => 'Widget::NOT_ASSIGNED', 'reason' => 'not found' }], unlinked('Widget::NOT_ASSIGNED')
  end

  def test_a_constant_the_namespace_lacks_is_not_found
    assert_equal [{ 'ref' => 'Widget::MISSING', 'reason' => 'not found' }, { 'ref' => 'Nothing::MISSING', 'reason' => 'not found' }], unlinked('Widget::MISSING and Nothing::MISSING')
  end

  def test_a_method_call_on_a_constant_links_the_constant
    result = rewrite('Then Widget::MAX_RETRIES.times runs.')

    assert_equal "Then [Widget::MAX_RETRIES](#{blob('app/models/widget.rb', '#L2')}).times runs.", result['text']
  end

  def test_a_bare_constant_links_to_its_one_assignment
    assert_equal [blob('app/models/widget.rb', '#L3')], urls('`TIMEOUT_SECONDS`')
    assert_equal [blob('app/services/billing/invoice_service.rb', '#L3')], urls('`DEFAULT_CURRENCY`')
  end

  def test_a_bare_constant_assigned_twice_is_ambiguous
    assert_equal [{ 'ref' => '`MAX_RETRIES`', 'reason' => 'ambiguous: 2 candidates' }], unlinked('`MAX_RETRIES`')
  end

  def test_a_bare_constant_nobody_assigns_is_not_found
    assert_equal [{ 'ref' => '`NO_SUCH_CONSTANT`', 'reason' => 'not found' }], unlinked('`NO_SUCH_CONSTANT`')
  end

  def test_a_snake_case_name_in_a_changed_file_links_to_its_def
    assert_equal [blob('app/services/changed_service.rb', '#L2', sha: repo.head)], urls('`sync_inventory` is new.')
  end

  def test_a_snake_case_name_in_the_findings_own_file_links
    assert_equal [blob('app/models/gadget.rb', '#L5')], urls('`gadget_only_method` is dead.', file: 'app/models/gadget.rb')
  end

  def test_a_snake_case_name_in_neither_is_silent
    result = rewrite('`gadget_only_method` and `stray_method`', file: 'app/models/widget.rb')

    assert_empty result['links']
    assert_empty result['unlinked']
  end

  def test_a_snake_case_name_defined_twice_is_ambiguous
    assert_equal [{ 'ref' => '`dup_helper`', 'reason' => 'ambiguous: 2 candidates' }], unlinked('`dup_helper`')
  end

  def test_a_javascript_function_and_plain_words_are_silent
    result = rewrite('`fetch_all_items` and `video` and `none` and `ab_`', file: 'app/javascript/player.js')

    assert_equal '`fetch_all_items` and `video` and `none` and `ab_`', result['text']
    assert_empty result['unlinked']
  end

  def test_a_bare_class_name_in_prose_links_to_its_one_definition
    result = rewrite('The OrderSubscriber misses it.')

    assert_equal "The [OrderSubscriber](#{blob('app/subscribers/order_subscriber.rb', '#L1')}) misses it.", result['text']
  end

  def test_a_nested_definition_counts_by_its_last_segment
    assert_equal [blob('app/services/billing/invoice_service.rb', '#L2')], urls('InvoiceService is called.')
  end

  def test_a_class_name_without_a_ruby_definition_is_silent
    result = rewrite('JavaScript, GitHub and MediaRecorder throw AbortError.')

    assert_empty result['links']
    assert_empty result['unlinked']
  end

  def test_a_class_name_defined_twice_is_silent
    result = rewrite('TwinJob is defined twice.')

    assert_equal 'TwinJob is defined twice.', result['text']
    assert_empty result['unlinked']
  end

  def test_prose_camel_case_inside_paths_and_links_is_left_alone
    text = 'See app/models/OrderSubscriber.rb and [OrderSubscriber](https://x.test/OrderSubscriber) and foo/OrderSubscriber and #OrderSubscriber'

    assert_empty rewrite(text)['links'].reject { it['ref'].include?('/') }
  end

  def test_the_main_sha_is_used_when_main_has_the_same_blob
    assert_equal [blob('app/models/widget.rb', '#L11', sha: repo.main)], urls('`Widget#render`')
    assert_equal [blob('app/services/changed_service.rb', '#L2', sha: repo.head)], urls('`sync_inventory`')
  end

  def test_rewrite_is_idempotent
    text = "`Widget#render` Widget.build `#render` of `Widget`, Widget::MAX_RETRIES `TIMEOUT_SECONDS` `sync_inventory`\nOrderSubscriber Billing::InvoiceService#charge Widget.nothing\n"
    first = rewrite(text, file: 'app/models/widget.rb')
    second = rewrite(first['text'], file: 'app/models/widget.rb')

    assert_equal 9, first['links'].size
    assert_equal first['text'], second['text']
    assert_empty second['links']
  end

  def test_plain_constants_are_unchanged
    result = rewrite('`Widget` and Billing::InvoiceService and `Billing::InvoiceService` and Nothing::Here')

    assert_equal [blob('app/models/widget.rb', '#L1'), blob('app/services/billing/invoice_service.rb', '#L2'), blob('app/services/billing/invoice_service.rb', '#L2')], result['links'].map { it['url'] }
    assert_equal [{ 'ref' => 'Nothing::Here', 'reason' => 'not found' }], result['unlinked']
  end
end
