# frozen_string_literal: true

class Reblogs::Undo
  include Authorization

  Result = Data.define(:original, :owned_boost, :count)

  def call(account, requested_id)
    boost = Reblogs::Persistence.find_owned(account.id, requested_id)
    return visible_original(account, requested_id) unless boost

    # An owner may remove their boost even if the original is now blocked.
    authorize_with account, boost, :unreblog?
    original = boost.reblog || raise(Mastodon::Persistence::RecordNotFound)
    count = original.reblogs_count

    Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, transaction|
      if Posting::Discard.call(boost, db:, transaction:)
        # The worker decrements the actual counter when it deletes the row.
        count = [count - 1, 0].max
        transaction.after_commit { RemovalWorker.perform_async(boost.id) }
      end
    end

    Result.new(original:, owned_boost: boost, count:)
  end

  private

  def visible_original(account, requested_id)
    original = Status.find(requested_id)
    count = original.reblogs_count
    authorize_with account, original, :show?
    Result.new(original:, owned_boost: nil, count:)
  end
end
