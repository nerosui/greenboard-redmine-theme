# frozen_string_literal: true

require File.expand_path('../../test_helper', File.dirname(__FILE__))

# Tables in ADF / ProseMirror bodies become Markdown tables: a pipe or a backslash in a cell
# must not end the cell early.
class GreenboardMigrationAdfTest < ActiveSupport::TestCase
  Adf = RedmineGreenboard::Migration::Adf

  def doc_with_table(*rows)
    {
      'type' => 'doc',
      'content' => [{
        'type' => 'table',
        'content' => rows.map do |cells|
          { 'type' => 'tableRow',
            'content' => cells.map do |text|
              { 'type' => 'tableCell',
                'content' => [{ 'type' => 'paragraph', 'content' => [{ 'type' => 'text', 'text' => text }] }] }
            end }
        end
      }]
    }
  end

  def test_table_with_plain_cells
    assert_equal "| a | b |\n| --- | --- |\n| 1 | 2 |", Adf.to_markdown(doc_with_table(%w[a b], %w[1 2]))
  end

  def test_pipe_in_a_cell_is_escaped
    assert_equal "| a\\|b | c |\n| --- | --- |", Adf.to_markdown(doc_with_table(['a|b', 'c']))
  end

  def test_backslash_before_a_pipe_is_escaped_too
    assert_equal "| a\\\\\\|b | c |\n| --- | --- |", Adf.to_markdown(doc_with_table(['a\\|b', 'c']))
  end

  def test_other_backslashes_are_kept
    assert_equal "| C:\\dir | c |\n| --- | --- |", Adf.to_markdown(doc_with_table(['C:\\dir', 'c']))
  end

  def test_escaped_pipes_do_not_add_columns
    assert_equal "| a\\|b\\|c |\n| --- |", Adf.to_markdown(doc_with_table(['a|b|c']))
  end
end
