# frozen_string_literal: true

module TagDiscovery
  def self.suggestions(account_id, limit:)
    recent_usage(Queries::RecentUsage.variant(:suggestions), account_id, scan_limit: Tag::RECENT_STATUS_LIMIT, limit:)
  end

  def self.recently_used(account_id, scan_limit:)
    recent_usage(Queries::RecentUsage, account_id, scan_limit:)
  end

  def self.index_documents
    Tag.read { |db| Queries::IndexDocuments.call(db) }.map { |row| Tag.instantiate(row.to_h) }
  end

  def self.each_index_document_batch(limit:)
    sql_limit = limit.to_i
    after_id = nil
    loop do
      rows = Tag.read do |db|
        if after_id
          Queries::IndexDocuments.variant(:after, :limit).call(db, after_id:, limit: sql_limit)
        else
          Queries::IndexDocuments.variant(:limit).call(db, limit: sql_limit)
        end
      end
      break if rows.empty?

      after_id = rows.last.id
      yield rows.map { |row| Tag.instantiate(row.to_h) }
      break unless rows.size == limit
    end
  end

  def self.recent_usage(query, account_id, **binds)
    min_id = Mastodon::Snowflake.id_at(Tag::RECENT_STATUS_MAX_AGE.ago)
    Tag.read { |db| query.call(db, account_id:, min_id:, **binds) }.map { |row| Tag.instantiate(row.to_h) }
  end
  private_class_method :recent_usage
end
