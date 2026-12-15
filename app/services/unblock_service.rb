# frozen_string_literal: true

class UnblockService < BaseService
  include Payloadable

  def call(account, target_account, expected_block: nil)
    removed = if expected_block
                Relationships::Blocks::Lifecycle.unblock!(account, target_account, expected_block:)
              else
                account.unblock!(target_account)
              end
    return unless removed

    if !target_account.local? && target_account.activitypub?
      ApplicationRecord.current_transaction.after_commit { create_notification(removed) }
    end
    removed
  end

  private

  def create_notification(unblock)
    ActivityPub::DeliveryWorker.perform_async(build_json(unblock), unblock.account_id, unblock.target_account.inbox_url)
  end

  def build_json(unblock)
    serialize_payload(unblock, ActivityPub::UndoBlockSerializer).to_json
  end
end
