# frozen_string_literal: true

# A pass starts at the saved policy, then wraps once. Bound the pass at
# entry: policies created while we work cannot keep a worker running forever.
module StatusCleanup::Policies
  PAGE_SIZE = 100

  def self.each_enabled(start_at:, &block)
    last_id = AccountStatusesCleanupPolicy.read { |db| StatusCleanup::Queries::LastEnabledId.call(db) }
    return unless last_id

    each_between(start_at, last_id, &block)
    each_between(0, [start_at - 1, last_id].min, &block) if start_at.positive?
  end

  def self.still_enabled(ids)
    rows = AccountStatusesCleanupPolicy.read { |db| StatusCleanup::Queries::StillEnabled.call(db, ids:) }
    rows.map { |row| AccountStatusesCleanupPolicy.instantiate(row) }
  end

  def self.each_between(first_id, last_id)
    while first_id <= last_id
      rows = AccountStatusesCleanupPolicy.read do |db|
        StatusCleanup::Queries::EnabledPage.call(db, first_id:, last_id:, limit: PAGE_SIZE)
      end
      rows.each { |row| yield AccountStatusesCleanupPolicy.instantiate(row) }
      break if rows.size < PAGE_SIZE

      first_id = rows.last.id + 1
    end
  end
  private_class_method :each_between
end
