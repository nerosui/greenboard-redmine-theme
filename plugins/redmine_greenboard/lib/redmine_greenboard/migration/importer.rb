# frozen_string_literal: true

module RedmineGreenboard
  module Migration
    # Writes a run's normalized issues into a Redmine project, following the mapping the
    # admin confirmed. No e-mail is sent; original dates are kept.
    class Importer
      KEY_FIELD_NAME = '移行元キー'

      def initialize(run)
        @run = run
        @m = run['mapping'] || {}
        @opt = @m['options'] || {}
        @project = Project.find(@m['project_id'])
        @admin = User.find(run['user_id'])
        @versions = {}
        @categories = {}
        @counts = Hash.new(0)
      end

      def call
        Quiet.run { import_all }
      end

      private

      def import_all
        User.current = @admin
        issues = Array(@run.data['issues'])
        enable_trackers
        key_field = @opt['record_key'] ? key_custom_field : nil
        done_keys = key_field ? existing_keys(key_field) : Set.new
        created = {}
        by_subject = {}

        issues.each_with_index do |src, n|
          @run.progress(n, issues.size)
          if src['key'].present? && done_keys.include?(src['key'])
            @counts['skipped'] += 1
            next
          end
          issue = create_issue(src, key_field)
          next unless issue

          (@created ||= []) << [issue, src]
          if src['key'].present?
            created[src['key']] = issue
            done_keys << src['key']
          end
          by_subject[src['subject']] ||= issue
          src['comments'].each { |c| add_comment(issue, src, c) }
          src['attachments'].each { |a| add_attachment(issue, src, a) }
          Array(src['time_entries']).each { |t| add_time_entry(issue, src, t) } if time_activity
        rescue Run::Aborted
          raise
        rescue StandardError => e
          @counts['failed'] += 1
          @run.log("#{src['key'] || src['subject']}: #{e.class} #{e.message}")
        end

        link_parents(created, by_subject)
        link_relations(key_field ? keyed_issues(key_field).merge(created) : created, by_subject) if @opt['import_relations']
        restore_dates
        import_wiki(Array(@run.data['wiki_pages'])) if @opt['import_wiki']
        import_files(Array(@run.data['files'])) if @opt['import_files']
        @run.progress(issues.size, issues.size)
        @counts.to_h
      end

      def enable_module(name)
        return if @project.module_enabled?(name)

        @project.enabled_module_names = @project.enabled_module_names | [name]
      end

      # --- time entries ---

      def time_activity
        return @time_activity if defined?(@time_activity)

        @time_activity =
          if @opt['import_time']
            enable_module('time_tracking')
            id = @opt['activity_id'].to_i
            # a project may override (or switch off) a shared activity with its own copy
            @project.activities.detect { |a| a.id == id || a.parent_id == id } || @project.activities.first
          end
        @run.log('time entries skipped: no time tracking activity') if @opt['import_time'] && @time_activity.nil?
        @time_activity
      end

      def add_time_entry(issue, src, t)
        user = user_for(t['user'])
        comment = t['comment'].to_s
        unless user || t['user'].nil?
          who = t['user']['name'] || t['user']['login'] || t['user']['email']
          comment = "元の記録者: #{who}#{comment.empty? ? '' : " — #{comment}"}"
        end
        user ||= issue.assigned_to.is_a?(User) && issue.assigned_to || @admin
        # author = user: Redmine only checks membership when someone logs time for another
        entry = TimeEntry.new(project: @project, issue: issue, user: user, author: user, activity: time_activity,
                              hours: t['hours'], spent_on: t['spent_on'], comments: comment[0, 1024])
        unless entry.save
          # e.g. logging on a closed issue, a daily maximum or a future date — the source allowed it
          @run.log("#{src['key'] || issue.subject}: time entry #{t['spent_on']} #{entry.errors.full_messages.join(', ')} — saved without validation")
          entry.save(validate: false) or return
        end
        TimeEntry.where(id: entry.id).update_all(created_on: t['created_on'], updated_on: t['created_on']) if t['created_on']
        @counts['time_entries'] += 1
      rescue ActiveRecord::ActiveRecordError => e
        @run.log("#{src['key'] || issue.subject}: time entry skipped (#{e.message})")
      end

      # --- relations ---

      # key -> issue for issues an earlier run brought into this project
      def keyed_issues(cf)
        ids = CustomValue.where(custom_field_id: cf.id, customized_type: 'Issue', customized_id: @project.issues.select(:id))
                         .where.not(value: [nil, '']).pluck(:value, :customized_id).to_h
        found = Issue.where(id: ids.values).index_by(&:id)
        ids.transform_values { |id| found[id] }.compact
      end

      def link_relations(by_key, by_subject)
        Array(@created).each do |issue, src|
          @run.heartbeat
          Array(src['relations']).each do |r|
            other = by_key[r['key']] if r['key']
            other ||= by_subject[r['subject']] if r['subject']
            next unless other && other.id != issue.id

            add_relation(issue, other, r['type'], src)
          end
        end
      end

      REVERSE = { 'blocked' => 'blocks', 'duplicated' => 'duplicates', 'copied_from' => 'copied_to' }.freeze

      def add_relation(issue, other, type, src)
        from, to = REVERSE.key?(type) ? [other, issue] : [issue, other]
        type = REVERSE.fetch(type, type)
        # both ends usually report the link; one relation per pair is enough
        return if IssueRelation.where(issue_from_id: [from.id, to.id], issue_to_id: [from.id, to.id]).exists?

        # fresh copies: an issue without a current journal writes no "relation added" history
        rel = IssueRelation.new(issue_from: Issue.find(from.id), issue_to: Issue.find(to.id), relation_type: type)
        if rel.save
          @counts['relations'] += 1
        else
          @run.log("#{src['key'] || issue.subject}: relation to ##{other.id} skipped (#{rel.errors.full_messages.join(', ')})")
        end
      end

      # --- wiki ---

      def import_wiki(pages)
        return if pages.empty?

        enable_module('wiki')
        wiki = @project.wiki || Wiki.create!(project: @project, start_page: 'Wiki')
        fresh = wiki.pages.empty?
        titles = {}
        # parents first, so children can point at them
        pages.sort_by { |p| p['path'].to_s.count('/') }.each do |src|
          @run.heartbeat
          page = create_wiki_page(wiki, src, titles)
          titles[src['path'] || src['title']] = page if page
        end
        start = titles['Home'] || titles['home'] || titles.values.first
        wiki.update_column(:start_page, start.title) if fresh && start
      end

      # The page's own name, or its whole path when another page of this run took the name.
      # A name that existed before the run means an earlier run brought it: skip.
      def wiki_title(wiki, src)
        @wiki_made ||= Set.new
        clean = ->(s) { Wiki.titleize(s.to_s.gsub(%r{[,./?;|:\s]+}, '_'))[0, 200] }
        base = clean.(src['title']).presence || 'Page'
        return base unless wiki.find_page(base, with_redirect: false)
        return nil unless @wiki_made.include?(base)

        path = clean.(src['path'])
        path.present? && !wiki.find_page(path, with_redirect: false) ? path : nil
      end

      def create_wiki_page(wiki, src, titles)
        title = wiki_title(wiki, src)
        unless title
          @counts['wiki_skipped'] += 1
          @run.log("wiki #{src['path']}: a page with this title exists, skipped")
          return nil
        end
        author = user_for(src['author'])
        text = body_with_origin(src['text'].to_s.strip.empty? ? '（本文なし）' : src['text'].to_s, src['author'], author, '元の作成者')
        page = WikiPage.new(wiki: wiki, title: title, parent: titles[src['parent_title']])
        content = WikiContent.new(page: page, author: author || @admin, text: text, comments: '移行')
        # has_one :content does not autosave: save both or neither
        WikiPage.transaction do
          page.save!
          content.page = page
          content.save!
        end
        @wiki_made << title
        add_container_files(page, src['attachments'], "wiki #{src['path']}")
        if src['created_on'] || src['updated_on']
          created = src['created_on'] || src['updated_on']
          updated = src['updated_on'] || created
          WikiPage.where(id: page.id).update_all(created_on: created)
          WikiContent.where(id: content.id).update_all(updated_on: updated)
          WikiContentVersion.where(wiki_content_id: content.id).update_all(updated_on: updated)
        end
        @counts['wiki_pages'] += 1
        page
      rescue ActiveRecord::ActiveRecordError => e
        @run.log("wiki #{src['path']}: skipped (#{e.message})")
        nil
      end

      # --- files ---

      def import_files(files)
        return if files.empty?

        enable_module('files')
        existing = @project.attachments.pluck(:filename, :filesize).to_set
        files.each do |f|
          @run.heartbeat
          path = File.join(@run.files_dir, File.basename(f['file'].to_s))
          next unless File.file?(path)

          if existing.include?([stored_name(f['filename']), File.size(path)])
            @counts['files_skipped'] += 1
            next
          end
          att = save_file(@project, f, path, "file #{f['dir']}#{f['filename']}") or next
          att.update_column(:description, f['dir'].to_s.sub(%r{\A/}, '').sub(%r{/\z}, '')[0, 255]) if f['dir'].present? && f['dir'] != '/'
          @counts['files'] += 1
        end
      end

      # the name Redmine will store (it replaces characters such as ':' and '*')
      def stored_name(name)
        a = Attachment.new
        a.filename = name.to_s
        a.filename
      end

      def add_container_files(container, list, where)
        Array(list).each do |a|
          path = File.join(@run.files_dir, File.basename(a['file'].to_s))
          next unless a['file'].present? && File.file?(path)

          @counts['attachments'] += 1 if save_file(container, a, path, where)
        end
      end

      def save_file(container, a, path, where)
        File.open(path, 'rb') do |io|
          att = Attachment.new(container: container, file: io, author: user_for(a['author']) || @admin)
          att.filename = a['filename'].presence || File.basename(path)
          att.content_type = Redmine::MimeType.of(att.filename).to_s
          att.save!
          att
        end.tap { |att| restore_created_on(att, a['created_on'], where) }
      rescue ActiveRecord::RecordInvalid => e
        @run.log("#{where}: #{a['filename']} skipped (#{e.record.errors.full_messages.join(', ')})")
        nil
      rescue ActiveRecord::ActiveRecordError, SystemCallError, IOError => e
        # one unreadable file must not stop the wiki and file import after it
        @run.log("#{where}: #{a['filename']} skipped (#{e.class} #{e.message})")
        nil
      end

      # the attachment is already saved: a failure here must not report it as skipped
      def restore_created_on(att, created_on, where)
        att.update_column(:created_on, created_on) if created_on
      rescue ActiveRecord::ActiveRecordError => e
        @run.log("#{where}: #{att.filename} original date not kept (#{e.class} #{e.message})")
      end

      def mapped(kind, value)
        id = @m.dig(kind, value.to_s)
        id.presence&.to_i
      end

      def user_for(person)
        key = Mapper.person_key(person)
        id = key && @m.dig('user', key).presence
        id && User.find_by(id: id)
      end

      def enable_trackers
        ids = (@m['tracker'] || {}).values.map(&:to_i).uniq
        missing = Tracker.where(id: ids).to_a - @project.trackers.to_a
        @project.trackers << missing if missing.any?
      end

      def key_custom_field
        cf = IssueCustomField.find_by(name: KEY_FIELD_NAME)
        unless cf
          cf = IssueCustomField.create!(name: KEY_FIELD_NAME, field_format: 'string', is_for_all: false,
                                        searchable: true, is_filter: true, visible: true, editable: false,
                                        description: 'Greenboard の移行機能が、移行元の課題キーを記録します。')
          cf.trackers = Tracker.all.to_a
        end
        cf.trackers << (Tracker.all.to_a - cf.trackers.to_a)
        cf.projects << @project unless cf.is_for_all? || cf.projects.include?(@project)
        cf
      end

      def existing_keys(cf)
        CustomValue.where(custom_field_id: cf.id, customized_type: 'Issue',
                          customized_id: @project.issues.select(:id)).pluck(:value).compact.to_set
      end

      def version(name)
        return nil if name.blank? || !@opt['create_versions']

        @versions[name] ||= @project.shared_versions.find { |v| v.name == name } || begin
          meta = Array(@run.data['milestones']).find { |x| x['name'] == name } || {}
          v = @project.versions.create!(name: name.to_s[0, 60], description: meta['description'].to_s[0, 255],
                                        effective_date: meta['due_date'], sharing: 'none')
          @counts['versions'] += 1
          v
        end
      end

      def category(name)
        return nil if name.blank? || !@opt['create_categories']

        @categories[name] ||= @project.issue_categories.find_by(name: name.to_s[0, 60]) ||
                              @project.issue_categories.create!(name: name.to_s[0, 60]).tap { @counts['categories'] += 1 }
      end

      def assignee(person)
        u = user_for(person)
        return nil unless u
        return u if @project.assignable_users.include?(u)

        role = @opt['member_role_id'].present? && Role.find_by(id: @opt['member_role_id'])
        if role
          Member.create!(project: @project, principal: u, role_ids: [role.id])
          @project.reload
          @counts['members'] += 1
          return u if @project.assignable_users.include?(u)
        end
        @run.log("#{u.name}: not assignable in #{@project.identifier}, left unassigned")
        nil
      end

      def body_with_origin(text, person, mapped_user, label)
        return text.to_s if mapped_user || person.nil?

        who = person['name'] || person['login'] || person['email']
        "*#{label}: #{who}*\n\n#{text}"
      end

      def create_issue(src, key_field)
        tracker = Tracker.find_by(id: mapped('tracker', src['type'])) || @project.trackers.first || Tracker.first
        author = user_for(src['author'])
        description = body_with_origin(src['description'], src['author'], author, '元の作成者')
        if @opt['append_source'] && src['url'].present?
          description = "#{description}\n\n---\n移行元: [#{src['key'] || src['url']}](#{src['url']})".lstrip
        end
        start_date = src['start_date']
        due_date = src['due_date']
        start_date = nil if start_date && due_date && start_date > due_date

        issue = Issue.new(project: @project, tracker: tracker, author: author || @admin)
        issue.subject = src['subject'].to_s.gsub(/\s+/, ' ').strip[0, 255]
        issue.description = description
        issue.priority = IssuePriority.find_by(id: mapped('priority', src['priority'])) || IssuePriority.default
        issue.assigned_to = assignee(src['assignee'])
        issue.start_date = start_date
        issue.due_date = due_date
        issue.estimated_hours = src['estimated_hours']
        issue.fixed_version = version(src['milestone'])
        issue.category = category(src['category'])
        issue.custom_field_values = { key_field.id.to_s => src['key'] } if key_field && src['key'].present?
        issue.notify = false
        # keep the source's number when it is free here: Backlog's PRJ-12 or GitLab's #12 becomes DEMO-12 (refs #75)
        issue.gb_requested_number = src['key'].to_s[/(?:-|\A#)(\d+)\z/, 1]&.to_i
        unless issue.save
          @run.log("#{src['key'] || issue.subject}: #{issue.errors.full_messages.join(', ')} — saved without validation")
          issue.save(validate: false) or raise ActiveRecord::RecordInvalid, issue
        end
        apply_status(issue, src)
        @counts['issues'] += 1
        issue
      end

      def apply_status(issue, src)
        status = IssueStatus.find_by(id: mapped('status', src['status']))
        if src['closed'] && @opt['force_closed'] && !status&.is_closed?
          status = IssueStatus.sorted.find { |s| s.is_closed? && s.name == '完了' } || IssueStatus.sorted.find(&:is_closed?)
        end
        return unless status && status.id != issue.status_id

        closed_on = status.is_closed? ? (src['closed_on'] || src['updated_on'] || Time.now.utc.iso8601) : nil
        # update_all: update_columns adds the stale lock_version to its WHERE and would match nothing
        Issue.where(id: issue.id).update_all(status_id: status.id, closed_on: closed_on)
      end

      def add_comment(issue, src, c)
        user = user_for(c['author'])
        notes = body_with_origin(c['body'], c['author'], user, '元の投稿者')
        return if notes.strip.empty?

        j = Journal.new(journalized: issue, user: user || @admin, notes: notes)
        j.created_on = c['created_on'] if c['created_on']
        j.notify = false
        j.save!
        @counts['comments'] += 1
      rescue ActiveRecord::RecordInvalid => e
        @run.log("#{src['key'] || issue.subject}: comment skipped (#{e.record.errors.full_messages.join(', ')})")
      end

      def add_attachment(issue, src, a)
        path = File.join(@run.files_dir, File.basename(a['file'].to_s))
        return unless a['file'].present? && File.file?(path)

        File.open(path, 'rb') do |io|
          att = Attachment.new(container: issue, file: io, author: user_for(a['author']) || @admin)
          att.filename = a['filename'].presence || File.basename(path)
          att.content_type = Redmine::MimeType.of(att.filename).to_s
          att.save!
          att.update_column(:created_on, a['created_on']) if a['created_on']
        end
        @counts['attachments'] += 1
      rescue ActiveRecord::RecordInvalid => e
        # e.g. larger than Redmine's maximum attachment size, or a blocked extension
        @run.log("#{src['key'] || issue.subject}: attachment #{a['filename']} skipped (#{e.record.errors.full_messages.join(', ')})")
      end

      def link_parents(created, by_subject)
        Array(@created).each do |issue, src|
          @run.heartbeat
          parent = created[src['parent_key']] if src['parent_key'].present?
          parent ||= by_subject[src['parent_subject']] if src['parent_subject'].present?
          next unless parent && parent != issue

          issue.reload
          if parent.reload.self_and_ancestors.include?(issue)
            @run.log("#{src['key'] || issue.subject}: parent not set (would make a loop)")
            next
          end
          issue.parent_issue_id = parent.id
          issue.notify = false
          issue.save(validate: false)
        rescue Run::Aborted
          raise
        rescue StandardError => e
          @run.log("#{src['key']}: parent not set (#{e.message})")
        end
      end

      def restore_dates
        Array(@created).each do |issue, src|
          @run.heartbeat
          cols = {}
          cols[:created_on] = src['created_on'] if src['created_on']
          cols[:updated_on] = src['updated_on'] || src['created_on'] if src['updated_on'] || src['created_on']
          Issue.where(id: issue.id).update_all(cols) if cols.any?
        end
      end
    end
  end
end
