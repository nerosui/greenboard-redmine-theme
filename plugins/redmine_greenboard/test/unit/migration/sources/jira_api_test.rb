# frozen_string_literal: true

require File.expand_path('../../../test_helper', File.dirname(__FILE__))

# Collecting through the REST API, with the HTTP answers stubbed
class GreenboardMigrationJiraApiTest < ActiveSupport::TestCase
  Migration = RedmineGreenboard::Migration

  def setup
    @run = GreenboardFakeRun.new
  end

  def teardown
    @run.destroy
  end

  def issue(key)
    { 'key' => key, 'fields' => { 'summary' => "Summary of #{key}", 'created' => '2026-11-01T00:00:00.000+0000' } }
  end

  def collect(worklog, second_worklog = worklog, comments: { 'comments' => [], 'total' => 0 })
    routes = {
      '/rest/api/3/project/SHOP' => { 'name' => 'Shop', 'versions' => [] },
      '/rest/api/3/search/jql' => { 'issues' => [issue('SHOP-1'), issue('SHOP-2')], 'isLast' => true },
      '/rest/api/3/issue/SHOP-1/comment' => comments,
      '/rest/api/3/issue/SHOP-2/comment' => { 'comments' => [], 'total' => 0 },
      '/rest/api/3/issue/SHOP-1/worklog' => worklog,
      '/rest/api/3/issue/SHOP-2/worklog' => second_worklog
    }
    @http = GreenboardFakeHttp.new(routes)
    source = Migration::Sources::Jira.new({ url: 'example.atlassian.net', email: 'a@example.com', api_key: 'k',
                                            project: 'shop' }, @run)
    source.instance_variable_set(:@http, @http)
    Time.use_zone('Tokyo') { source.collect }
  end

  def test_refused_work_logs_are_skipped_and_the_issues_kept
    [403, 404].each do |status|
      data = collect(Migration::Http::Error.new("HTTP #{status}", status))
      assert_equal %w[SHOP-1 SHOP-2], data['issues'].map { |i| i['key'] }
      assert data['issues'].all? { |i| i['time_entries'].empty? }
      assert_equal 1, @http.calls.count { |c| c.end_with?('/worklog') }, 'asked once, then work logs are off for the run'
      assert_includes @run.logs, "Jira: work logs not available (#{status})"
    end
  end

  def test_after_work_logs_came_back_a_refusal_skips_only_that_issue
    ok = { 'total' => 1, 'worklogs' => [{ 'author' => { 'accountId' => 'u1' }, 'started' => '2026-11-01T01:00:00.000+0000',
                                          'timeSpentSeconds' => 3600 }] }
    data = collect(ok, Migration::Http::Error.new('HTTP 404', 404))
    assert_equal [1, 0], data['issues'].map { |i| i['time_entries'].size }
    assert_includes @run.logs, 'SHOP-2: work logs skipped (404)'
  end

  def test_a_refusal_after_the_first_page_skips_only_that_issue
    list = (1..3).map do |n|
      { 'author' => { 'accountId' => 'u1' }, 'started' => "2026-11-0#{n}T01:00:00.000+0000", 'timeSpentSeconds' => 3600 }
    end
    first_page_only = lambda do |q|
      raise Migration::Http::Error.new('HTTP 403', 403) unless q['startAt'].zero?

      { 'worklogs' => list.first(2), 'startAt' => 0, 'total' => list.size }
    end
    data = collect(first_page_only, { 'total' => 1, 'worklogs' => [list.last] })
    assert_equal [0, 1], data['issues'].map { |i| i['time_entries'].size }, 'the next issue still gets its work logs'
    assert_includes @run.logs, 'SHOP-1: work logs skipped (403)'
    assert_not_includes @run.logs, 'Jira: work logs not available (403)'
  end

  def test_other_errors_still_fail_the_collection
    assert_raises(Migration::Http::Error) { collect(Migration::Http::Error.new('HTTP 500', 500)) }
  end

  def test_work_log_in_utc_with_plus_0000_is_the_admins_local_day
    worklog = {
      'total' => 1,
      'worklogs' => [{ 'author' => { 'accountId' => 'u1', 'displayName' => 'Taro' }, 'started' => '2026-10-31T23:30:00.000+0000',
                       'timeSpentSeconds' => 3600, 'created' => '2026-10-31T23:40:00.000+0000' }]
    }
    e = collect(worklog)['issues'].first['time_entries'].sole
    assert_equal '2026-11-01', e['spent_on'], '08:30 in Tokyo, not the UTC day before'
    assert_in_delta 1.0, e['hours']
  end

  # Pages of +per_page+ items out of +items+, chosen by the startAt the source asks for
  def start_at_pages(name, items, per_page)
    lambda do |q|
      start = q['startAt']
      { name => items[start, per_page] || [], 'startAt' => start, 'total' => items.size }
    end
  end

  def requests_to(path)
    @http.requests.select { |p, _| p == path }.map(&:last)
  end

  def test_comments_over_several_pages
    bodies = %w[first second third]
    list = bodies.each_with_index.map do |b, n|
      { 'author' => { 'accountId' => 'u1' }, 'created' => "2026-11-0#{n + 1}T00:00:00.000+0000", 'body' => b }
    end
    list.insert(1, { 'author' => { 'accountId' => 'u1' }, 'created' => '2026-11-01T12:00:00.000+0000', 'body' => ' ' })
    data = collect({ 'worklogs' => [], 'total' => 0 }, comments: start_at_pages('comments', list, 2))
    assert_equal bodies, data['issues'].first['comments'].map { |c| c['body'] }, 'every page, blank ones left out'
    assert_equal [{ 'startAt' => 0, 'maxResults' => 100, 'orderBy' => 'created' },
                  { 'startAt' => 2, 'maxResults' => 100, 'orderBy' => 'created' }],
                 requests_to('/rest/api/3/issue/SHOP-1/comment')
  end

  def test_work_logs_over_several_pages
    list = (1..5).map do |n|
      { 'author' => { 'accountId' => 'u1' }, 'started' => "2026-11-0#{n}T01:00:00.000+0000", 'timeSpentSeconds' => n * 3600 }
    end
    data = collect(start_at_pages('worklogs', list, 2), { 'worklogs' => [], 'total' => 0 })
    assert_equal [1.0, 2.0, 3.0, 4.0, 5.0], data['issues'].first['time_entries'].map { |e| e['hours'] }
    assert_equal [0, 2, 4], requests_to('/rest/api/3/issue/SHOP-1/worklog').map { |q| q['startAt'] }
    assert requests_to('/rest/api/3/issue/SHOP-1/worklog').all? { |q| q['maxResults'] == 1000 }
  end

  def test_an_empty_page_ends_the_paging_even_below_the_total
    page = { 'worklogs' => [], 'total' => 5 }
    collect(page)
    assert_equal 1, requests_to('/rest/api/3/issue/SHOP-1/worklog').size
  end
end
