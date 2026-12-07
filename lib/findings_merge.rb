require 'json'
require 'optparse'
require_relative 'commands'
require_relative 'reproduction'
require_relative 'schema'

module GenerateReviewArtifact
  module FindingsMerge
    Refused = Commands::Refused

    USAGE = 'findings merge --out <findings.json> [--candidates <candidates.json>] [--source <skill>=<findings.json>]... [<findings.json>...]'.freeze
    WINDOW = 3

    module_function

    def run(arguments)
      out = candidates = nil
      sources = []
      files = OptionParser.new do |o|
        o.on('--out FILE') { out = it }
        o.on('--candidates FILE') { candidates = it }
        o.on('--source SKILL=FILE') { sources << it.split('=', 2) }
      end.parse(arguments)
      raise Refused, USAGE unless out && (files.any? || sources.any?)
      raise Refused, "--source needs <skill>=<file>. #{USAGE}" if sources.any? { it.size != 2 || it.any?(&:empty?) }

      files += sources.map(&:last)
      docs = files.map { read(it) }
      sources.each_with_index { |(skill, _), i| stamp(docs[files.size - sources.size + i], skill) }
      doc = merge(docs, files)
      problems = Schema.problems(doc)
      raise Refused, problems.join("\n") if problems.any?

      File.write(out, JSON.pretty_generate(doc))
      File.write(candidates, JSON.pretty_generate(groups(doc['findings']))) if candidates
      puts "#{doc['findings'].size} findings written to #{out} (#{docs.sum { Array(it['findings']).size } - doc['findings'].size} duplicates dropped)"
    rescue OptionParser::ParseError => e
      raise Refused, "#{e.message}. #{USAGE}"
    end

    def merge(docs, files)
      pr = docs.first['pr']
      docs.zip(files).each do |doc, file|
        raise Refused, "#{file} is for #{identity(doc).inspect}, not #{identity(docs.first).inspect}" unless identity(doc) == identity(docs.first)
      end
      findings = docs.flat_map { Array(it['findings']) }.group_by { it.values_at('file', 'line', 'subject') }.values.map do |same|
        found_by = same.flat_map { Array(it['found_by']) }.uniq
        reproductions = Reproduction.concat(same.map { it['reproductions'] })
        finding = found_by.empty? ? same.first : same.first.merge('found_by' => found_by)
        reproductions.empty? ? finding : finding.merge('reproductions' => reproductions)
      end
      { 'pr' => pr,
        'commits' => docs.flat_map { Array(it['commits']) }.uniq { it['sha'] },
        'findings' => findings.each_with_index.map { |finding, index| finding.merge('id' => "f#{index + 1}") },
        'dropped' => docs.flat_map { Array(it['dropped']) }.uniq }
    end

    def stamp(doc, skill)
      doc['findings'] = Array(doc['findings']).map { it.merge('found_by' => (Array(it['found_by']) + [skill]).uniq) }
    end

    def groups(findings)
      findings.select { Array(it['found_by']).any? }.group_by { it.values_at('file', 'commit') }.values.flat_map do |same|
        same.sort_by { it['line'].to_i }.slice_when { |a, b| b['line'].to_i - a['line'].to_i > WINDOW }
            .select { |chain| chain.flat_map { it['found_by'] }.uniq.size > 1 }.map { |chain| chain.map { it['id'] } }
      end
    end

    def identity(doc) = doc['pr'].is_a?(Hash) ? doc['pr'].values_at('repo', 'number') : nil

    def read(file)
      doc = JSON.parse(File.read(file))
      raise Refused, "#{file} is not a findings.json object" unless doc.is_a?(Hash)

      dir = File.dirname(File.expand_path(file))
      Schema.normalize(doc).tap do |normal|
        normal['findings'] = Array(normal['findings']).map { it.is_a?(Hash) && it['reproductions'].is_a?(Array) ? it.merge('reproductions' => Reproduction.absolute(it['reproductions'], dir)) : it } if normal['findings'].is_a?(Array)
      end
    rescue Errno::ENOENT, JSON::ParserError => e
      raise Refused, "#{file}: #{e.message}"
    end
  end
end
