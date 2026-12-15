# frozen_string_literal: true

class UnblockService < BaseService
  include Payloadable

  def call(account, target_account)
    return unless account.blocking?(target_account)

    unblock = Block.find_by(account_id: account.id, target_account_id: target_account.id)
    return unless unblock

    unblock.destroy
    create_notification(unblock) if !target_account.local? && target_account.activitypub?
    unblock
  end

  private

  def create_notification(unblock)
    ActivityPub::DeliveryWorker.perform_async(build_json(unblock), unblock.account_id, unblock.target_account.inbox_url)
  end

  def build_json(unblock)
    serialize_payload(unblock, ActivityPub::UndoBlockSerializer).to_json
  end
end
