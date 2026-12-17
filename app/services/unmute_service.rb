# frozen_string_literal: true

class UnmuteService < BaseService
  def call(account, target_account)
    return unless account && target_account

    restore_after_commit(account.unmute!(target_account))
  end

  def expire(mute_id)
    restore_after_commit(NativeMute.expire!(mute_id))
  end

  private

  def restore_after_commit(mute)
    return unless mute

    ApplicationRecord.current_transaction.after_commit do
      account = Account.find_by(id: mute.account_id)
      next unless account&.following?(mute.target_account_id)

      MergeWorker.perform_async(mute.target_account_id, mute.account_id, 'home')
      MergeWorker.push_bulk(Lists::List.owned_ids_with_member(mute.account_id, mute.target_account_id)) do |list_id|
        [mute.target_account_id, list_id, 'list']
      end
    end
  end
end
