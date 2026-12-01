require File.expand_path('lib/redmine_greenboard/my_page_patch', __dir__)
require File.expand_path('lib/redmine_greenboard/view_helper', __dir__)
require File.expand_path('lib/redmine_greenboard/colors', __dir__)
require File.expand_path('lib/redmine_greenboard/hooks', __dir__)
require File.expand_path('lib/redmine_greenboard/locale_override', __dir__)
require File.expand_path('lib/redmine_greenboard/query_name_patch', __dir__)
require File.expand_path('lib/redmine_greenboard/gantt_patch', __dir__)
require File.expand_path('lib/redmine_greenboard/user_preference_patch', __dir__)
require File.expand_path('lib/redmine_greenboard/migration/quiet', __dir__)
require File.expand_path('lib/redmine_greenboard/changeset_key_patch', __dir__)
require File.expand_path('lib/redmine_greenboard/issue_keys', __dir__)

Redmine::Plugin.register :redmine_greenboard do
  name 'Greenboard'
  author 'nerosui'
  description 'Greenboard テーマ用のダッシュボードブロックと既定値を提供します。'
  version '0.5.0'
  requires_redmine version_or_higher: '6.0'

  # Administration → Plugins → Greenboard → Configure: status / tracker colours (RedmineGreenboard::Colors)
  settings default: { 'status_colors' => {}, 'tracker_colors' => {} }, partial: 'settings/greenboard'

  menu :admin_menu, :greenboard_migrations, { controller: 'greenboard_migrations', action: 'index' },
       caption: :gb_mig_menu, icon: 'import', html: { class: 'icon icon-import' }
end

# API keys / tokens typed into Administration → 移行 stay out of the request log
Rails.application.config.filter_parameters += [:api_key]

Redmine::MyPage.singleton_class.prepend(RedmineGreenboard::MyPagePatch)

unless UserPreference <= RedmineGreenboard::UserPreferencePatch
  UserPreference.prepend(RedmineGreenboard::UserPreferencePatch)
end

Query.prepend(RedmineGreenboard::QueryNamePatch) unless Query <= RedmineGreenboard::QueryNamePatch

unless Redmine::Helpers::Gantt <= RedmineGreenboard::GanttPatch
  Redmine::Helpers::Gantt.prepend(RedmineGreenboard::GanttPatch)
end

Issue.prepend(RedmineGreenboard::Migration::Quiet::IssuePatch) unless Issue <= RedmineGreenboard::Migration::Quiet::IssuePatch
Journal.prepend(RedmineGreenboard::Migration::Quiet::JournalPatch) unless Journal <= RedmineGreenboard::Migration::Quiet::JournalPatch
WikiContent.prepend(RedmineGreenboard::Migration::Quiet::WikiContentPatch) unless WikiContent <= RedmineGreenboard::Migration::Quiet::WikiContentPatch

Changeset.prepend(RedmineGreenboard::ChangesetKeyPatch) unless Changeset <= RedmineGreenboard::ChangesetKeyPatch

# Per-project issue numbers behind the "DEMO-5" keys (refs #75)
Issue.prepend(RedmineGreenboard::IssueKeys::IssuePatch) unless Issue <= RedmineGreenboard::IssueKeys::IssuePatch
Project.prepend(RedmineGreenboard::IssueKeys::ProjectPatch) unless Project <= RedmineGreenboard::IssueKeys::ProjectPatch

ActiveSupport.on_load(:action_view) do
  include RedmineGreenboard::ViewHelper
end
