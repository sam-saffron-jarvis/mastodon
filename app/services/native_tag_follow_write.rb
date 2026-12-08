# frozen_string_literal: true

class NativeTagFollowWrite
  Queries = NativeTagFollowWriteQueries

  def initialize(tag, account)
    @tag = tag
    @account = account
  end

  def create
    return unless @tag.persisted?
    return if TagFollow.exists?(**target)

    follow = TagFollow.new(tag: @tag, account: @account, rate_limit: true)
    return unless follow.valid?

    ApplicationRecord.transaction do |transaction|
      id = Qsql.with { |db| Queries::InsertFollow.call(db, **target, now: Time.current.utc) }
      next unless id

      # Use the model's follows limiter, at the same point as RateLimitable's
      # after_create. Compensate only if it was recorded and Rails rolls back.
      if follow.rate_limit? && @account.local?
        limiter = follow.rate_limiter(@account, family: :follows)
        limiter.record!
        transaction.after_rollback { limiter.rollback! }
      end

      true
    end
  end

  def delete
    return unless @tag.persisted?

    Qsql.with { |db| Queries::DeleteFollow.call(db, **target) }
    true
  end

  private

  def target
    { account_id: @account.id, tag_id: @tag.id }
  end
end
