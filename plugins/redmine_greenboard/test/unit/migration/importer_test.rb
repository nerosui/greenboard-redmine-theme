# frozen_string_literal: true

require File.expand_path('../../test_helper', File.dirname(__FILE__))

class GreenboardMigrationImporterTest < ActiveSupport::TestCase
  include GreenboardMigrationTestHelper

  fixtures :users, :email_addresses, :user_preferences, :roles, :trackers, :issue_statuses, :enumerations,
           :workflows, :custom_fields

  def setup
    set_tmp_attachments_directory
    User.current = nil
    ActionMailer::Base.deliveries.clear
    @project = Project.generate!(tracker_ids: Tracker.ids)
    Member.create!(project: @project, principal: User.find(2), role_ids: [1])
    @runs = []
  end

  def teardown
    @runs.each(&:destroy)
    User.current = nil
  end

  BUG = 1
  FEATURE = 2
  NEW = 1
  ASSIGNED = 2
  CLOSED = 5
  LOW = 4
  HIGH = 6

  def run_for(data, mapping = {})
    run = Migration::Run.create('source' => data['source'], 'method' => 'csv', 'user_id' => 1)
    @runs << run
    run.write_data(data)
    options = { 'record_key' => true }.merge(mapping.delete('options') || {})
    run.update('status' => 'importing',
               'mapping' => { 'project_id' => @project.id, 'tracker' => {}, 'status' => {}, 'priority' => {},
                              'user' => {} }.merge(mapping).merge('options' => options))
    Migration::Run.find(run.id)
  end

  def import(data, mapping = {})
    Migration::Importer.new(run_for(data, mapping)).call
  end

  def imported(subject)
    @project.issues.find_by!(subject: subject)
  end

  def key_of(issue)
    cf = IssueCustomField.find_by!(name: Migration::Importer::KEY_FIELD_NAME)
    issue.reload.custom_field_value(cf)
  end

  # --- each source, end to end from its CSV ---

  def test_backlog_csv
    # dates and priority as imported, not derived from the subtask
    counts = with_settings(parent_issue_dates: 'independent', parent_issue_priority: 'independent') do
      import(from_csv('backlog'),
             'tracker' => { 'バグ' => BUG.to_s, 'タスク' => FEATURE.to_s },
             'status' => { '処理中' => ASSIGNED.to_s, '完了' => CLOSED.to_s },
             'priority' => { '高' => HIGH.to_s, '中' => LOW.to_s },
             'user' => { 'Redmine Admin' => '2', 'John Smith' => '2' },
             'options' => { 'create_versions' => true, 'create_categories' => true, 'import_time' => true })
    end
    assert_equal 2, counts['issues']
    assert_equal 2, counts['comments']
    assert_equal 1, counts['time_entries']

    bug = imported('ログインできない')
    assert_equal BUG, bug.tracker_id
    assert_equal ASSIGNED, bug.status_id
    assert_equal HIGH, bug.priority_id
    assert_equal 2, bug.assigned_to_id
    assert_equal 2, bug.author_id
    assert_equal Date.new(2026, 11, 1), bug.start_date
    assert_equal Date.new(2026, 11, 10), bug.due_date
    assert_equal 3.0, bug.estimated_hours
    assert_equal 'v1.0', bug.fixed_version.name
    assert_equal 'フロント', bug.category.name
    assert_equal 'SHOP-1', key_of(bug)
    assert_equal 1, RedmineGreenboard::IssueKeys.number(bug), "SHOP-1 keeps its number (refs #75)"
    assert_equal 1.5, bug.spent_hours

    doc = imported('手順書を書く')
    assert_equal FEATURE, doc.tracker_id
    assert_equal CLOSED, doc.status_id
    assert_equal LOW, doc.priority_id
    assert_equal bug.id, doc.parent_id
    assert_nil doc.start_date, 'a start date after the due date is dropped'
    assert doc.description.start_with?('*元の作成者: 外部 太郎*'), 'an unmapped author is named in the body'
  end

  def test_jira_csv
    counts = import(from_csv('jira'),
                    'tracker' => { 'Bug' => BUG.to_s, 'Sub-task' => FEATURE.to_s },
                    'status' => { 'In Progress' => ASSIGNED.to_s, 'Done' => CLOSED.to_s },
                    'user' => { '@admin' => '2', '@jsmith' => '2' },
                    'options' => { 'import_relations' => true, 'import_time' => true })
    assert_equal 3, counts['issues']
    assert_equal 2, counts['relations'], 'a link both issues report becomes one relation'

    bug = imported('Login fails')
    doc = imported('Write docs')
    release = imported('Release')
    assert_equal bug.id, doc.parent_id
    assert_equal CLOSED, doc.status_id
    assert_equal Time.utc(2026, 11, 3, 8), doc.closed_on
    assert_equal %w[Looking\ into\ it;\ will\ report Fixed], bug.journals.order(:id).map(&:notes)
    assert_equal ['blocks'], IssueRelation.where(issue_from_id: bug.id, issue_to_id: release.id).pluck(:relation_type)
    # "Release clones Write docs": Release is the copy
    assert_equal ['copied_to'], IssueRelation.where(issue_from_id: doc.id, issue_to_id: release.id).pluck(:relation_type)
    assert_equal 1.5, bug.spent_hours
  end

  def test_gitlab_csv
    counts = import(from_csv('gitlab'),
                    'tracker' => { 'Bug' => BUG.to_s, 'Issue' => FEATURE.to_s },
                    'status' => { 'Open' => NEW.to_s, 'Closed' => CLOSED.to_s },
                    'user' => { '@admin' => '2', '@jsmith' => '2' },
                    'options' => { 'append_source' => true })
    assert_equal 2, counts['issues']

    bug = imported('Login fails')
    assert_equal BUG, bug.tracker_id
    assert_equal '#1', key_of(bug)
    assert_includes bug.description, '移行元: [#1](https://gitlab.example.com/g/shop/-/issues/1)'
    assert_equal Time.utc(2026, 10, 30, 0, 15), bug.created_on
    assert imported('Write docs').closed?
  end

  def test_asana_csv
    counts = import(from_csv('asana'),
                    'tracker' => { 'Task' => FEATURE.to_s },
                    'status' => { 'In progress' => ASSIGNED.to_s, 'Done' => CLOSED.to_s },
                    'user' => { 'admin@somenet.foo' => '2' },
                    'options' => { 'import_relations' => true })
    assert_equal 3, counts['issues']
    assert_equal 1, counts['relations'], 'both ends report the dependency; one relation is made'

    task = imported('Login fails')
    sub = imported('Write docs')
    release = imported('Release')
    assert_equal task.id, sub.parent_id, 'the parent is found by its name'
    assert_equal 2, task.assigned_to_id
    assert IssueRelation.where(issue_from_id: task.id, issue_to_id: release.id, relation_type: 'blocks').exists?
  end

  # --- what a migration must never get wrong ---

  def test_importing_the_same_data_again_skips_issues_with_a_known_key
    data = from_csv('backlog')
    assert_equal 2, import(data)['issues']
    assert_no_difference -> { Issue.count } do
      counts = import(data)
      assert_equal 2, counts['skipped']
      assert_not counts.key?('issues')
    end
  end

  def test_a_new_issue_in_a_later_export_is_added_and_the_known_ones_are_skipped
    data = from_csv('jira')
    import('source' => 'jira', 'issues' => [data['issues'].first])
    counts = import(data, 'options' => { 'import_relations' => true })
    assert_equal 1, counts['skipped']
    assert_equal 2, counts['issues']
    assert_equal 3, @project.issues.count
    # Release's link to the issue of the earlier run is still made
    assert IssueRelation.where(issue_from_id: imported('Login fails').id, issue_to_id: imported('Release').id).exists?
  end

  def test_the_key_is_per_project
    data = from_csv('backlog')
    import(data)
    @project = Project.generate!(tracker_ids: Tracker.ids)
    assert_equal 2, import(data)['issues']
  end

  def test_without_record_key_nothing_is_recorded
    import(from_csv('backlog'), 'options' => { 'record_key' => false })
    assert_nil IssueCustomField.find_by(name: Migration::Importer::KEY_FIELD_NAME)
  end

  def test_original_dates_are_kept
    import(from_csv('backlog'),
           'status' => { '完了' => CLOSED.to_s }, 'user' => { 'Redmine Admin' => '2' },
           'options' => { 'import_time' => true })
    bug = imported('ログインできない')
    assert_equal Time.utc(2026, 10, 30, 0, 15), bug.created_on
    assert_equal Time.utc(2026, 11, 2, 9), bug.updated_on
    doc = imported('手順書を書く')
    assert_equal Time.utc(2026, 11, 3, 8), doc.closed_on, 'closed on its last update when the CSV has no closed date'
    assert_equal Date.new(2026, 11, 2), bug.time_entries.sole.spent_on
  end

  def test_comment_and_time_entry_dates_are_kept
    import(from_csv('jira'), 'options' => { 'import_time' => true })
    bug = imported('Login fails')
    assert_equal [Time.utc(2026, 11, 1, 1), Time.utc(2026, 11, 2, 8, 30)], bug.journals.order(:id).map(&:created_on)
    assert_equal Time.utc(2026, 11, 1, 1, 15), bug.time_entries.sole.created_on
  end

  def test_no_mail_is_sent_and_no_parent_history_is_written
    with_settings notified_events: %w[issue_added issue_updated issue_note_added] do
      import(from_csv('backlog'), 'user' => { 'Redmine Admin' => '2', 'John Smith' => '2' })
    end
    assert_empty ActionMailer::Base.deliveries
    parent = imported('ログインできない')
    assert_equal 2, parent.journals.count, 'only the two imported comments'
    assert parent.journals.all? { |j| j.details.empty? }
  end

  def test_mail_is_sent_again_after_the_import
    import(from_csv('backlog'))
    with_settings notified_events: %w[issue_added] do
      Issue.generate!(project: @project, author: User.find(1), assigned_to: User.find(2), notify: true)
    end
    assert_not_empty ActionMailer::Base.deliveries, 'the import must not silence normal requests'
  end

  def test_quiet_silences_even_issues_that_ask_to_notify
    with_settings notified_events: %w[issue_added] do
      Migration::Quiet.run do
        Issue.generate!(project: @project, author: User.find(1), assigned_to: User.find(2), notify: true)
      end
    end
    assert_empty ActionMailer::Base.deliveries
    assert_not Migration::Quiet.active?
  end

  def test_force_closed_closes_issues_the_source_closed
    import(from_csv('backlog'), 'options' => { 'force_closed' => true })
    assert imported('手順書を書く').closed?
    assert_not imported('ログインできない').closed?
  end

  def test_unassignable_user_is_left_out_or_added_as_member
    import(from_csv('backlog'), 'user' => { 'Redmine Admin' => '3' })
    assert_nil imported('ログインできない').assigned_to_id

    @project = Project.generate!(tracker_ids: Tracker.ids)
    counts = import(from_csv('backlog'), 'user' => { 'Redmine Admin' => '3' }, 'options' => { 'member_role_id' => '2' })
    assert_equal 3, imported('ログインできない').assigned_to_id
    assert_equal 1, counts['members']
  end

  def test_an_issue_that_fails_does_not_stop_the_others
    data = from_csv('backlog')
    data['issues'].first['comments'] = nil # broken data: raises after the issue is saved
    run = run_for(data)
    counts = Migration::Importer.new(run).call
    assert_equal 1, counts['failed']
    assert @project.issues.exists?(subject: '手順書を書く')
    assert Migration::Run.find(run.id)['log'].any? { |l| l['m'].start_with?('SHOP-1: NoMethodError') }
  end

  def test_an_unreadable_attachment_does_not_stop_the_wiki_and_file_import
    base = Migration::Sources::Base
    data = { 'source' => 'backlog', 'issues' => [],
             'wiki_pages' => [base.wiki_page(path: 'Broken', text: 'a', attachments: [{ 'filename' => 'broken.txt', 'file' => 'f1' }]),
                              base.wiki_page(path: 'Next', text: 'b', attachments: [{ 'filename' => 'ok.txt', 'file' => 'f2' }])],
             'files' => [{ 'filename' => 'shared.txt', 'file' => 'f3', 'dir' => '/' }] }
    run = run_for(data, 'options' => { 'import_wiki' => true, 'import_files' => true })
    %w[f1 f2 f3].each { |f| File.binwrite(File.join(run.files_dir, f), f) }
    Redmine::MimeType.stubs(:of).returns('text/plain')
    Redmine::MimeType.stubs(:of).with('broken.txt').raises(IOError, 'read error')

    counts = Migration::Importer.new(run).call
    assert_equal 2, counts['wiki_pages']
    assert_equal 1, counts['attachments']
    assert_equal 1, counts['files']
    assert_equal ['ok.txt'], @project.wiki.find_page('Next').attachments.map(&:filename)
    assert_equal ['shared.txt'], @project.attachments.map(&:filename)
    assert(Migration::Run.find(run.id)['log'].any? { |l| l['m'] == 'wiki Broken: broken.txt skipped (IOError read error)' })
  end
end
