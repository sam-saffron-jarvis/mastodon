# frozen_string_literal: true

class BackupWorker
  include Sidekiq::Worker

  sidekiq_options queue: 'pull', backtrace: true, retry: 5, dead: false

  sidekiq_retries_exhausted do |msg|
    backup_id = msg['args'].first

    backup = Backup.find(backup_id)
    backup.destroy
  rescue Mastodon::Persistence::RecordNotFound
    true
  end

  def perform(backup_id)
    backup = Backup.find_by(id: backup_id)
    return true if backup&.user.nil?

    user = backup.user

    BackupService.new.call(backup)

    user.backups.where.not(id: backup.id).destroy_all
    UserMailer.backup_ready(user.id, backup.id).deliver_later
  end
end
