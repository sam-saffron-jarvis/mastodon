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

  def delete(list_id)
    deleted = ApplicationRecord.transaction(isolation: :read_committed) do
      list = List.where(account: @account).lock.find(list_id)
      # The separate statement sees inserts that committed while FOR UPDATE was
      # waiting. Rails reuses the loaded target for dependent destroys while the
      # lock still excludes new FK inserts.
      if list.list_accounts.load.empty?
        delete_empty_list(list)
      else
        list.destroy!
      end
      true
    end
    # Rails can swallow ActiveRecord::Rollback; never let nil trigger a second delete.
    deleted || raise(ActiveRecord::RecordNotDestroyed, 'List deletion did not complete')
  end

  private

  def delete_empty_list(list)
    Qsql.with do |db|
      FeedManager.instance.clean_feeds!(:list, [list.id])
      raise 'Locked list disappeared' unless Queries::DeleteList.call(db, **target(list)) == 1
    end
  end

  def valid_candidate?(list)
    list.valid? && !list.exclusive.nil?
  end

  def target(list)
    { account_id: @account.id, list_id: list.id }
  end
end
