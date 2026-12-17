# frozen_string_literal: true

class Settings::ExportsController < Settings::BaseController
  include Authorization
  include Redisable
  include Lockable

  skip_before_action :check_self_destruct!
  skip_before_action :require_functional!

  def show
    @export_summary = ExportSummary.new(current_account)
    @backups = Backup.list_for_user(current_user.id)
  end

  def create
    backup = nil

    with_redis_lock("backup:#{current_user.id}") do
      authorize :backup, :create?
      backup = Backup.create!(user_id: current_user.id)
    end

    BackupWorker.perform_async(backup.id)

    redirect_to settings_export_path
  end
end
