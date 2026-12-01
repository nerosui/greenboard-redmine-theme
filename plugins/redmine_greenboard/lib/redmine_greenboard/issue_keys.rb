# frozen_string_literal: true

module RedmineGreenboard
  # Backlog-style issue keys with per-project numbers (refs #75): the first issue of project
  # "demo" is DEMO-1, the next DEMO-2, whatever Redmine's global issue ids are. The numbers live
  # in greenboard_issue_numbers (GreenboardIssueNumber); URLs, "#123" in text, the REST API and
  # mails keep Redmine's own ids.
  module IssueKeys
    # "DEMO-5", "MY-PROJECT-5", "2024WEB-5": everything up to the last "-<digits>" is the project
    # identifier (Redmine allows identifiers that start with a digit)
    KEY_RE = /\A([A-Za-z0-9][A-Za-z0-9_-]*?)-(\d+)\z/

    # The largest number the integer column holds; a larger requested number is ignored
    MAX_NUMBER = 2_147_483_647

    module_function

    # Gives +issue+ its number in the project it is in now. A number it already had there (it
    # was moved away and back) is reused; otherwise +requested+ when that number is still free in
    # the project, else one more than the highest number the project ever handed out.
    def assign(issue, requested = nil)
      return unless issue&.id && issue.project_id
      # the plugin's migration has not run yet (an upgrade): leave numbering to its backfill
      return unless GreenboardIssueNumber.table_exists?

      attempts = 0
      begin
        GreenboardIssueNumber.transaction(requires_new: true) do
          # one number at a time per project: a locking read also sees rows committed after this
          # transaction's snapshot (MySQL's REPEATABLE READ), so a retry does not pick the same number
          Project.where(id: issue.project_id).lock.pluck(:id)
          rows = GreenboardIssueNumber.where(issue_id: issue.id)
          rows.where(current: true).where.not(project_id: issue.project_id).update_all(current: false)
          here = rows.find_by(project_id: issue.project_id)
          if here
            here.update_columns(current: true) unless here.current
          else
            GreenboardIssueNumber.create!(project_id: issue.project_id, issue_id: issue.id,
                                          number: free_number(issue.project_id, requested), current: true)
          end
        end
      rescue ActiveRecord::RecordNotUnique, ActiveRecord::Deadlocked
        # another request took the same number at the same moment
        attempts += 1
        retry if attempts < 5
        raise
      end
    end

    def free_number(project_id, requested)
      in_project = GreenboardIssueNumber.where(project_id: project_id)
      requested = requested.to_i
      if requested.positive? && requested <= MAX_NUMBER && !in_project.where(number: requested).lock.exists?
        return requested
      end

      (in_project.lock.order(number: :desc).limit(1).pluck(:number).first || 0) + 1
    end

    # The issue's number in its current project, or nil when it has none
    def number(issue)
      return nil unless issue&.id

      GreenboardIssueNumber.where(issue_id: issue.id, project_id: issue.project_id, current: true).pick(:number)
    end

    # "DEMO-5"; "#123" for an issue without a number (or without a project)
    def key(issue)
      ident = issue&.project&.identifier
      n = number(issue)
      ident.blank? || n.nil? ? "##{issue&.id}" : "#{ident.upcase}-#{n}"
    end

    # { issue id => "DEMO-5" } for the given ids, in one query; ids without a number are left out
    def keys_for(ids)
      ids = Array(ids).map(&:to_i).select(&:positive?).uniq
      return {} if ids.empty?

      GreenboardIssueNumber.joins(:project)
                           .joins('INNER JOIN issues ON issues.id = greenboard_issue_numbers.issue_id ' \
                                  'AND issues.project_id = greenboard_issue_numbers.project_id')
                           .where(issue_id: ids, current: true)
                           .pluck(:issue_id, "#{Project.table_name}.identifier", :number)
                           .to_h { |id, ident, n| [id, "#{ident.upcase}-#{n}"] }
    end

    # The id of the issue that "DEMO-5" names (an old key from before a move counts too), or nil.
    # Visibility is the caller's job.
    def issue_id_for(key)
      m = KEY_RE.match(key.to_s.strip)
      return nil unless m

      issue_id_in(m[1], m[2].to_i)
    end

    def issue_id_in(identifier, number)
      project = Project.find_by(identifier: identifier.to_s.downcase)
      return nil unless project

      id = GreenboardIssueNumber.where(project_id: project.id, number: number).pick(:issue_id)
      id && Issue.where(id: id).exists? ? id : nil
    end

    # Issue callbacks: a number on create, a new one in the target project on a move
    module IssuePatch
      def self.prepended(base)
        base.after_create :gb_assign_number
        base.after_update :gb_assign_number, if: :saved_change_to_project_id?
      end

      # The number an import would like this issue to have (the 12 of the source's "PRJ-12")
      attr_accessor :gb_requested_number

      private

      def gb_assign_number
        IssueKeys.assign(self, gb_requested_number)
      end
    end

    # Rows of a deleted project go with it
    module ProjectPatch
      def self.prepended(base)
        base.after_destroy :gb_delete_issue_numbers
      end

      private

      def gb_delete_issue_numbers
        GreenboardIssueNumber.where(project_id: id).delete_all
      end
    end
  end
end
