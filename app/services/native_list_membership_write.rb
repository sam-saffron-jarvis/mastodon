# frozen_string_literal: true

class NativeListMembershipWrite
  Queries = NativeListMembershipWriteQueries
  MAX_BIGINT = (2**63) - 1

  def initialize(list, account)
    @list = list
    @account_id = account.id
  end

  def add(ids)
    member_id = single_member_id(ids)
    return unless member_id

    member = Account.find_by(id: member_id)
    return unless member

    membership = ListAccount.new(list: @list, account: member)
    return unless membership.valid? && membership.follow_id && membership.follow_request_id.nil?

    inserted_id = Qsql.with do |db|
      Queries::InsertMembership.call(db, **target(member_id), follow_id: membership.follow_id)
    end
    return unless inserted_id

    merge_ids = ListAccount.where(list: @list, account: member).where.not(follow_id: nil).pluck(:account_id)
    MergeWorker.push_bulk(merge_ids) { |id| [id, @list.id, 'list'] }
    true
  end

  private

  def single_member_id(ids)
    return unless ids.size == 1

    id = ids.first
    id = id.to_i if id.is_a?(String) && /\A[1-9][0-9]{0,18}\z/.match?(id)
    id if id.is_a?(Integer) && id.positive? && id <= MAX_BIGINT && id != @account_id
  end

  def target(member_id)
    { account_id: @account_id, list_id: @list.id, member_id: }
  end
end
