# frozen_string_literal: true

Rails.application.config.after_initialize do
  HomeTimelineDatabase.configure(ActiveRecord::Base.configurations, Rails.application.config.qsql, replica: DatabaseHelper.replica_enabled?)
end
