# frozen_string_literal: true

module Status::ThreadingConcern
  def ancestors(limit, account = nil, typed_ids: false)
    find_statuses_from_tree_path(ancestor_ids(limit, typed: typed_ids), account, typed: typed_ids)
  end

  def descendants(limit, account = nil, depth = nil, typed_ids: false)
    find_statuses_from_tree_path(descendant_ids(limit, depth, typed: typed_ids), account, promote: true, typed: typed_ids)
  end

  def self_replies(limit)
    Status::Collection.new do
      Status.read do |db|
        StatusGraphQueries::SelfRepliesForStatus.call(db, account_id: account_id, status_id: id, limit: limit)
      end.map { |row| Status.instantiate(row.to_h.stringify_keys) }
    end
  end

  private

  def ancestor_ids(limit, typed: false)
    key = "ancestors:#{id}"
    cached = Rails.cache.fetch(key)

    if cached.nil? || cached[:limit] < limit
      ids = if typed
              HomeTimelineDatabase.with { |db| NativeStatusContextQueries::Ancestors.call(db, parent_id: in_reply_to_id, limit:) }
            else
              self.class.read { |db| StatusGraphQueries::AncestorIds.call(db, id: in_reply_to_id, limit:) }
            end
      ids.reverse!
      Rails.cache.write key, limit: limit, ids: ids
      ids
    else
      cached[:ids].last(limit)
    end
  end

  def descendant_ids(limit, depth, typed: false)
    depth += 1 if depth.present?
    limit += 1 if limit.present?
    if typed
      return HomeTimelineDatabase.with { |db| NativeStatusContextQueries::Descendants.call(db, id:, limit:, depth:) } - [id]
    end

    ids = self.class.read { |db| StatusGraphQueries::DescendantIds.call(db, id:, limit:, depth:) }
    ids - [id]
  end

  def find_statuses_from_tree_path(ids, account, promote: false, typed: false)
    statuses = if typed
                 StatusContextMembers.load(ids, account)
               else
                 Status.permitted_statuses_from_ids(ids, account, stable: true)
               end

    if promote
      promote_by!(statuses) { |status| status.in_reply_to_account_id == status.account_id }
    else
      statuses
    end
  end

  def promote_by!(arr)
    insert_at = arr.find_index { |item| !yield(item) }
    return arr if insert_at.nil?

    arr.each_with_index do |item, index|
      next if index <= insert_at || !yield(item)

      arr.insert(insert_at, arr.delete_at(index))
      insert_at += 1
    end

    arr
  end
end
