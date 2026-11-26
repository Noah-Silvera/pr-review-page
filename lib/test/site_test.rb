require 'minitest/autorun'
require 'json'
require 'socket'
require_relative '../site'

class SiteTest < Minitest::Test
  def test_a_page_file_reads_as_utf8_text_when_the_server_names_no_charset
    server = TCPServer.new('127.0.0.1', 0)
    body = JSON.generate('title' => "Don’t drop the batch")
    thread = Thread.new do
      client = server.accept
      nil until client.gets == "\r\n"
      client.write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
      client.close
    end
    site = GenerateReviewArtifact::Site.new("http://127.0.0.1:#{server.addr[1]}")

    text = site.file('o/r/1', 'review-data.json')

    assert_equal Encoding::UTF_8, text.encoding
    assert_equal({ 'data' => body }, JSON.parse(JSON.generate('data' => text)))
  ensure
    thread&.join
    server&.close
  end
end
