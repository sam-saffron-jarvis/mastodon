# frozen_string_literal: true

# Simulate an independent row change or invalid data without running posting
# callbacks. Normal edits in examples should use the real posting path.
module StatusFixture
  extend Qsql::Queries

  DeleteStat = exec 'DELETE FROM status_stats WHERE id = :id'

  def self.remove_counts(stat)
    Status.write { |db| DeleteStat.call(db, id: stat.id) } if stat
  end

  def self.write_row(status, **fields)
    status.assign_attributes(fields)
    row = Status.write { |db| Posting::Rows.update(db, status, fields.keys) }
    raise Mastodon::Persistence::RecordNotFound unless row

    status.reload
    true
  end

  def self.counts(stat, **values)
    stat.assign_attributes(values)
    raise Mastodon::Persistence::RecordInvalid, stat unless stat.store_counts

    stat
  end

  # Bypass validation to represent stale, untrusted or corrupt counts.
  def self.raw_counts(stat, **values)
    stat.assign_attributes(values)
    raise Mastodon::Persistence::RecordNotFound unless stat.write_counts(values.keys)

    stat.mark_persisted
  end
end
