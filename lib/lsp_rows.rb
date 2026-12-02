require 'uri'

module GenerateReviewArtifact
  module LspRows
    module_function

    def edges(rows, dir, gem_dirs)
      root = File.expand_path(dir)
      gems = gem_dirs.map(&:to_s).reject(&:empty?).map { File.expand_path(it) }
      dropped = 0
      edges = rows.filter_map do |row|
        edge = edge(row, root, gems)
        dropped += 1 unless edge
        edge
      end
      [edges, dropped]
    end

    def edge(row, root, gems)
      from = inside(path(row['uri']), root)
      origin = row['originSelectionRange']
      target_path = path(row['targetUri'])
      return unless from && origin.is_a?(Hash) && target_path && row.dig('targetRange', 'start')

      to = target(target_path, root, gems)
      return unless to

      start = origin['start']
      edge = { 'from' => { 'path' => from, 'line' => start['line'].to_i + 1, 'col' => start['character'].to_i, 'end_col' => origin.dig('end', 'character').to_i },
               'to' => to.merge('line' => row.dig('targetRange', 'start', 'line').to_i + 1), 'kind' => row['rule'] }
      edge['via'] = row['basis'] if row['basis']
      edge['source'] = row['source'] if row['source']
      edge
    end

    def target(abs, root, gems)
      local = inside(abs, root)
      return { 'path' => local } if local

      dir = gems.select { abs.start_with?("#{it}/") }.max_by(&:size)
      { 'gem' => File.basename(dir), 'path' => abs.delete_prefix("#{dir}/") } if dir
    end

    def inside(abs, root) = abs&.start_with?("#{root}/") ? abs.delete_prefix("#{root}/") : nil

    def path(uri)
      return unless uri.is_a?(String) && uri.start_with?('file://')

      URI.decode_uri_component(uri.delete_prefix('file://'))
    end
  end
end
