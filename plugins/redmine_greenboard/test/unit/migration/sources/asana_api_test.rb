# frozen_string_literal: true

require File.expand_path('../../../test_helper', File.dirname(__FILE__))

# Collecting through the REST API, with the HTTP answers stubbed
class GreenboardMigrationAsanaApiTest < ActiveSupport::TestCase
  Migration = RedmineGreenboard::Migration
  Asana = Migration::Sources::Asana

  STORY_FIELDS = 'resource_subtype,text,created_at,created_by.name,created_by.email'
  TIME_FIELDS = 'duration_minutes,entered_on,created_at,created_by.name,created_by.email'

  def setup
    @run = GreenboardFakeRun.new
  end

  def teardown
    @run.destroy
  end

  def task(gid, subtasks: 0)
    { 'gid' => gid, 'name' => "Task #{gid}", 'created_at' => '2026-11-01T00:00:00.000Z', 'num_subtasks' => subtasks }
  end

  # Asana's paging: each page names the offset of the next one, the last page none
  def offset_pages(*pages)
    lambda do |q|
      n = q['offset'] ? q['offset'].delete_prefix('page').to_i : 0
      { 'data' => pages[n], 'next_page' => n + 1 < pages.size ? { 'offset' => "page#{n + 1}" } : nil }
    end
  end

  def comment(text, at)
    { 'resource_subtype' => 'comment_added', 'text' => text, 'created_at' => at, 'created_by' => { 'name' => 'Taro' } }
  end

  def attachment(gid, name, url: "https://files.example/#{gid}")
    { 'gid' => gid, 'name' => name, 'download_url' => url, 'created_at' => '2026-11-01T00:00:00.000Z' }
  end

  def collect
    empty = { 'data' => [], 'next_page' => nil }
    routes = {
      '/projects/1200' => { 'data' => { 'name' => 'Shop' } },
      '/tasks' => offset_pages([task('A', subtasks: 1)], [task('B')]),
      '/tasks/A/subtasks' => offset_pages([task('S')]),
      '/tasks/A/stories' => offset_pages(
        [comment('first', '2026-11-01T01:00:00.000Z'), { 'resource_subtype' => 'assigned', 'text' => 'assigned to Taro' }],
        [comment(' ', '2026-11-01T02:00:00.000Z'), comment('second', '2026-11-01T03:00:00.000Z')]
      ),
      '/tasks/A/time_tracking_entries' => offset_pages(
        [{ 'duration_minutes' => 30, 'entered_on' => '2026-11-01' }],
        [{ 'duration_minutes' => 90, 'entered_on' => '2026-11-02' }]
      ),
      '/attachments' => lambda do |q|
        if q['parent'] == 'A'
          offset_pages([attachment('1', 'a.txt')], [attachment('2', 'b.txt'), attachment('3', 'link', url: nil)]).call(q)
        else
          empty
        end
      end,
      'https://files.example/1' => 'x', 'https://files.example/2' => 'x'
    }
    %w[B S].each do |gid|
      routes["/tasks/#{gid}/stories"] = empty
      routes["/tasks/#{gid}/time_tracking_entries"] = empty
    end
    @http = GreenboardFakeHttp.new(routes)
    source = Asana.new({ api_key: 'k', project: '1200' }, @run)
    source.instance_variable_set(:@http, @http)
    Time.use_zone('Tokyo') { source.collect }
  end

  def requests_to(path)
    @http.requests.select { |p, _| p == path }.map(&:last)
  end

  def test_tasks_over_several_pages_and_their_subtasks
    data = collect
    assert_equal %w[A S B], data['issues'].map { |i| i['key'] }
    assert_equal [nil, 'A', nil], data['issues'].map { |i| i['parent_key'] }
    assert_equal [{ 'project' => '1200', 'opt_fields' => Asana::TASK_FIELDS, 'limit' => 100 },
                  { 'project' => '1200', 'opt_fields' => Asana::TASK_FIELDS, 'limit' => 100, 'offset' => 'page1' }],
                 requests_to('/tasks')
    assert_equal [{ 'opt_fields' => Asana::TASK_FIELDS, 'limit' => 100 }], requests_to('/tasks/A/subtasks')
  end

  def test_comments_over_several_pages
    comments = collect['issues'].first['comments']
    assert_equal %w[first second], comments.map { |c| c['body'] }, 'every page, only non-blank comments'
    assert_equal 'Taro', comments.first['author']['name']
    assert_equal [{ 'opt_fields' => STORY_FIELDS, 'limit' => 100 },
                  { 'opt_fields' => STORY_FIELDS, 'limit' => 100, 'offset' => 'page1' }],
                 requests_to('/tasks/A/stories')
  end

  def test_time_entries_over_several_pages
    entries = collect['issues'].first['time_entries']
    assert_equal [0.5, 1.5], entries.map { |e| e['hours'] }
    assert_equal [{ 'opt_fields' => TIME_FIELDS, 'limit' => 100 },
                  { 'opt_fields' => TIME_FIELDS, 'limit' => 100, 'offset' => 'page1' }],
                 requests_to('/tasks/A/time_tracking_entries')
  end

  def test_attachments_over_several_pages
    attachments = collect['issues'].first['attachments']
    assert_equal %w[a.txt b.txt], attachments.map { |a| a['filename'] }, 'every page, only files stored in Asana'
    assert_equal %w[asana-1 asana-2], attachments.map { |a| a['file'] }
    assert_equal [{ 'parent' => 'A', 'opt_fields' => Asana::ATTACHMENT_FIELDS, 'limit' => 100 },
                  { 'parent' => 'A', 'opt_fields' => Asana::ATTACHMENT_FIELDS, 'limit' => 100, 'offset' => 'page1' }],
                 requests_to('/attachments').select { |q| q['parent'] == 'A' }
    order = @http.calls.select { |p| p == '/attachments' || p.start_with?('https://files.example/') }
    assert_equal ['/attachments', 'https://files.example/1', '/attachments', 'https://files.example/2'], order.first(4),
                 "a page's files are downloaded before the next page is listed (signed URLs expire)"
  end
end
