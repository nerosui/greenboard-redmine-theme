# frozen_string_literal: true

require File.expand_path('../test_helper', File.dirname(__FILE__))
require File.expand_path('../../db/migrate/001_create_greenboard_issue_numbers', File.dirname(__FILE__))

# Per-project issue numbers behind the "DEMO-5" keys (refs #75)
class GreenboardIssueKeysTest < ActiveSupport::TestCase
  fixtures :users, :email_addresses, :user_preferences, :roles, :members, :member_roles, :trackers,
           :issue_statuses, :enumerations, :workflows, :projects_trackers, :enabled_modules

  Keys = RedmineGreenboard::IssueKeys

  def setup
    User.current = nil
    @a = Project.generate!(identifier: 'alpha', tracker_ids: Tracker.ids)
    @b = Project.generate!(identifier: 'my-beta', tracker_ids: Tracker.ids)
  end

  def new_issue(project, **attrs)
    Issue.generate!({ project: project, tracker: project.trackers.first }.merge(attrs))
  end

  def test_numbers_count_per_project
    a1 = new_issue(@a)
    b1 = new_issue(@b)
    a2 = new_issue(@a)
    assert_equal [1, 1, 2], [a1, b1, a2].map { |i| Keys.number(i) }
    assert_equal 'ALPHA-2', Keys.key(a2)
    assert_equal 'MY-BETA-1', Keys.key(b1)
  end

  def test_keys_for_looks_up_many_issues_at_once
    a1 = new_issue(@a)
    b1 = new_issue(@b)
    assert_equal({ a1.id => 'ALPHA-1', b1.id => 'MY-BETA-1' }, Keys.keys_for([a1.id, b1.id, 0, 999_999]))
  end

  def test_an_issue_without_a_number_falls_back_to_its_id
    issue = new_issue(@a)
    GreenboardIssueNumber.where(issue_id: issue.id).delete_all
    assert_equal "##{issue.id}", Keys.key(issue)
  end

  def test_an_issue_without_a_project_falls_back_to_its_id
    assert_equal '#', Keys.key(Issue.new)
    assert_equal '#', Keys.key(nil)
  end

  def test_a_key_of_a_project_whose_identifier_starts_with_a_digit
    issue = new_issue(Project.generate!(identifier: '2024web', tracker_ids: Tracker.ids))
    assert_equal '2024WEB-1', Keys.key(issue)
    assert_equal issue.id, Keys.issue_id_for('2024WEB-1')
  end

  def test_a_requested_number_too_large_for_the_column_is_ignored
    assert_equal 1, Keys.number(new_issue(@a, gb_requested_number: 99_999_999_999))
  end

  def test_a_key_finds_its_issue
    a1 = new_issue(@a)
    b1 = new_issue(@b)
    assert_equal a1.id, Keys.issue_id_for('ALPHA-1')
    assert_equal a1.id, Keys.issue_id_for(' alpha-1 ')
    assert_equal b1.id, Keys.issue_id_for('MY-BETA-1')
    assert_nil Keys.issue_id_for('ALPHA-2')
    assert_nil Keys.issue_id_for('UTF-8')
    assert_nil Keys.issue_id_for("##{a1.id}")
  end

  def test_a_moved_issue_gets_a_new_number_and_keeps_its_old_key
    new_issue(@b)
    moved = new_issue(@a)
    kept = new_issue(@a)
    moved.reload.project = @b
    moved.save!

    assert_equal 'MY-BETA-2', Keys.key(moved.reload)
    assert_equal moved.id, Keys.issue_id_for('ALPHA-1'), 'the old key still opens it'
    assert_equal 3, Keys.number(new_issue(@a)), 'ALPHA-1 is not handed out again'
    assert_equal 'ALPHA-2', Keys.key(kept)
  end

  def test_an_issue_moved_back_gets_its_old_number_again
    issue = new_issue(@a)
    issue.reload.project = @b
    issue.save!
    issue.reload.project = @a
    issue.save!
    assert_equal 'ALPHA-1', Keys.key(issue.reload)
    assert_equal 1, GreenboardIssueNumber.where(issue_id: issue.id, current: true).count
  end

  def test_numbers_of_deleted_issues_are_not_reused
    first = new_issue(@a)
    first.destroy
    assert_equal 2, Keys.number(new_issue(@a))
  end

  def test_a_copy_gets_its_own_number
    original = new_issue(@a)
    copy = Issue.new.copy_from(original)
    copy.save!
    assert_equal 'ALPHA-2', Keys.key(copy)
  end

  def test_a_requested_number_is_used_when_free
    assert_equal 12, Keys.number(new_issue(@a, gb_requested_number: 12))
    assert_equal 13, Keys.number(new_issue(@a, gb_requested_number: 12)), 'taken: the next free one'
    assert_equal 5, Keys.number(new_issue(@a, gb_requested_number: 5))
    assert_equal 14, Keys.number(new_issue(@a))
  end

  def test_deleting_a_project_deletes_its_numbers
    issue = new_issue(@a)
    @a.reload.destroy
    assert_not GreenboardIssueNumber.exists?(issue_id: issue.id)
  end

  def test_the_migration_numbers_existing_issues_in_creation_order
    a1 = new_issue(@a)
    b1 = new_issue(@b)
    a2 = new_issue(@a)
    GreenboardIssueNumber.delete_all
    ActiveRecord::Migration.suppress_messages { CreateGreenboardIssueNumbers.new.send(:backfill) }
    assert_equal [1, 1, 2], [a1, b1, a2].map { |i| Keys.number(i) }
  end
end
