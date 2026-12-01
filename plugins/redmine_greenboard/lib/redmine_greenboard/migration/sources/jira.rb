# frozen_string_literal: true

module RedmineGreenboard
  module Migration
    module Sources
      # Jira Cloud: "Export CSV (all fields)", or REST API v3 (email + API token).
      class Jira
        H = {
          key: ['Issue key', 'Key'],
          id: ['Issue id'],
          subject: ['Summary'],
          description: ['Description'],
          type: ['Issue Type', 'Work type', 'Issuetype'],
          status: ['Status'],
          status_category: ['Status Category'],
          priority: ['Priority'],
          assignee: ['Assignee'],
          assignee_id: ['Assignee Id'],
          reporter: ['Reporter', 'Creator'],
          reporter_id: ['Reporter Id'],
          created: ['Created'],
          updated: ['Updated'],
          resolved: ['Resolved', 'Resolution date'],
          due: ['Due Date', 'Due date'],
          start: ['Start date', 'Start Date'],
          estimate: ['Original Estimate', 'Original estimate'],
          fix_version: ['Fix Version/s', 'Fix versions', 'Fix Version'],
          component: ['Component/s', 'Components', 'Component'],
          labels: ['Labels'],
          parent: ['Parent', 'Parent id'],
          parent_key: ['Parent key'],
          comment: ['Comment', 'Comment Body'],
          log_work: ['Log Work', 'Worklog'],
          time_spent: ['Time Spent', 'Time spent']
        }.freeze

        LINK_COLUMN = /\A(inward|outward)issuelink/

        # Jira link types by name -> Redmine relation, seen from the issue holding the link.
        # "A clones B": A is the copy (copied_from B).
        def self.link_relation(type_name, outward, key)
          type =
            case type_name.to_s.downcase
            when /block/ then outward ? 'blocks' : 'blocked'
            when /duplicat/ then outward ? 'duplicates' : 'duplicated'
            when /clon/ then outward ? 'copied_from' : 'copied_to'
            else 'relates'
            end
          Base.relation(type, key: key)
        end

        def self.from_csv(table)
          raise Table::Error, 'missing Summary column' unless table.has?(H[:subject])

          id_to_key = table.rows.to_h { |r| [table.value(r, H[:id]), table.value(r, H[:key])] }
          links = table.columns_matching(LINK_COLUMN).map do |i|
            h = table.headers[i]
            [i, h.match?(/\Aoutward/i), h[/\((.+)\)\s*\z/, 1].to_s]
          end
          issues = table.rows.map do |row|
            parent = table.value(row, H[:parent_key]) || id_to_key[table.value(row, H[:parent])] || table.value(row, H[:parent])
            resolved = Base.time(table.value(row, H[:resolved]))
            labels = table.values(row, H[:labels]).flat_map { |l| Base.list(l, ' ') }
            Base.issue(
              'key' => table.value(row, H[:key]),
              'subject' => table.value(row, H[:subject]),
              'description' => table.raw(row, H[:description]),
              'type' => table.value(row, H[:type]),
              'status' => table.value(row, H[:status]),
              'closed' => table.value(row, H[:status_category]).to_s.casecmp?('done') || !resolved.nil?,
              'priority' => table.value(row, H[:priority]),
              'assignee' => Base.person(name: table.value(row, H[:assignee]), login: table.value(row, H[:assignee_id])),
              'author' => Base.person(name: table.value(row, H[:reporter]), login: table.value(row, H[:reporter_id])),
              'start_date' => Base.date(table.value(row, H[:start])),
              'due_date' => Base.date(table.value(row, H[:due])),
              'estimated_hours' => Base.seconds_to_hours(table.value(row, H[:estimate])),
              'milestone' => table.values(row, H[:fix_version]).first,
              'category' => table.values(row, H[:component]).first || labels.first,
              'labels' => labels,
              'parent_key' => parent,
              'created_on' => Base.time(table.value(row, H[:created])),
              'updated_on' => Base.time(table.value(row, H[:updated])),
              'closed_on' => resolved,
              'comments' => table.values(row, H[:comment]).filter_map { |c| csv_comment(c) },
              'time_entries' => csv_worklogs(table, row),
              'relations' => links.filter_map do |i, outward, type|
                v = row[i].to_s.strip
                v.empty? ? nil : link_relation(type, outward, id_to_key[v] || v)
              end
            )
          end
          { 'source' => 'jira', 'issues' => issues.reject { |i| i['subject'].blank? } }
        end

        # "comment;29/Nov/26 10:15 AM;<accountId or name>;<seconds>" per "Log Work" column — the
        # comment may itself contain ';'. Without them, "Time Spent" becomes one entry.
        def self.csv_worklogs(table, row)
          logs = table.values(row, H[:log_work]).filter_map do |cell|
            *comment, started, author, seconds = cell.split(';')
            next if seconds.nil?

            Base.time_entry(user: Base.person(login: author), spent_on: started, hours: Base.seconds_to_hours(seconds),
                            comment: comment.join(';'), created_on: Base.time(started))
          end
          return logs if logs.any?

          spent = Base.seconds_to_hours(table.value(row, H[:time_spent]))
          date = table.value(row, H[:resolved]) || table.value(row, H[:updated])
          [spent && Base.time_entry(user: Base.person(name: table.value(row, H[:assignee]), login: table.value(row, H[:assignee_id])),
                                    spent_on: date, hours: spent, comment: 'Jira の作業時間（合計）')].compact
        end

        # "29/Nov/26 10:15 AM;<accountId or name>;body" — the body may itself contain ';'
        def self.csv_comment(cell)
          date, author, body = cell.to_s.split(';', 3)
          created = Base.time(date)
          return { 'body' => cell.to_s.strip } if created.nil? || body.nil?
          return nil if body.strip.empty?

          { 'author' => Base.person(login: author), 'created_on' => created, 'body' => body.strip }
        end

        # --- REST API v3 ---

        FIELDS = %w[
          summary description issuetype status priority assignee reporter created updated duedate
          resolutiondate labels fixVersions components parent attachment timeoriginalestimate comment issuelinks
        ].freeze

        def initialize(params, run)
          host = params[:url].to_s.strip.sub(%r{\Ahttps?://}, '').sub(%r{/.*\z}, '')
          token = ["#{params[:email].to_s.strip}:#{params[:api_key].to_s.strip}"].pack('m0')
          @http = Http.new("https://#{host}", headers: { 'Authorization' => "Basic #{token}" })
          @project_key = params[:project].to_s.strip.upcase
          @web = "https://#{host}"
          @run = run
        end

        def collect
          project = @http.get_json("/rest/api/3/project/#{URI.encode_www_form_component(@project_key)}")
          milestones = Array(project['versions']).map do |v|
            { 'name' => v['name'], 'description' => v['description'], 'due_date' => Base.date(v['releaseDate']),
              'closed' => v['released'] || v['archived'] ? true : false }
          end

          raw = []
          token = nil
          loop do
            body = { 'jql' => %(project = "#{@project_key}" ORDER BY created ASC), 'maxResults' => 100, 'fields' => FIELDS }
            body['nextPageToken'] = token if token
            page = @http.post_json('/rest/api/3/search/jql', body)
            raw.concat(Array(page['issues']))
            @run.log("Jira: #{raw.size} issues")
            token = page['nextPageToken']
            break if token.nil? || page['isLast']
          end

          issues = raw.each_with_index.map do |i, n|
            @run.progress(n, raw.size)
            issue(i)
          end
          { 'source' => 'jira', 'project' => project['name'], 'issues' => issues, 'milestones' => milestones }
        end

        private

        def issue(raw)
          f = raw['fields'] || {}
          attachments = attachments(raw['key'], f['attachment'])
          media = attachments.to_h { |a| [a['jira_id'].to_s, a['filename']] }
          labels = Array(f['labels'])
          Base.issue(
            'key' => raw['key'], 'subject' => f['summary'],
            'description' => Adf.to_markdown(f['description'], media),
            'type' => f.dig('issuetype', 'name'), 'status' => f.dig('status', 'name'),
            'closed' => f.dig('status', 'statusCategory', 'key') == 'done',
            'priority' => f.dig('priority', 'name'),
            'assignee' => api_person(f['assignee']), 'author' => api_person(f['reporter']),
            'due_date' => Base.date(f['duedate']),
            'estimated_hours' => Base.seconds_to_hours(f['timeoriginalestimate']),
            'milestone' => Array(f['fixVersions']).first&.dig('name'),
            'category' => Array(f['components']).first&.dig('name') || labels.first,
            'labels' => labels,
            'parent_key' => f.dig('parent', 'key'),
            'created_on' => Base.time(f['created']), 'updated_on' => Base.time(f['updated']),
            'closed_on' => Base.time(f['resolutiondate']),
            'url' => "#{@web}/browse/#{raw['key']}",
            'comments' => comments(raw['key'], media),
            'attachments' => attachments.map { |a| a.except('jira_id') },
            'time_entries' => worklogs(raw['key']),
            'relations' => Array(f['issuelinks']).filter_map do |l|
              other = l['outwardIssue'] || l['inwardIssue']
              other && self.class.link_relation(l.dig('type', 'name'), l.key?('outwardIssue'), other['key'])
            end
          )
        end

        # Time tracking switched off (or no permission to see work logs) answers 403/404: a refusal
        # before any work log page came back turns them off for the run; after that (a later issue,
        # or a later page of the same issue), a refusal skips only that issue's work logs.
        def worklogs(key)
          return [] if @no_worklogs

          all = start_at_pages("/rest/api/3/issue/#{key}/worklog", 'worklogs', 'maxResults' => 1000) { @worklogs_ok = true }
          all.filter_map do |w|
            Base.time_entry(user: api_person(w['author']), spent_on: w['started'],
                            hours: Base.seconds_to_hours(w['timeSpentSeconds']), comment: Adf.to_markdown(w['comment']),
                            created_on: Base.time(w['created']))
          end
        rescue Http::Error => e
          raise unless [403, 404].include?(e.status)

          if @worklogs_ok
            @run.log("#{key}: work logs skipped (#{e.status})")
          else
            @no_worklogs = true
            @run.log("Jira: work logs not available (#{e.status})")
          end
          []
        end

        # every page of an issue's comments or work logs: +startAt+ moves past what came back,
        # until a page is empty or +total+ is reached. (The issue search pages by nextPageToken.)
        # The block, if given, runs once the first page has come back.
        def start_at_pages(path, key, params)
          all = []
          start = 0
          loop do
            page = @http.get_json(path, params.merge('startAt' => start))
            yield if block_given? && start.zero?
            list = Array(page[key])
            all.concat(list)
            start += list.size
            break if list.empty? || start >= page['total'].to_i
          end
          all
        end

        def api_person(u)
          return nil unless u

          Base.person(name: u['displayName'], email: u['emailAddress'], login: u['accountId'])
        end

        def comments(key, media)
          all = start_at_pages("/rest/api/3/issue/#{key}/comment", 'comments', 'maxResults' => 100, 'orderBy' => 'created')
          all.filter_map do |c|
            body = Adf.to_markdown(c['body'], media)
            next if body.strip.empty?

            { 'author' => api_person(c['author']), 'created_on' => Base.time(c['created']), 'body' => body }
          end
        end

        def attachments(key, list)
          Array(list).filter_map do |a|
            file = "jira-#{a['id']}"
            @http.download("/rest/api/3/attachment/content/#{a['id']}", File.join(@run.files_dir, file))
            { 'jira_id' => a['id'], 'filename' => a['filename'], 'file' => file, 'author' => api_person(a['author']),
              'created_on' => Base.time(a['created']) }
          rescue Http::Error => e
            @run.log("#{key}: attachment #{a['filename']} skipped (#{e.message})")
            nil
          end
        end
      end
    end
  end
end
