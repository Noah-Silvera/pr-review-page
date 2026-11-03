require 'minitest/autorun'
require 'tmpdir'
require_relative '../repro_publisher'

class ReproPublisherTest < Minitest::Test
  Publisher = GenerateReviewArtifact::ReproPublisher

  def with_script(body)
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'repro-publish.sh')
      File.write(path, "#!/bin/bash\n#{body}\n")
      yield Publisher.new(script: path), dir
    end
  end

  def test_preview_passes_the_verb_pr_and_finding_and_parses_json
    with_script('echo "{\"args\": \"$*\"}"') do |publisher|
      assert_equal({ 'args' => 'preview 7 f1 --json' }, publisher.preview(7, 'f1'))
    end
  end

  def test_publish_passes_the_expected_sha
    with_script('echo "{\"args\": \"$*\"}"') do |publisher|
      assert_equal 'publish 7 f1 --expect-sha abc --json', publisher.publish(7, 'f1', 'abc')['args']
    end
  end

  def test_a_refusal_becomes_an_error_with_every_stderr_line
    with_script("echo 'message: bin/internal-tool' >&2; echo 'refused: publish checks failed' >&2; exit 1") do |publisher|
      error = assert_raises(Publisher::Error) { publisher.preview(7, 'f1') }
      assert_equal 'message: bin/internal-tool; publish checks failed', error.message
    end
  end

  def test_output_that_is_not_json_is_an_error
    with_script('echo nope') do |publisher|
      assert_raises(Publisher::Error) { publisher.preview(7, 'f1') }
    end
  end

  def test_a_missing_script_is_an_error_not_a_crash
    error = assert_raises(Publisher::Error) { Publisher.new(script: '/nonexistent/repro-publish.sh').preview(7, 'f1') }
    assert_match(/not set up on this machine/, error.message)
  end

  def test_there_is_no_configured_publisher_without_a_script
    assert_nil Publisher.configured(script: '/nonexistent/repro-publish.sh')
  end

  def test_a_script_on_disk_is_the_configured_publisher
    with_script('echo "{\"args\": \"$*\"}"') do |_, dir|
      assert_equal 'preview 7 f1 --json', Publisher.configured(script: File.join(dir, 'repro-publish.sh')).preview(7, 'f1')['args']
    end
  end
end
