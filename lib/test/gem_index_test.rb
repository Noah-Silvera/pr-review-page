require 'open3'
require_relative 'gem_archive_fixture'
require_relative '../gem_index'

class GemIndexTest < Minitest::Test
  GemIndex = GenerateReviewArtifact::GemIndex

  def scan(files) = GemIndex.scan(files)

  def defs(files) = scan(files)['defs']

  def test_nesting_comes_from_indentation
    source = "module Faraday\n  class Error < StandardError\n  end\n\n  class ConnectionFailed < Error\n  end\nend\n"

    assert_equal({ 'Faraday' => [['lib/faraday/error.rb', 1]], 'Faraday::Error' => [['lib/faraday/error.rb', 2]], 'Faraday::ConnectionFailed' => [['lib/faraday/error.rb', 5]] }, defs('lib/faraday/error.rb' => source))
  end

  def test_compact_names_qualify_by_the_enclosing_scope
    found = defs('lib/a.rb' => "module Outer\n  class Inner::Deep\n    class Leaf\n    end\n  end\nend\nclass Top::Other\nend\n")

    assert_equal %w[Outer Outer::Inner::Deep Outer::Inner::Deep::Leaf Top::Other], found.keys
  end

  def test_a_leading_double_colon_resets_the_scope
    found = defs('lib/a.rb' => "module Outer\n  class ::Elsewhere\n    class Child\n    end\n  end\nend\n")

    assert_equal %w[Outer Elsewhere Elsewhere::Child], found.keys
  end

  def test_siblings_pop_the_stack
    found = defs('lib/a.rb' => "module One\n  class A\n  end\n  class B\n  end\nend\nmodule Two\n  class C\n  end\nend\n")

    assert_equal %w[One One::A One::B Two Two::C], found.keys
  end

  def test_singleton_class_is_not_a_definition
    found = defs('lib/a.rb' => "class Widget\n  class << self\n    def build = new\n  end\nend\n")

    assert_equal ['Widget'], found.keys
  end

  def test_a_class_reopened_in_two_files_lists_both
    found = defs('lib/a.rb' => "class Widget\nend\n", 'app/models/widget.rb' => "\n\nclass Widget\nend\n")

    assert_equal [['lib/a.rb', 1], ['app/models/widget.rb', 3]], found['Widget']
  end

  def test_constant_assignments_are_recorded_under_their_scope
    found = defs('lib/a.rb' => "module Stripe\n  module ApiVersion\n    CURRENT = '2024'\n  end\n  LIMIT = 3\nend\nTOP = 1\n")

    assert_equal [['lib/a.rb', 3]], found['Stripe::ApiVersion::CURRENT']
    assert_equal [['lib/a.rb', 5]], found['Stripe::LIMIT']
    assert_equal [['lib/a.rb', 7]], found['TOP']
  end

  def test_comparisons_and_matches_are_not_assignments
    found = defs('lib/a.rb' => "module M\n  FOO == 1\n  BAR =~ /x/\n  BAZ = 2\nend\n")

    assert_equal %w[M M::BAZ], found.keys
  end

  def test_lowercase_assignments_are_not_recorded
    assert_equal ['M'], defs('lib/a.rb' => "module M\n  foo = 1\n  Foo = 2\nend\n").keys
  end

  def test_only_ruby_files_under_lib_or_app_are_scanned
    files = { 'lib/ok.rb' => "class Ok\nend\n", 'app/models/ok2.rb' => "class Ok2\nend\n", 'core/lib/ok3.rb' => "class Ok3\nend\n", 'lib/readme.md' => "class Md\nend\n",
              'other/x.rb' => "class Other\nend\n", 'library/x.rb' => "class Library\nend\n", 'spec/support/x.rb' => "class Spec\nend\n", 'lib/spec/x.rb' => "class InLibSpec\nend\n",
              'lib/test/x.rb' => "class InTest\nend\n", 'core/lib/sandbox/x.rb' => "class Sandboxed\nend\n" }

    assert_equal %w[Ok Ok2 Ok3], defs(files).keys
  end

  def test_traversal_and_absolute_paths_are_ignored
    assert_empty defs('lib/../escape.rb' => "class Escape\nend\n", '../lib/x.rb' => "class Up\nend\n", '/lib/x.rb' => "class Absolute\nend\n")
  end

  def test_blobs_cover_only_files_with_definitions
    scanned = scan('lib/a.rb' => "class A\nend\n", 'lib/b.rb' => "puts 1\n")

    assert_equal ['lib/a.rb'], scanned['blobs'].keys
  end

  def test_blob_sha_equals_git_hash_object
    text = "class Café\nend\n"
    out, status = Open3.capture2('git', 'hash-object', '--stdin', stdin_data: text.b)

    assert_predicate status, :success?
    assert_equal out.strip, scan('lib/a.rb' => text)['blobs']['lib/a.rb']
  end

  def test_blob_sha_uses_the_raw_bytes_of_invalid_utf8
    bytes = "class A\nend\n# \xFF\xFE\n".b
    out, = Open3.capture2('git', 'hash-object', '--stdin', stdin_data: bytes)

    assert_equal out.strip, scan('lib/a.rb' => bytes)['blobs']['lib/a.rb']
    assert_equal ['A'], defs('lib/a.rb' => bytes).keys
  end

  def test_gem_entries_read_data_tar_gz_of_a_gem_file
    gem = GemArchiveFixture.gem_file('lib/widget.rb' => "class Widget\nend\n", 'spec/widget_spec.rb' => "class WidgetSpec\nend\n", 'README.md' => 'x')

    assert_equal [['lib/widget.rb', "class Widget\nend\n"]], GemIndex.gem_entries(StringIO.new(gem)).to_a
    assert_equal ['Widget'], scan(GemIndex.gem_entries(StringIO.new(gem)))['defs'].keys
  end

  def test_gem_entries_ignore_other_archive_members
    gem = GemArchiveFixture.tar('metadata.gz' => GemArchiveFixture.gzip("class Meta\nend\n"), 'checksums.yaml.gz' => 'x')

    assert_empty GemIndex.gem_entries(StringIO.new(gem)).to_a
  end

  def test_gem_entries_skip_traversal_members
    gem = GemArchiveFixture.gem_file('../lib/escape.rb' => "class Escape\nend\n", 'lib/ok.rb' => "class Ok\nend\n")

    assert_equal ['lib/ok.rb'], GemIndex.gem_entries(StringIO.new(gem)).map(&:first)
  end

  def test_tarball_entries_strip_the_first_path_component
    tarball = GemArchiveFixture.tarball('acme-widget-abc123', 'core/lib/widget.rb' => "class Widget\nend\n", 'spec/widget_spec.rb' => "class S\nend\n", 'README.md' => 'x')

    assert_equal [['core/lib/widget.rb', "class Widget\nend\n"]], GemIndex.tarball_entries(StringIO.new(tarball)).to_a
  end

  def test_tarball_entries_skip_traversal_members
    tarball = GemArchiveFixture.tarball('acme-widget-abc123', '../lib/escape.rb' => "class Escape\nend\n")

    assert_empty GemIndex.tarball_entries(StringIO.new(tarball)).to_a
  end

  def test_scan_accepts_an_enumerator_of_entries
    tarball = GemArchiveFixture.tarball('o-r-sha', 'lib/a.rb' => "module A\nend\n")

    assert_equal ['A'], scan(GemIndex.tarball_entries(StringIO.new(tarball)))['defs'].keys
  end

  def test_nothing_is_evaluated
    marker = File.join(Dir.tmpdir, "gem-index-eval-#{Process.pid}")
    scan('lib/a.rb' => "File.write(#{marker.inspect}, 'x')\nclass A\nend\n")

    refute File.exist?(marker)
  end
end
