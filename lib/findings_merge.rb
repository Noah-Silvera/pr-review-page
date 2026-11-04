require 'json'
require 'optparse'
require_relative 'commands'
require_relative 'schema'

module GenerateReviewArtifact
  module FindingsMerge
    Refused = Commands::Refused

    USAGE = 'findings merge --out <findings.json> <findings.json>...'.freeze

    module_function

    def run(arguments)
      out = nil
      files = OptionParser.new { |o| o.on('--out FILE') { out = it } }.parse(arguments)
      raise Refused, USAGE unless out && files.any?

      docs = files.map { read(it) }
      doc = merge(docs, files)
      problems = Schema.problems(doc)
      raise Refused, problems.join("\n") if problems.any?

      File.write(out, JSON.pretty_generate(doc))
      puts "#{doc['findings'].size} findings written to #{out} (#{docs.sum { Array(it['findings']).size } - doc['findings'].size} duplicates dropped)"
    rescue OptionParser::ParseError => e
      raise Refused, "#{e.message}. #{USAGE}"
    end

    def merge(docs, files)
      pr = docs.first['pr']
      docs.zip(files).each do |doc, file|
        raise Refused, "#{file} is for #{identity(doc).inspect}, not #{identity(docs.first).inspect}" unless identity(doc) == identity(docs.first)
      end
      findings = docs.flat_map { Array(it['findings']) }.uniq { it.values_at('file', 'line', 'subject') }
      { 'pr' => pr,
        'commits' => docs.flat_map { Array(it['commits']) }.uniq { it['sha'] },
        'findings' => findings.each_with_index.map { |finding, index| finding.merge('id' => "f#{index + 1}") },
        'dropped' => docs.flat_map { Array(it['dropped']) }.uniq }
    end

    def identity(doc) = doc['pr'].is_a?(Hash) ? doc['pr'].values_at('repo', 'number') : nil

    def read(file)
      doc = JSON.parse(File.read(file))
      raise Refused, "#{file} is not a findings.json object" unless doc.is_a?(Hash)

      doc
    rescue Errno::ENOENT, JSON::ParserError => e
      raise Refused, "#{file}: #{e.message}"
    end
  end
end
