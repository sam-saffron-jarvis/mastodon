# frozen_string_literal: true

class NativeTagFollowWrite
  Queries = NativeTagFollowWriteQueries

  def initialize(tag, account)
    @tag = tag
    @account = account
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
