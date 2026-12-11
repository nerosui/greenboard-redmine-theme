# frozen_string_literal: true

module RedmineGreenboard
  module Migration
    # Atlassian Document Format (Jira Cloud v3 bodies) -> Markdown (CommonMark). Backlog's
    # documents are ProseMirror (Tiptap) JSON, the same tree with a few other names, and go
    # through here too. Unknown nodes fall back to their text content, so nothing is
    # silently dropped.
    module Adf
      module_function

      def to_markdown(doc, media_names = {})
        return doc.to_s unless doc.is_a?(Hash)

        blocks(doc['content'], media_names).strip
      end

      def blocks(nodes, media, indent = '')
        Array(nodes).map { |n| block(n, media, indent) }.reject(&:empty?).join("\n\n")
      end

      def block(node, media, indent)
        c = node['content']
        case node['type']
        when 'paragraph' then indent + inline(c, media)
        when 'heading' then "#{indent}#{'#' * node.dig('attrs', 'level').to_i.clamp(1, 6)} #{inline(c, media)}"
        when 'bulletList' then list(c, media, indent) { '- ' }
        when 'orderedList'
          first = (node.dig('attrs', 'order') || node.dig('attrs', 'start')).to_i.clamp(1, 10_000)
          list(c, media, indent) { |i| "#{i + first}. " }
        when 'taskList'
          list(c, media, indent) do |_, item|
            done = item.dig('attrs', 'state') == 'DONE' || item.dig('attrs', 'checked') == true
            done ? '- [x] ' : '- [ ] '
          end
        when 'codeBlock'
          lang = node.dig('attrs', 'language').to_s
          "#{indent}```#{lang}\n#{text(c)}\n#{indent}```"
        when 'blockquote', 'panel'
          blocks(c, media).lines.map { |l| "#{indent}> #{l.chomp}" }.join("\n")
        when 'rule', 'horizontalRule' then "#{indent}---"
        when 'table' then table(c, media)
        when 'mediaSingle', 'mediaGroup'
          Array(c).map { |m| media_ref(m, media) }.join("\n")
        when 'media' then media_ref(node, media)
        when 'image' then image(node)
        when 'expand', 'nestedExpand'
          title = node.dig('attrs', 'title').to_s
          [title.empty? ? nil : "#{indent}**#{title}**", blocks(c, media, indent)].compact.join("\n\n")
        else
          c ? blocks(c, media, indent) : inline([node], media)
        end
      end

      def list(items, media, indent)
        Array(items).each_with_index.map do |item, i|
          marker = yield(i, item)
          head, sub = list_item(item, media, indent)
          ["#{indent}#{marker}#{head}", sub.empty? ? nil : sub].compact.join("\n")
        end.join("\n")
      end

      # [first line, nested blocks] of a listItem / taskItem
      def list_item(item, media, indent)
        inner = Array(item['content'])
        return [inline(inner, media), ''] if item['type'] == 'taskItem' && inner.none? { |n| n['type'] == 'paragraph' }

        first, *rest = inner
        return ['', ''] unless first

        head = first['type'] == 'paragraph' ? inline(first['content'], media) : block(first, media, '').strip
        [head, blocks(rest, media, "#{indent}  ")]
      end

      def table(rows, media)
        rows = Array(rows).map { |row| Array(row['content']).map { |cell| table_cell(blocks(cell['content'], media)) } }
        return '' if rows.empty?

        lines = rows.map { |cells| "| #{cells.join(' | ')} |" }
        ([lines.first, "|#{' --- |' * [rows.first.size, 1].max}"] + lines.drop(1)).join("\n")
      end

      # One line per cell. A pipe ends the cell unless escaped, and a backslash right before it would
      # escape the escape (`\\|` is a backslash, then the end of the cell), so those backslashes are
      # doubled too. Other backslashes are left as they are: inside a code span they are literal.
      def table_cell(str)
        str.gsub(/\s*\n+\s*/, ' ').gsub(/(\\*)\|/) { "#{Regexp.last_match(1) * 2}\\|" }
      end

      def media_ref(node, media)
        attrs = node['attrs'] || {}
        name = media[attrs['id'].to_s] || attrs['alt'].to_s
        name.empty? ? '' : "![#{name}](#{name.gsub(' ', '%20')})"
      end

      def image(node)
        attrs = node['attrs'] || {}
        src = attrs['src'].to_s
        return '' if src.empty?

        alt = attrs['alt'].presence || File.basename(src.split('?').first.to_s)
        "![#{alt}](#{src})"
      end

      def text(nodes)
        Array(nodes).map { |n| n['text'] || text(n['content']) }.join
      end

      def inline(nodes, media)
        Array(nodes).map do |n|
          case n['type']
          when 'text' then marks(n['text'].to_s, n['marks'])
          when 'hardBreak' then "  \n"
          when 'mention' then n.dig('attrs', 'text').to_s
          when 'emoji' then n.dig('attrs', 'text').presence || n.dig('attrs', 'shortName').to_s
          when 'inlineCard', 'blockCard' then n.dig('attrs', 'url').to_s
          when 'date'
            ts = n.dig('attrs', 'timestamp').to_i
            ts.positive? ? Time.at(ts / 1000).utc.strftime('%Y-%m-%d') : ''
          when 'status' then "`#{n.dig('attrs', 'text')}`"
          when 'media', 'mediaInline' then media_ref(n, media)
          when 'image' then image(n)
          else
            n['content'] ? inline(n['content'], media) : n['text'].to_s
          end
        end.join
      end

      def marks(str, marks)
        Array(marks).reduce(str) do |s, m|
          case m['type']
          when 'strong', 'bold' then "**#{s}**"
          when 'em', 'italic' then "*#{s}*"
          when 'strike', 'strikethrough' then "~~#{s}~~"
          when 'code' then "`#{s}`"
          when 'link' then "[#{s}](#{m.dig('attrs', 'href')})"
          else s
          end
        end
      end
    end
  end
end
