# frozen_string_literal: true

class NativeListWrite
  Queries = NativeListWriteQueries
  UPDATABLE = %w(title replies_policy exclusive).freeze

  def initialize(account)
    @account = account
  end

  def create(attributes)
    list = List.new(attributes.merge(account: @account))
    return unless valid_candidate?(list)

    binds = list.attributes_for_database.slice(*UPDATABLE).symbolize_keys
    row = Qsql.with { |db| Queries::InsertList.call(db, **binds, account_id: @account.id, now: Time.current.utc) }
    List.instantiate(row.to_h.stringify_keys)
  end

  def update(original, attributes)
    # Keep the controller's instance untouched if this request falls back to Rails.
    list = List.instantiate(original.attributes_for_database)
    list.assign_attributes(attributes)
    return unless valid_candidate?(list)

    fields = list.changed & UPDATABLE
    return if fields.empty?

    binds = list.attributes_for_database.slice(*fields).symbolize_keys
    updated_id = Qsql.with do |db|
      Queries::UpdateList.variant(*binds.keys).call(db, **target(list), **binds, now: Time.current.utc)
    end
    list if updated_id
  end

  def delete(list)
    scope = target(list)
    ApplicationRecord.transaction do
      Qsql.with do |db|
        # Send two statements in one flight, not one SQL statement. At READ COMMITTED
        # the membership probe needs a fresh snapshot after FOR UPDATE has waited for
        # any concurrent insert's foreign-key lock.
        locked, has_members = db.pipeline do |batch|
          [batch.call(Queries::LockList, **scope), batch.call(Queries::HasMembers, list_id: list.id)]
        end
        next if !locked.value || has_members.value

        FeedManager.instance.clean_feeds!(:list, [list.id])
        raise 'Locked list disappeared' unless Queries::DeleteList.call(db, **scope) == 1

        true
      end
    end
  end

  private

  def valid_candidate?(list)
    list.valid? && !list.exclusive.nil?
  end

  def target(list)
    { account_id: @account.id, list_id: list.id }
  end
end
