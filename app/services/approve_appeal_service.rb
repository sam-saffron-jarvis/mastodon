# frozen_string_literal: true

class ApproveAppealService < BaseService
  def call(appeal, current_account)
    @appeal          = appeal
    @strike          = appeal.strike

    ApplicationRecord.transaction do
      # Claim the pending decision before performing any reversal. If another
      # moderator handled it first, no strike or audit log should be changed.
      @appeal.approve!(current_account)
      undo_strike_action!
      @strike.overrule!
      yield if block_given?
    end

    queue_workers!
    notify_target_account!
  end

  private

  def target_account
    @strike.target_account
  end

  def undo_strike_action!
    case @strike.action
    when 'disable'
      undo_disable!
    when 'delete_statuses'
      undo_delete_statuses!
    when 'mark_statuses_as_sensitive'
      undo_mark_statuses_as_sensitive!
    when 'sensitive'
      undo_sensitive!
    when 'silence'
      undo_silence!
    when 'suspend'
      undo_suspend!
    end
  end

  def undo_disable!
    UserSecurity::LoginAccess.enable!(target_account.user)
  end

  def undo_delete_statuses!
    # Cannot be undone
  end

  def undo_mark_statuses_as_sensitive!
    representative_account = Account.representative
    @strike.kept_statuses_for_restoration.each do |status|
      UpdateStatusService.new.call(status, representative_account.id, sensitive: false) if status.with_media?
    end
  end

  def undo_sensitive!
    target_account.unsensitize!
  end

  def undo_silence!
    target_account.unsilence!
  end

  def undo_suspend!
    AccountLifecycle::Availability.restore!(target_account)
  end

  def queue_workers!
    case @strike.action
    when 'suspend'
      Admin::UnsuspensionWorker.perform_async(target_account.id)
    end
  end

  def notify_target_account!
    UserMailer.appeal_approved(target_account.user, @appeal).deliver_later
  end
end
