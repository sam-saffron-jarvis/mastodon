# frozen_string_literal: true

# Authorization belongs to the controller. An admin change and its audit entry
# commit together; a failed save or rollback must never reach the live feed.
class Announcements::Manage
  def initialize(record, actor_id:)
    @record = record
    @actor_id = actor_id
  end

  def create
    change(:create) { @record.save }
  end

  def edit(params)
    change(:update) { @record.edit(params) }
  end

  def publish!
    change(:update) { @record.publish! }
  end

  def unpublish!
    change(:update, retract: true) { @record.unpublish! }
  end

  def destroy!
    change(:destroy, retract: @record.published?) { @record.destroy! }
  end

  private

  def change(action, retract: false)
    Qsql.source.transaction(connection_owner: ApplicationRecord) do |_db, tx|
      next false unless yield

      Admin::ActionLog.create!(account_id: @actor_id, action:, target: @record)
      id = @record.id
      if retract
        tx.after_commit { UnpublishAnnouncementWorker.perform_async(id) }
      elsif @record.published?
        tx.after_commit { PublishScheduledAnnouncementWorker.perform_async(id) }
      end
      true
    end
  end
end
