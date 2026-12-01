# frozen_string_literal: true

# A per-project issue number: the 5 in "DEMO-5" (refs #75). See RedmineGreenboard::IssueKeys.
class GreenboardIssueNumber < ApplicationRecord
  self.table_name = 'greenboard_issue_numbers'

  belongs_to :issue, optional: true
  belongs_to :project, optional: true
end
