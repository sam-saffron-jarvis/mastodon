# frozen_string_literal: true

module MediaMaintenance
  module_function

  def storage_usage = MediaAttachment.read { |db| Queries::Usage.call(db) }
  def profile_usage = MediaAttachment.read { |db| Queries::ProfileUsage.call(db) }

  def account_batches(account_id)
    each_attachment_batch(MediaAttachmentQueries::AccountBatch, account_id:)
  end

  def count_orphans(before)
    MediaAttachment.read { |db| Queries::OrphanCount.call(db, before: before.getutc.floor(6)) }
  end

  def orphan_batches(before)
    each_attachment_batch(Queries::OrphanBatch, before: before.getutc.floor(6))
  end

  def expired_cache_batches(created_before:, updated_before:)
    each_attachment_batch(Queries::ExpiredCacheBatch, before: created_before.getutc.floor(6), updated_before: updated_before.getutc.floor(6))
  end

  def cached_prune_candidates(before:, keep_interacted:)
    parts = keep_interacted ? [:keep_interacted] : []
    maintenance_candidates(Queries::CachedPruneCount, Queries::CachedPruneBatch, parts, before: before.getutc.floor(6))
  end

  def refresh_candidates(since_id:, status_id: nil, account_id: nil, domain: nil)
    parts, binds = if status_id
                     [[:status], { status_id: MediaAttachment.cast_id(status_id) }]
                   elsif account_id
                     [[:account], { account_id: account_id }]
                   elsif domain
                     normalized = TagManager.instance.normalize_domain(domain)
                     [[:domain], { domain: normalized, suffix: ".#{normalized}" }]
                   else
                     [[:remote], {}]
                   end
    if since_id
      parts << :oldest
      binds[:oldest_id] = since_id
    end
    maintenance_candidates(Queries::RefreshCount, Queries::RefreshBatch, parts, **binds)
  end

  def delete_ids(ids)
    return 0 if ids.empty?

    MediaAttachment.write { |db| Queries::DeleteMany.call(db, ids:) }
  end

  def clear_cached_files_for_ids(ids)
    return 0 if ids.empty?

    MediaAttachment.write { |db| Queries::ClearCachedFiles.call(db, ids:) }
  end

  def maintenance_candidates(count, batch, parts, **binds)
    count = count.variant(*parts) unless parts.empty?
    [-> { MediaAttachment.read { |db| count.call(db, **binds) } }, each_attachment_batch(batch, parts, **binds)]
  end

  private_class_method :maintenance_candidates

  def each_attachment_batch(query, parts = [], **binds)
    return enum_for(__method__, query, parts, **binds) unless block_given?

    limit = 1000
    initial = parts.empty? ? query : query.variant(*parts)
    next_page = query.variant(*parts, :after)
    rows = MediaAttachment.read { |db| initial.call(db, limit:, **binds) }
    until rows.empty?
      yield rows.map { |row| MediaAttachment.instantiate(row.to_h) }
      break if rows.size < limit

      rows = MediaAttachment.read { |db| next_page.call(db, limit:, after_id: rows.last.id, **binds) }
    end
  end
  private_class_method :each_attachment_batch
end
