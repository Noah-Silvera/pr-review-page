require 'minitest/autorun'
require_relative '../relations'

class RelationsTest < Minitest::Test
  Relations = GenerateReviewArtifact::Relations

  CONTROLLER = <<~RUBY.freeze
    module Spree
      module Admin
        class ProductFAQsController < ResourceController
          def model_class
            ProductFAQ
          end

          def show
            parent.product_faq
          end
        end
      end
    end
  RUBY

  FILES = {
    'app/controllers/spree/admin/product_faqs_controller.rb' => CONTROLLER,
    'app/extensions/models/spree/product_extension.rb' => "module Spree\n  module ProductExtension\n    has_one :product_faq, dependent: :destroy\n  end\nend\n",
    'app/models/product_faq.rb' => "class ProductFAQ < ApplicationRecord\n  has_many :faqs, as: :faqable, class_name: 'FAQ'\nend\n",
    'app/models/faq.rb' => "class FAQ < ApplicationRecord\nend\n",
    'app/views/spree/admin/product_faqs/edit.html.erb' => "<%= render 'form' %>\n<%= t('.title') %>\n",
    'app/views/spree/admin/product_faqs/_form.html.erb' => "<div data-controller=\"admin--faq-sort other\"></div>\n",
    'app/javascript/controllers/admin/faq_sort_controller.js' => "import Base from './base'\nimport './helpers'\n",
    'app/javascript/controllers/admin/base.js' => "export default {}\n",
    'app/javascript/controllers/admin/helpers/index.ts' => "export {}\n",
    'config/locales/admin.yml' => "en:\n  spree:\n    admin:\n      product_faqs:\n        edit:\n          title: FAQ\n",
    'config/routes/admin.rb' => "Rails.application.routes.draw do\n  resource :product_faq, only: [:show]\nend\n",
    'spec/requests/spree/admin/product_faqs_spec.rb' => "RSpec.describe 'x' do\nend\n",
    'spec/models/product_faq_spec.rb' => "RSpec.describe ProductFAQ do\nend\n",
    'spec/factories/product_faq.rb' => "FactoryBot.define do\n  factory :product_faq do\n  end\nend\n",
    'app/components/containers/variants_component.rb' => "class VariantsComponent\nend\n",
    'app/components/containers/variants_component.html.erb' => "<% if product_faq? %>x<% end %>\n",
    'app/models/product_faq_selection.rb' => "class ProductFAQSelection\n  def product_faq?\n    true\n  end\nend\n"
  }.freeze

  def data(files)
    blobs = {}
    entries = files.map do |path, text|
      blobs[path] = text if text
      { 'path' => path, 'status' => text ? 'added' : 'removed', 'patch' => '', 'blob' => text ? path : nil }
    end
    { 'head' => { 'files' => entries }, 'blobs' => blobs }
  end

  def edges(files = FILES) = Relations.edges(data(files))

  def edge(from, to, kind, files = FILES)
    edges(files).find { it['from']['path'] == from && it['to']['path'] == to && it['kind'] == kind }
  end

  CONTROLLER_PATH = 'app/controllers/spree/admin/product_faqs_controller.rb'.freeze
  MODEL = 'app/models/product_faq.rb'.freeze

  def test_constant
    found = edge(CONTROLLER_PATH, MODEL, 'constant')

    assert_equal({ 'path' => CONTROLLER_PATH, 'line' => 5 }, found['from'])
    assert_equal({ 'path' => MODEL, 'line' => 1 }, found['to'])
    assert_equal 'ProductFAQ', found['why']
    assert found['sure']
    assert_equal 1, found['count']
  end

  def test_constant_through_enclosing_modules
    files = { 'a.rb' => "Spree::Admin::Thing.call\n", 'b.rb' => "module Spree\n  module Admin\n    class Thing\n    end\n  end\nend\n" }

    assert_equal 3, edge('a.rb', 'b.rb', 'constant', files)['to']['line']
  end

  def test_association
    found = edge('app/extensions/models/spree/product_extension.rb', MODEL, 'association')

    assert_equal 3, found['from']['line']
    assert_equal 1, found['to']['line']
    assert found['sure']
  end

  def test_association_with_class_name_and_plural
    found = edge(MODEL, 'app/models/faq.rb', 'association')

    assert_equal 2, found['from']['line']
    assert_nil edge(MODEL, 'app/models/faq.rb', 'constant')
  end

  def test_factory
    found = edge('spec/factories/product_faq.rb', MODEL, 'factory')

    assert_equal 2, found['from']['line']
  end

  def test_factory_class_option
    files = { 'spec/factories/x.rb' => "factory :thing, class: 'FAQ' do\n", 'app/models/faq.rb' => "class FAQ\nend\n" }

    assert edge('spec/factories/x.rb', 'app/models/faq.rb', 'factory', files)
  end

  def test_method_is_not_sure
    found = edge('app/components/containers/variants_component.html.erb', 'app/models/product_faq_selection.rb', 'method')

    assert_equal false, found['sure']
    assert_equal 2, found['to']['line']
    assert_equal 1, found['from']['line']
  end

  def test_method_name_rules
    files = {
      'm.rb' => "def go\nend\ndef plain\nend\ndef some_thing\nend\ndef do_it\nend\n",
      'u.rb' => "go\nplain\nsome_thing\ndo_it\n"
    }

    assert_equal %w[some_thing], edges(files).select { it['kind'] == 'method' }.map { it['why'] }
  end

  def test_method_defined_in_two_files_links_nothing
    files = { 'm.rb' => "def some_thing\nend\n", 'n.rb' => "def self.some_thing\nend\n", 'u.rb' => "x.some_thing\n" }

    assert_empty edges(files)
  end

  def test_renders
    found = edge(CONTROLLER_PATH, 'app/views/spree/admin/product_faqs/edit.html.erb', 'renders')

    assert_nil found['from']['line']
    assert_nil found['to']['line']
    assert_equal 'views of product_faqs', found['why']
    assert edge(CONTROLLER_PATH, 'app/views/spree/admin/product_faqs/_form.html.erb', 'renders')
  end

  def test_partial
    found = edge('app/views/spree/admin/product_faqs/edit.html.erb', 'app/views/spree/admin/product_faqs/_form.html.erb', 'partial')

    assert_equal 1, found['from']['line']
  end

  def test_partial_with_directory
    files = { 'app/views/a/x.html.erb' => "<%= render partial: 'b/row', locals: {} %>\n", 'app/views/b/_row.html.erb' => "" }

    assert edge('app/views/a/x.html.erb', 'app/views/b/_row.html.erb', 'partial', files)
  end

  def test_template
    found = edge('app/components/containers/variants_component.rb', 'app/components/containers/variants_component.html.erb', 'template')

    assert_equal 'component template', found['why']
  end

  def test_stimulus
    form = 'app/views/spree/admin/product_faqs/_form.html.erb'

    assert_equal 1, edge(form, 'app/javascript/controllers/admin/faq_sort_controller.js', 'stimulus')['from']['line']
    assert_equal 1, edges.count { it['from']['path'] == form && it['kind'] == 'stimulus' }
  end

  def test_stimulus_dash_maps_to_underscore
    files = { 'a.erb' => "<div data-controller='foo-bar--baz'></div>\n", 'app/javascript/controllers/foo_bar/baz_controller.ts' => '' }

    assert edge('a.erb', 'app/javascript/controllers/foo_bar/baz_controller.ts', 'stimulus', files)
  end

  def test_stimulus_hash_option
    files = { 'a.rb' => "tag.div data: { controller: 'x--y' }\n", 'app/javascript/controllers/x/y_controller.js' => '' }

    assert edge('a.rb', 'app/javascript/controllers/x/y_controller.js', 'stimulus', files)
  end

  def test_route
    found = edge('config/routes/admin.rb', CONTROLLER_PATH, 'route')

    assert_equal 2, found['from']['line']
  end

  def test_route_ambiguity_links_nothing
    files = { 'config/routes.rb' => "resources :things\n", 'app/controllers/things_controller.rb' => '', 'app/controllers/admin/things_controller.rb' => '' }

    assert_empty edges(files)
  end

  def test_i18n
    found = edge('app/views/spree/admin/product_faqs/edit.html.erb', 'config/locales/admin.yml', 'i18n')

    assert_equal 2, found['from']['line']
    assert_equal 6, found['to']['line']
  end

  def test_i18n_absolute_key_and_missing_key
    files = { 'a.rb' => "t('x.y')\nt('x.nope')\n", 'config/locales/en.yml' => "en:\n  x:\n    y: 1\n" }
    found = edges(files).select { it['kind'] == 'i18n' }

    assert_equal 1, found.size
    assert_equal 3, found.first['to']['line']
  end

  def test_tests
    assert_equal MODEL, edge('spec/models/product_faq_spec.rb', MODEL, 'tests')['to']['path']
    assert_equal 'spec for product_faq.rb', edge('spec/models/product_faq_spec.rb', MODEL, 'tests')['why']
    assert edge('spec/requests/spree/admin/product_faqs_spec.rb', CONTROLLER_PATH, 'tests')
  end

  def test_tests_ambiguity_links_nothing
    files = { 'spec/models/a_spec.rb' => '', 'app/models/a.rb' => '', 'lib/a.rb' => '' }

    assert_empty edges(files)
  end

  def test_import
    found = edge('app/javascript/controllers/admin/faq_sort_controller.js', 'app/javascript/controllers/admin/base.js', 'import')

    assert_equal 1, found['from']['line']
    assert edge('app/javascript/controllers/admin/faq_sort_controller.js', 'app/javascript/controllers/admin/helpers/index.ts', 'import')
  end

  def test_a_file_never_relates_to_itself
    files = { 'a.rb' => "class Thing\n  def some_thing = Thing\nend\n  some_thing\n" }

    assert_empty edges(files)
  end

  def test_dedupe_counts_matching_lines_and_keeps_the_first
    files = { 'a.rb' => "x = Thing\ny = Thing\n  z = Thing # " + ('w' * 200) + "\n", 'b.rb' => "class Thing\nend\n" }
    found = edges(files)

    assert_equal 1, found.size
    assert_equal [1, 3, 'x = Thing'], [found[0]['from']['line'], found[0]['count'], found[0]['why']]
  end

  def test_why_is_cut_to_120_characters
    files = { 'a.rb' => "Thing # #{'w' * 200}\n", 'b.rb' => "class Thing\nend\n" }
    why = edges(files).first['why']

    assert_equal 121, why.length
    assert why.end_with?('…')
  end

  def test_a_removed_file_is_ignored
    files = FILES.merge('app/models/faq.rb' => nil)

    assert_nil edge(MODEL, 'app/models/faq.rb', 'association', files)
  end

  def test_edges_are_sorted
    keys = edges.map { [it['from']['path'], it['to']['path'], it['kind']] }

    assert_equal keys.sort, keys
    assert_equal keys.uniq, keys
  end

  def test_data_without_head_files_has_no_edges
    assert_equal [], Relations.edges({ 'pr' => {} })
  end

  def pairs(files, kind = nil) = edges(files).select { kind.nil? || it['kind'] == kind }.map { [it['from']['path'], it['to']['path'], it['kind']] }

  FAQ_FILES = { 'app/models/faq.rb' => "class FAQ\nend\n", 'app/models/product_faq.rb' => "class ProductFAQ\nend\n" }.freeze
  NAMES_FILE = { 'lib/names.rb' => "def translation_key\nend\ndef compatible_products\nend\n" }.freeze

  def test_namespace_defined_in_many_files_is_never_a_target
    files = {
      'a.rb' => "Spree.call\nSpree::Thing.call\n",
      'b.rb' => "module Spree\nend\n",
      'c.rb' => "module Spree\n  class Thing\n  end\nend\n",
      'd.rb' => "module Spree\nend\n"
    }

    assert_equal [%w[a.rb c.rb constant]], pairs(files)
    assert_equal 2, edge('a.rb', 'c.rb', 'constant', files)['to']['line']
  end

  def test_namespace_is_not_reached_through_its_last_segment
    files = { 'a.rb' => "Admin.call\n", 'b.rb' => "module Spree\n  module Admin\n  end\nend\n", 'c.rb' => "module Spree\n  module Admin\n  end\nend\n" }

    assert_empty edges(files)
  end

  def test_definition_line_scans_only_the_superclass
    files = { 'a.rb' => "class ProductFAQsController < ResourceController\nend\n", 'b.rb' => "class ResourceController\nend\n" }

    assert_equal [%w[a.rb b.rb constant]], pairs(files)
    assert_equal 1, edge('a.rb', 'b.rb', 'constant', files)['from']['line']
  end

  def test_definition_line_name_is_not_a_reference
    files = { 'a.rb' => "module Outer\n  class Inner < Base\n  end\nend\n", 'b.rb' => "class Base\nend\nclass Inner\nend\n" }

    assert_equal [%w[a.rb b.rb constant]], pairs(files)
  end

  def test_strings_and_comments_are_not_code
    [
      "it 'requires an FAQ heading' do",
      "RSpec.describe 'Product FAQ editing' do",
      "describe '#translation_key' do",
      "{ 'name' => 'translation_key' }",
      "get '/x', to: 'compatible_products#index'",
      "x = \"FAQ translation_key\"",
      "x = 'it''s FAQ'",
      "x = 1 # FAQ translation_key",
      "# FAQ translation_key",
      "x = 'a \\' FAQ'"
    ].each do |line|
      assert_empty edges(FAQ_FILES.merge(NAMES_FILE).merge('spec/u_spec.rb' => "#{line}\n")), line
    end
  end

  def test_code_around_strings_still_counts
    {
      "RSpec.describe FAQ do" => 'constant',
      "question_id = id if faqable.is_a?(ProductFAQ)" => 'constant',
      "x = \"a \#{FAQ} b\"" => 'constant',
      "x = 'a' + FAQ.to_s" => 'constant',
      "foo(x, 'a').translation_key" => 'method'
    }.each do |line, kind|
      assert_equal 1, pairs(FAQ_FILES.merge(NAMES_FILE).merge('spec/u_spec.rb' => "#{line}\n"), kind).size, line
    end
  end

  def test_erb_scans_only_ruby_inside_tags
    files = FAQ_FILES.merge(NAMES_FILE)

    assert_empty edges(files.merge('a.erb' => "<p>FAQ translation_key</p>\n"))
    assert_empty edges(files.merge('a.erb' => "<p>FAQ</p><%= t('FAQ') %> translation_key\n"))
    assert_empty edges(files.merge('a.erb' => "<%# FAQ %>\n"))
    assert_equal [%w[a.erb app/models/faq.rb constant]], pairs(files.merge('a.erb' => "<% end if can?(:create, FAQ) %>\n"))
    assert_equal [%w[a.erb lib/names.rb method]], pairs(files.merge('a.erb' => "<p>x</p><%= item.translation_key %>\n"))
  end

  def test_other_kinds_read_the_raw_line
    files = {
      'app/views/a/x.html.erb' => "<p>FAQ</p> <div data-controller=\"foo\"></div> <%= render 'row' %>\n",
      'app/views/a/_row.html.erb' => '',
      'app/javascript/controllers/foo_controller.js' => ''
    }

    assert_equal %w[partial stimulus], pairs(files).map(&:last).sort
  end

  def test_factory_line_gives_only_a_factory_edge
    files = FAQ_FILES.merge('spec/factories/x.rb' => "factory :thing, class: 'ProductFAQ' do\n")

    assert_equal [%w[spec/factories/x.rb app/models/product_faq.rb factory]], pairs(files)
  end

  def test_other_method_definitions_make_a_name_ambiguous
    {
      'has_many :some_things' => 'x',
      'has_one :some_things' => 'x',
      'belongs_to :some_things' => 'x',
      'has_and_belongs_to_many :some_things' => 'x',
      'scope :some_things, -> { all }' => 'x',
      'attr_reader :other_thing, :some_things' => 'x',
      'attr_writer :some_things' => 'x',
      'attr_accessor :some_things' => 'x',
      'delegate :other_thing, :some_things, to: :owner' => 'x'
    }.each_key do |definition|
      files = { 'm.rb' => "def some_things\nend\n", 'n.rb' => "#{definition}\n", 'u.rb' => "x.some_things\n" }

      assert_empty pairs(files, 'method'), definition
    end
  end

  def test_a_single_non_def_definition_is_linked
    {
      "scope :some_things, -> { all }" => 'scope',
      "attr_accessor :other_thing, :some_things" => 'attr',
      "delegate :other_thing, :some_things, to: :owner" => 'delegate',
      "belongs_to :some_things" => 'belongs_to'
    }.each do |definition, label|
      files = { 'm.rb' => "class M\n  #{definition}\nend\n", 'u.rb' => "x.some_things\n" }
      found = edge('u.rb', 'm.rb', 'method', files)

      assert_equal 2, found['to']['line'], label
    end
  end

  def test_delegate_target_after_to_is_not_a_definition
    files = { 'm.rb' => "delegate :x, to: :some_things\n", 'u.rb' => "x.some_things\n" }

    assert_empty pairs(files, 'method')
  end

  def test_assignments_block_params_and_keys_are_not_method_calls
    owner = { 'm.rb' => "def product_faq\nend\n" }
    [
      "product_faq = create(:product_faq)",
      "product_faq  =  1",
      "items.each do |product_faq|",
      "items.each { |a, product_faq| a }",
      "foo(product_faq: x)",
      "{ product_faq: 1 }"
    ].each do |line|
      assert_empty pairs(owner.merge('u.rb' => "#{line}\n"), 'method'), line
    end
  end

  def test_calls_are_method_calls
    owner = { 'm.rb' => "def product_faq\nend\n" }
    [
      "parent.product_faq",
      "expect(product.reload.product_faq)",
      "product_faq == 1",
      "x = product_faq",
      "product_faq =~ /a/",
      "a || b\nproduct_faq"
    ].each do |line|
      assert_equal 1, pairs(owner.merge('u.rb' => "#{line}\n"), 'method').size, line
    end
  end

  def test_a_qualified_constant_outside_the_pr_does_not_fall_back_to_its_last_segment
    model = { 'app/models/customer.rb' => "class Customer\nend\n" }
    assert_empty pairs(model.merge('app/pay.rb' => "class Pay\n  def go\n    Stripe::Customer.create\n  end\nend\n"), 'constant')
    assert_equal [%w[app/pay.rb app/models/customer.rb constant]], pairs(model.merge('app/pay.rb' => "class Pay\n  def go\n    Customer.find\n  end\nend\n"), 'constant')
  end

  def test_a_qualified_constant_links_a_definition_whose_full_name_ends_with_it
    nested = { 'app/models/billing/customer.rb' => "module Billing\n  class Customer\n  end\nend\n" }
    assert_equal [%w[app/pay.rb app/models/billing/customer.rb constant]], pairs(nested.merge('app/pay.rb' => "Billing::Customer.create\n"), 'constant')
    assert_equal [%w[app/pay.rb app/models/billing/customer.rb constant]], pairs(nested.merge('app/pay.rb' => "Customer.create\n"), 'constant')
    assert_empty pairs(nested.merge('app/pay.rb' => "Stripe::Customer.create\n"), 'constant')
  end

  def test_irregular_plurals_find_their_class
    { releases: 'Release', purchases: 'Purchase', responses: 'Response', boxes: 'Box', categories: 'Category', addresses: 'Address', faqs: 'FAQ' }.each do |name, klass|
      files = { 'app/owner.rb' => "class Owner\n  has_many :#{name}\nend\n", "app/#{klass.downcase}.rb" => "class #{klass}\nend\n" }
      assert_equal [['app/owner.rb', "app/#{klass.downcase}.rb", 'association']], pairs(files, 'association'), name.to_s
    end
  end

  def test_the_first_singular_candidate_that_matches_one_class_wins
    files = { 'app/owner.rb' => "class Owner\n  has_many :statuses\nend\n", 'app/status.rb' => "class Status\nend\n", 'app/statuse.rb' => "class Statuse\nend\n" }
    assert_equal [%w[app/owner.rb app/status.rb association]], pairs(files, 'association')
  end

  def test_a_string_inside_an_interpolation_is_blanked_and_the_outer_string_resumes
    relation = Relations.new('head' => { 'files' => [] })
    blanked = relation.send(:blank_literals, %q(puts "a #{foo('Order')} b Order" ; Order))
    assert_equal %q(puts "  #{foo('     ')}        " ; Order), blanked
  end

  def test_yaml_block_scalar_lines_are_not_keys
    files = { 'config/locales/en.yml' => "en:\n  a:\n    body: |\n      Note: hi\n    title: x\n    folded: >-\n      Other: x\n    last: y\n",
              'app/views/x/_y.html.erb' => "<%= t('a.body.Note') %>\n<%= t('a.Other') %>\n<%= t('a.title') %>\n<%= t('a.last') %>\n" }
    hits = edges(files).select { it['kind'] == 'i18n' }
    assert_equal 1, hits.size
    assert_equal 5, hits.first['to']['line']
    keys = Relations.new(data(files)).send(:translation_keys)
    assert_equal %w[a a.body a.folded a.last a.title], keys.keys.sort
  end

  def test_yaml_merge_keys_are_not_keys
    files = { 'config/locales/en.yml' => "en:\n  base: &b\n    hi: x\n  other:\n    <<: *b\n    bye: y\n" }
    keys = Relations.new(data(files)).send(:translation_keys)
    assert_equal %w[base base.hi other other.bye].sort, keys.keys.sort
  end

  def test_instance_variables_are_not_method_calls
    owner = { 'm.rb' => "class M\n  attr_reader :user_name\nend\n" }
    assert_empty pairs(owner.merge('u.rb' => "@user_name = 1\n@user_name\n@@user_name\n"), 'method')
    assert_equal 1, pairs(owner.merge('u.rb' => "user_name\n"), 'method').size
  end
end
