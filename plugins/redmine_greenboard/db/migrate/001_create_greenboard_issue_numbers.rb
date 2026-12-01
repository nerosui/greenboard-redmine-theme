# frozen_string_literal: true

# Per-project issue numbers behind the "DEMO-5" keys (refs #75). Each issue gets one current
# row in the project it lives in; after a move the old row stays with current = false, so the old
# key still opens the issue and its number is never handed out again in that project.
class CreateGreenboardIssueNumbers < ActiveRecord::Migration[7.2]
  # Only the columns this migration needs, so a later change to the plugin's model cannot break it
  class Row < ActiveRecord::Base
    self.table_name = 'greenboard_issue_numbers'
  end

  def up
    create_table :greenboard_issue_numbers do |t|
      t.integer :project_id, null: false
      t.integer :number, null: false
      t.integer :issue_id, null: false
      t.boolean :current, null: false, default: true
    end
    add_index :greenboard_issue_numbers, %i[project_id number], unique: true, name: 'index_gb_issue_numbers_on_project_number'
    add_index :greenboard_issue_numbers, %i[issue_id current], name: 'index_gb_issue_numbers_on_issue'

    backfill
  end

  def down
    drop_table :greenboard_issue_numbers
  end

  private

  # Existing issues are numbered 1, 2, 3 … per project in the order they were created (their id)
  def backfill
    issues = select_rows('SELECT id, project_id FROM issues ORDER BY project_id, id')
    next_number = Hash.new(0)
    rows = issues.map do |id, project_id|
      project_id = project_id.to_i
      { project_id: project_id, number: next_number[project_id] += 1, issue_id: id.to_i, current: true }
    end
    rows.each_slice(1000) { |slice| Row.insert_all(slice) }
  end
end
