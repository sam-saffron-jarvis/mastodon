# frozen_string_literal: true

module Reblogs::Removal
  # Teardown needs live boost objects. Federation reach needs only their
  # authors, but must see the same kept and cascade-discarded boosts.
  def self.boosts_for(status)
    rows_for(status, Reblogs::Queries::BoostsForRemoval).map do |row|
      Status.instantiate(row.to_h).preload_reblog(status)
    end
  end

  # Batch removal starts from kept boosts only; recursive teardown also
  # sees boosts cascaded by the exact same discard timestamp.
  def self.kept_boosts_for(status_id)
    return [] unless status_id

    Status.read { |db| Reblogs::Queries::KeptBoosts.call(db, status_id:) }
      .map { |row| Status.instantiate(row.to_h) }
  end

  def self.author_ids_for(status)
    rows_for(status, Reblogs::Queries::BoostAuthorsForRemoval)
  end

  def self.rows_for(status, statement)
    return [] unless status.persisted?

    Status.read { |db| statement.call(db, id: status.id, deleted_at: status.deleted_at&.getutc&.floor(6)) }
  end
  private_class_method :rows_for
end
